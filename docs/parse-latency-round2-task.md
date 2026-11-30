# 任务书:解析提速第二轮——标题预览误存修复 + 首 token 埋点 + 收尾提速

> 2026-11-30 起草。本文档是**交给执行者的任务书**,不是结果。
> 基线:`main` @ `097e0d5`(本任务书合入 `main` 之后,以那时的 `main` 为准)。
> 完成后写 `docs/parse-latency-round2-results.md`(格式见 §9),交回审查。
>
> **流程要求:** 从基线拉分支 `task/parse-latency-round2`,改完**只推这个分支,不要合进 `main`**。
> **Part A(§2)先做并单独提交**——它修的是数据正确性问题,要能先合。B、C、D 各自一个提交。
>
> 姊妹任务书:`docs/speculative-extraction-task.md`(推测式解析)。两份改动的文件有重叠,
> **先做本份,合入 `main` 后再做那份**。

---

## 0. 背景

目标:用户说完话到看到待办,体感做到 1 秒左右。2026-11-10 已落地第一批(提交 `cacabb5` / `0d137f1` /
`242e77d` / `4a35ae7`):连接预热、标题预览帧、URLSessionTaskMetrics 日志、`extract_requests` 增
`gate_ms` + usage 三列、ip-rate 计数写异步化、流式 usage 收割。另有 `enable_request_signal`
(`AIProxy/wrangler.toml` 的 `compatibility_flags`)让客户端取消能真正中止上游。

起草时对照代码复核,第一批留下了五个问题,外加一个小缺口:

| # | 问题 | 位置 | 影响 |
|---|---|---|---|
| 1 | 流式过程中点「添加」,会把**只有标题的预览卡**存进库;流异常结束时,预览卡还可能残留成最终结果 | `TodoExtractorService.tryParseTitlePreview` → `ConfirmSheetView.canConfirm` / `confirmAction` → `AppCoordinator.confirmTodos`;`TranscriptProcessingFlow.process` 的 partial fallback | 保存的待办没有日期、时间、分类,用户无感知 |
| 2 | 代理测不到**首 token 时间**:`upstream_first_byte_ms` 记的是上游返回**响应头**的时刻(`provider.js` `executeWithFailover` 里的 `attempt.durationMs`),流式时响应头早于第一个文字 | `AIProxy/src/provider.js`、`AIProxy/src/stream.js` | "模型首 token 慢"和"生成慢"分不开,而标题预览上线后首 token 已是大头 |
| 3 | `gate_ms`、usage 三列已经落 D1,但 `/v1/admin/extract-metrics` 的查询没选这些列 | `worker.js` `handleAdminExtractMetrics`、`src/extractMetrics.js` `summarizeExtractRequests` | 只能手写 SQL 看 |
| 4 | 客户端网络分段(DNS/TCP/TLS/首字节/是否复用连接)**只写进本机日志** | `NetworkClient.makeMetricsCollector` | 线上无法汇总,验证不了预热到底省了多少 |
| 5 | 流结束后的 usage 收割:终态后最多再等 1.5 秒才给客户端发 `[DONE]`,看到 `[DONE]` 也不提前退出,且对**所有**条目生效(包括没开 `includeStreamUsage` 的) | `stream.js` `normalizeProviderStream` 终态后的收割循环 | 上游不及时关连接时,收尾多 1.5 秒 |
| — | 键盘输入路径没有连接预热 | `AppCoordinator.startRecording` 里的预热只覆盖录音 | 键盘路径冷连接 |

起草时的量化(o200k 分词器按现有输出格式重建 `AIProxy/eval/dataset.json` 的 115 条标准答案):系统提示词
zh 8.3k / en 8.1k / ja 9.4k token;整条输出平均约 118 token,第一条待办闭合约 94 token,
**第一个 title 闭合约 12 token**。也就是说,标题预览上线后"第一眼看到"这段里生成只剩十来个 token,
剩下的基本是首 token 延迟 + 网络——这正是问题 2/4 测不到的部分。

---

## 1. 已拍板的口径(不要改,有异议写进结果文档)

| 项 | 口径 |
|---|---|
| 预览卡(占位卡) | 不计入「添加 N 条」的数量、不保存、不进解析准确率快照;流结束(含异常结束)后确认面板里不得残留 |
| 流式中途点「添加」 | 维持现有语义:保存**已完整**的卡片并停止剩余解析;预览卡等同于"还没到达"的卡片,不保存 |
| 代理侧时间零点 | 所有新增 `*_ms` 都以 `requestContext.startedAt`(代理收到请求)为零点,与 `total_ms`、`gate_ms` 同口径 |
| `first_text_ms` | 第一个非空文本片段被转发给客户端的时刻 |
| `first_title_ms` | 累积文本里 `todos` 数组中第一个 `title` 字符串**引号闭合**的时刻(与客户端 `tryParseTitlePreview` 同口径) |
| `first_todo_ms` | `todos` 数组第一个对象**闭合**的时刻(与客户端 `scanClosedTodoObjects` 同口径) |
| 只对流式请求记 | 非流式、缓存命中、上游调用前被拒的行,这三列为 NULL;流中途失败的行照记已到达的里程碑 |
| usage 收割 | 只对声明了 `includeStreamUsage` 的条目做;终态时已拿到 usage 就不收割;收割中拿到 usage、看到 `[DONE]`、上游关流、1.5 秒超时,任一发生即结束 |

---

## 2. Part A(先做,独立提交):预览卡误存

### 2.1 现象(代码核对,先写测试证实)

1. `TodoExtractorService.extractStreaming` 在对象未闭合、`title` 已完整时 yield 预览帧;预览卡由
   `tryParseTitlePreview` 把 `{"title":"…"}` 片段解码而来,其他字段全是默认值/空。
2. `ConfirmSheetView.canConfirm` 只判断 `!todos.isEmpty && !didFinish`,流式期间也可点;
   `confirmAction` 把全部 `todos` 交给 `onConfirm` → `AppCoordinator.confirmTodos` 保存后调
   `stopExtractionAfterSuccessfulConfirm` 取消剩余解析 → 预览卡以"无日期待办"落库。
3. `TranscriptProcessingFlow.process` 的 `finalTodos` / `receivedAny` 由**每个**非空 partial 帧更新,
   包括预览帧。流在只收到预览帧时出错 → partial fallback 走 `.success(finalTodos:)`;而
   `AppCoordinator.handleTranscriptFlowEvent` 的 `.success` 分支不重写 `extractedTodos`,预览卡就
   作为最终结果留在面板里,流结束后可以被确认。
   (`TodoExtractorService` 出错时的 `partial_before_error` 只 yield 已闭合对象;一个都没闭合时不 yield,
   所以兜不住这种情况。)
4. `confirmParseOriginals` 在每个 partial 帧整批快照,含预览卡 → 流式中途确认时,预览卡在
   `parse_confirmed` 里被算成"解析出来但被删掉"。

### 2.2 要做的

1. `ExtractedTodo`(`Protocols/Models.swift`)加本地字段 `isProvisional: Bool = false`:
   不进 `CodingKeys`、不参与 encode,与现有的 `dueDateUserEdited` 同待遇。
2. `tryParseTitlePreview` 返回的预览卡 `isProvisional = true`;闭合帧和最终解析的卡一律为 `false`。
   `reassignedIDs` 的同下标原位替换保持不变(卡片不闪)。
3. `ConfirmSheetView`:
   - 引入 `confirmableTodos = todos.filter { !$0.isProvisional }`;
   - `canConfirm`、按钮文案 `confirm.add_count` 的数量、`confirmAction` 传给 `onConfirm` 的列表、
     `todoSaved` 遥测的 `count`,全部改用 `confirmableTodos`;
   - 预览卡在视觉上与完整卡区分(样式由执行者定,优先复用现有的流式占位样式);**不新增需要翻译的文案**。
     确实绕不开时,zh/en/ja 三语齐全,并遵守 CLAUDE.md「文本布局规则」。
4. `AppCoordinator.confirmTodos`:入口防御性过滤 `isProvisional`,有过滤时记
   `coordinator.confirm.provisional_dropped` 警告日志(只记数量)。过滤后为空 → 返回 `false`:
   不保存,也**不**取消正在进行的解析。
5. `confirmParseOriginals` 的两处赋值(`handleTranscriptFlowEvent` 的 `.partial` 分支、前台 pending
   恢复路径)只收非占位卡。后者理论上不会有占位卡,但走同一个过滤,口径一致。
6. `TranscriptProcessingFlow.process`:`finalTodos` / `receivedAny` 只统计非占位卡;partial fallback
   只用非占位卡;一条非占位卡都没有时,按现有错误分类走原路径(离线兜底 / 手动卡片 / paywall)。
7. 流结束(任何终态事件之后)时,`extractedTodos` 里若还有占位卡,一律移除。可以放在 `.success`
   分支里,也可以放在 `processTranscript` 的事件循环结束处,由执行者选定;两处的取舍写进结果文档。

### 2.3 测试

- `arch -arm64 swift test`(Protocols):`isProvisional` 默认 `false`;解码不读、编码不写这个字段。
- `VoiceTodoTests/Extractor/ExtractorTests.swift`:预览帧 `isProvisional == true`;同一 stableID 的闭合帧为
  `false`;最终解析全为 `false`。
- `VoiceTodoTests/Integration/TranscriptProcessingFlowTests.swift`(沿用现有 partial-then-failure 的写法):
  - 只有预览帧就出错 → **不**发 `.success`,按错误类型走原兜底;
  - 1 条闭合 + 1 张预览卡后出错 → `.success` 只含那条闭合的;
  - 正常成功 → `finalTodos` 无占位卡。
- `VoiceTodoTests/Integration/AppCoordinatorTests.swift`:
  - `confirmTodos([完整卡, 占位卡])` → store 只收到完整卡;`parse_confirmed` 的 extracted/dropped 不计占位卡;
  - 全是占位卡 → 返回 `false`,store 未写入,解析未被取消。
- 模拟器(键盘路径可在模拟器跑,见 CLAUDE.md「Simulator Limitations」):输入一段含三件事的文字,
  第三张卡还在预览时点「添加」,确认库里没有只有标题的待办。截图放结果文档。

---

## 3. Part B:代理侧首 token / 首条里程碑 + 管理接口

### 3.1 采集(`AIProxy/src/stream.js` `normalizeProviderStream`)

- `drainBufferedLines` 里第一次把非空文本 enqueue 给客户端时,记
  `requestContext.firstTextMs = Date.now() - requestContext.startedAt`。
- 每次文本追加到 `fullText` 后做增量扫描,直到两个里程碑都找到为止(找到后不再扫):
  - 跳过开头可能的 markdown fence(与客户端 `scanClosedTodoObjects` 同口径);
  - 定位 `"todos"\s*:\s*\[`,之后按**字符串与转义感知**的括号深度匹配:第一个 `title` 字符串引号闭合 →
    `firstTitleMs`;第一个对象闭合 → `firstTodoMs`;
  - 扫描逻辑写成纯函数,放新模块(建议 `AIProxy/src/streamMilestones.js`),便于单测;
  - 扫描只在内存里做,**任何日志都不得带文本内容**。
- Workers 里 `Date.now()` 只在 I/O 之后推进,里程碑时刻以收到对应 chunk 的那次 `reader.read()` 为准即可,
  不用追求更细的精度。

### 3.2 落库

- `AIProxy/schema.sql`:`extract_requests` 增加 `first_text_ms`、`first_title_ms`、`first_todo_ms`、
  `drain_ms`(Part D 用)四列。`CREATE TABLE` 补列,并照 `gate_ms` 那段写法补一段给存量库的 `ALTER`
  迁移注释。
- `src/extractMetrics.js` `writeExtractRequestRow` 增加这四列。`worker.js` `createExtractMetrics` 的
  `record` 在写入时刻从 `requestContext` 取值(与 `gateMs` 同模式),拿不到就写 NULL。

### 3.3 管理接口(`/v1/admin/extract-metrics`)

- `handleAdminExtractMetrics` 的 SELECT 补上 `gate_ms, first_text_ms, first_title_ms, first_todo_ms,
  drain_ms, prompt_tokens, cached_tokens`。
- `summarizeExtractRequests` 在整体和 `byProvider` 两层各加:
  - `phases`:`gateMs` / `firstTextMs` / `firstTitleMs` / `firstTodoMs` / `drainMs` / `totalMs`,
    每项给 `{ p50, p95, n }`(nearest-rank,沿用 `percentile`);
  - `cache`:`{ rowsWithUsage, promptTokens, cachedTokens, hitRatio }`,其中
    `hitRatio = cachedTokens / promptTokens`,只用 `prompt_tokens` 非空的行;`promptTokens` 为 0 时为 null。
- 排除口径沿用 `isExcludedFromStats`(取消、用户自己的额度/限速拒绝不进统计)。
- 现有字段一律不改名、不删,保证向后兼容。

### 3.4 常用 SQL

`schema.sql` 末尾「常用查询示例」补两条:

- 最近 24 小时按服务商的阶段分解(各 `*_ms` 的平均值与样本数);
- 最近 7 天按服务商、按天的缓存命中率(`SUM(cached_tokens) * 1.0 / SUM(prompt_tokens)`)。

### 3.5 测试(`AIProxy/worker.test.js`,沿用可控延迟的假 SSE)

1. 流式:响应头立即返回、首个文本 +80ms、title 闭合 +120ms、对象闭合 +200ms → 三列落值与预期一致
   (容差按现有延迟测试的写法),且 `first_text_ms ≤ first_title_ms ≤ first_todo_ms ≤ total_ms`。
2. title 跨 chunk 切开、title 内含转义引号、开头带 markdown fence → 里程碑仍然正确。
3. 非流式行 → 三列为 NULL;流在任何文本到达前失败 → 三列为 NULL。
4. 管理接口:`phases` 与 `cache` 的百分位、`hitRatio`、排除口径正确;老字段不变。
5. 隐私 canary:构造含特殊字符串的标题,断言它不出现在 D1 绑定参数和任何日志里。

`streamMilestones.js` 的纯函数另写单测(可放 `worker.test.js` 或新测试文件,与现有 `npm test` 一起跑)。

---

## 4. Part C:客户端网络分段进遥测 + 键盘路径预热

### 4.1 新事件 `extract_network`(`Protocols/Telemetry.swift`,同步 `TELEMETRY.md`)

| 参数 | 含义 |
|---|---|
| `kind` | `stream` / `non_stream` |
| `path` | `live_voice` / `keyboard` / `pending_recovery` / `siri` / `reextract` / `main`(口径同 `ExtractPath`;在**发请求时**从 tracker / `requestPath` 取好,传进采集器) |
| `dnsMS` / `connectMS` / `tlsMS` / `ttfbMS` | 毫秒整数;某段不存在(如复用连接没有 DNS/TCP/TLS)就不带 |
| `reused` | `1` / `0`(判定沿用 `summarizeTaskMetrics`:networkLoad 且无 connect 即复用) |
| `protocol` | `networkProtocolName`,拿不到写 `unknown` |
| `sinceWarmUpMS` | 距本 `NetworkClient` 上一次**预热成功完成**的毫秒数;120 秒内没有成功预热就不带 |

- 在 `NetworkClient.makeMetricsCollector` 的回调里记(现有日志保留)。回调不在任务局部作用域内,要显式用
  `VoiceTodoLog.$extractID.withValue(extractID) { … }` 包住 `Telemetry.record`,保证事件的 `extract_id` 列
  能与 `extract_requests`、`extract_outcome` 关联(写法参照 `AppCoordinator.confirmTodos` 里的
  `parse_confirmed`)。
- 只记**提取**请求:`callTodoExtractionProxyStreaming` 与 `mode == nil` 的 `callTodoExtractionProxy`。
  split / reflect / deep-read 和预热请求都不记。
- `NetworkClient` 记录 `lastWarmUpSucceededAt`(在 `warmUpConnection` 成功分支写入),并发访问要加锁,
  或保证在同一隔离域里访问。
- 参数里不得出现 URL、host、转写或任何用户内容。
- `TaskMetrics` → 参数的换算抽成纯函数(输入是可选的时间区间等基本类型),便于单测;
  `URLSessionTaskMetrics` 在测试里构造不出来,不要测它本身。

### 4.2 键盘路径预热

- 把 `AppCoordinator.startRecording` 里的去重预热(`lastConnectionWarmUpAt` +
  `NetworkConfig.connectionWarmUpMinInterval`)抽成 `warmUpConnectionIfNeeded()`。录音起步和**进入键盘输入
  模式**(`HomeView` 的 `isKeyboardMode` 变为 `true`;挂点由执行者选最干净的位置)都调它,共用同一个 30 秒去重。
- 不 `await`,不能拖慢录音启动或键盘弹出。

### 4.3 测试

- 换算纯函数:复用 / 非复用、各段缺失、时钟倒挂(结束早于开始 → 该段不带)。
- `sinceWarmUpMS`:预热成功后 N 秒内发请求带此参数;超过 120 秒或预热失败不带。
- `warmUpConnectionIfNeeded`:录音和键盘两个入口在 30 秒内只触发一次预热。

---

## 5. Part D:usage 收割不再拖 `[DONE]`

### 5.1 要做的(`AIProxy/src/stream.js` `normalizeProviderStream`)

- 进入终态后:条目没声明 `includeStreamUsage`,或 `requestContext.usage` 已经有值 → **不收割**,直接发 `[DONE]`。
- 收割循环中,以下任一发生立即结束:拿到 usage;看到 `data: [DONE]` 哨兵行(在 `stream.js` 里按原始行判断,
  不依赖 adapter);上游关流;`POST_FINISH_DRAIN_TIMEOUT_MS` 超时。
- 记 `requestContext.drainMs`(实际花在收割上的毫秒数,不收割时为 0),写进 D1 的 `drain_ms`(Part B 的列)。
- 保持不变:终态后冻结文本产出;收割期错误只 `logWarn`、不进 `onFailure`;超时 warn 日志的名字与字段。

### 5.2 测试(`AIProxy/worker.test.js`)

1. finish_reason 与 usage 在同一块 → 不收割,`[DONE]` 立即发出,`drain_ms = 0`。
2. finish → usage 块 → `[DONE]`,但上游不关连接 → 客户端在 usage 块之后 100ms 内收到 `[DONE]`
   (而不是 1.5 秒),`drain_ms` 小于 100。
3. 没声明 `includeStreamUsage` 的条目(anthropic 类型,以及未开该开关的 openai 类型)→ 不收割。
4. 声明了 `includeStreamUsage`、上游 keep-alive 且既不发 usage 也不发 `[DONE]` → 仍然 1.5 秒超时 + warn
   (现有用例保留)。
5. 现有 `npm test` 全部用例保持通过。

---

## 6. 不要做

- 不改 prompt、输出 schema、`PROVIDERS` 的主力与优先级、熔断和选择器逻辑。选择器 EWMA 喂的是响应头时间,
  这个问题见 §8,本轮不动。
- 不改额度、限流、闸门的顺序与语义(闸门与模型请求并发化见 §8)。
- 不改静音阈值和静音时长,不做推测式解析(另一份任务书)。
- 不新增需要翻译的文案(Part A 绕不开时例外,见 §2.2 第 3 条)。
- 不部署,不对线上 D1 执行语句,不改 secret。
- 日志、遥测、D1 里不得出现 Key 的值、转写原文、待办标题、模型输出。

---

## 7. 上线步骤(写进结果文档,由人执行)

1. **D1 迁移先于部署**:先用 `PRAGMA table_info(extract_requests)` 查线上表。如果 11-10 的四列(`gate_ms`、
   `prompt_tokens`、`completion_tokens`、`cached_tokens`)还没加,先补;再执行本轮四列的 `ALTER`。
   先 `--local` 试一遍,再 `--remote`。顺序反了,INSERT 列数对不上,整行会被丢掉。
2. `npx wrangler deploy`(Part B、D)。
3. App 发版(Part A、C)。
4. 验证:真机流式解析几次后,调 `/v1/admin/extract-metrics?hours=1`,确认 `phases`、`cache` 有值;
   D1 里 `extract_network` 事件的 `extract_id` 能与 `extract_requests` 对上。

---

## 8. 上线一周后的读数与下一步(给负责人决策用,执行者不用做)

| 读数 | 判定 | 下一步 |
|---|---|---|
| `gate_ms` P50 | > 50ms,或超过 `first_text_ms` 的 10% | 出任务书:闸门与模型请求并发化(先发模型请求,同时查额度,不通过就 abort) |
| `OR_DEEPSEEK_FLASH` 的 `cache.hitRatio` | < 0.5 | 固定 OpenRouter 上游服务商,或评估直连官方 API;复测首 token |
| `first_text_ms − gate_ms` 的 P50(≈ 上游首 token,含 Worker → 上游网络) | > 600ms | 两段式(`TODOS.md`「解析改两段式」):日期、节假日、营业日的计算从 prompt 挪到代码(`src/jpHolidays.js` 已是纯函数),缩短 prompt;再用评测去测快推理通道 |
| `first_todo_ms − first_title_ms` 的 P50 | > 400ms | 精简输出格式(短键名、不输出 null、去掉 `detail`、标题和日期排在最前),随两段式一起改 schema |
| `extract_network` 的 `reused` 比例 | 刚预热过(`sinceWarmUpMS` 小)仍大量 `reused = 0` | 查连接为什么被回收(空闲时长、协议) |
| `drain_ms` P95 | 仍 > 100ms | 查上游关流行为 |

其他注意:
- 新版本把标题预览也计为 T2,比较新旧版本的 `speechToFirstTodoMS` 时要按 `app_version` 分开看。
- 以后要靠延迟排序挑快通道,先把选择器 EWMA 喂的值从响应头时间(`provider.js` 的 `attempt.durationMs`、
  `worker.js` `runProviderHealthCheck` 里的 `recordSuccess`)换成首 token 时间。

---

## 9. 结果文档格式(`docs/parse-latency-round2-results.md`)

1. 分支名、各 Part 的提交 hash。
2. Part A:改前失败、改后通过的测试名;模拟器键盘路径验证截图;§2.2 第 7 条选了哪个挂点、为什么。
3. Part B:一份管理接口示例返回(测试数据);服务端扫描器与客户端口径如有差异,逐条列出。
4. Part C:`extract_network` 参数表(与 `TELEMETRY.md` 同步的内容);键盘预热挂在哪里。
5. Part D:§5.2 四个场景的耗时断言结果。
6. 测试:`npm test` 改前改后通过数;`swift test`、`xcodebuild test` 结果(已知 DST 基线红灯除外)。
7. 上线步骤(§7)。
8. 与任务书不一致的地方、自己做的判断,逐条写明(没有就写「无」)。

---

## 10. 执行约束

- 从基线拉 `task/parse-latency-round2`,不直接改 `main`;推分支后交回审查,不合 `main`。
- 按惯例做双 review 循环直到收敛,收敛过程写进结果文档。
- 测试命令:`cd AIProxy && npm test`;`arch -arm64 swift test`;
  `xcodebuild test -scheme VoiceTodo -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`。
  `TodoDueDateShifterTests.testDSTSpringForward_fallsBackToMidnight` 是已知基线红灯。
- 不部署,不对线上 D1 执行语句,不改线上 secret。
- 提交信息里不写模型名称。
