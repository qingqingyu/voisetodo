# 任务书:推测式解析——用户停顿时先解析,录音一结束就有结果

> 2026-11-30 起草。本文档是**交给执行者的任务书**,不是结果。
> **前置:** `docs/parse-latency-round2-task.md` 已合入 `main`。本任务要用到它的 `isProvisional`(Part A)
> 和服务端里程碑 `firstTodoMs`(Part B)。基线 = 那时的 `main`。
> 完成后写 `docs/speculative-extraction-results.md`(格式见 §9),交回审查。
>
> **流程要求:** 从基线拉分支 `task/speculative-extraction`,改完**只推这个分支,不要合进 `main`**。
> Part A(代理)和 Part B/C(App)分开提交。**上线时代理必须先于 App**(见 §8):没有 Part A 的去重,
> 推测请求会额外扣用户额度。

---

## 0. 背景

### 0.1 现在用户在等什么(静音自动提交路径)

```
用户停嘴
 ├─ 静音判定 2.5s(VoiceConstants.silenceTimeoutSeconds)……这段什么都没做
 ├─ finishRecording()(T0)→ 等识别器最终结果(AppCoordinator.waitForRecordingToFinish,最长 3s)
 ├─ processTranscript → 发请求(T1)
 └─ 首条待办出现(T2,评测里请求→首条 P50 约 2.2~2.5s)
```

用户的体感是这几段加起来,5 秒以上。静音 2.5 秒是 v2 时为了不掐断思考停顿特意调大的(见
`VoiceConstants` 注释),这个理由仍然成立,本任务**不改它**,而是让这 2.5 秒不再空等。

### 0.2 本任务做什么

用户停顿时,用当前的中间转写**先发一次解析**;录音真正结束、拿到最终转写后,文本一致就**直接采纳**
已有的结果(还在路上就接着收,已经完成就直接回放),不一致才照常重发。

预期(估算,以真机验证为准):自动提交路径的体感从 5 秒以上降到约 2.5~3 秒,下限是那 2.5 秒静音。
想进一步到 1 秒左右,需要改交互(录音界面直接显示结果、或在结果就绪后提前收尾),那是产品决策,
**不在本任务**(见 §7)。

### 0.3 已具备的前提与要补的坑

- `enable_request_signal`(`AIProxy/wrangler.toml`)已开:客户端取消能中止上游 fetch,不再白烧 token。
- **要补的坑:App 档"断开就退额度"在线上大概率不生效。** `worker.js` 里 App 档的断连退款写在主流程的
  catch 里(`handleRequest` 调 `refundDeviceQuotaOnUpstreamFailure`)和流式 `onFailure` 回调里。
  2026-11-23 对 web 档的线上隔离实验结论是:客户端一断开,主流程后续代码就不再执行,只有事先登记进
  `ctx.waitUntil` 的任务能跑完(见 `registerWebDisconnectRefund` 上方注释)。web 档已按这个结论改好,
  App 档还是老写法。推测请求会被频繁取消,这个坑必须在本任务里一起补上(§2.3)。

---

## 1. 已拍板的口径(不要改,有异议写进结果文档)

| 项 | 口径 |
|---|---|
| 触发 | 录音进行中;转写非空且归一化后 ≥ 4 个字符;转写已 ≥ 700ms 没变化,**且**音频电平已连续 ≥ 600ms 为静音(`audioLevel == 0`,与静音自动提交同一阈值 `silenceThresholdDB`);归一化文本与本会话上一次推测不同 |
| 不触发 | 离线;本地已知额度用完;本会话已推测 2 次;本会话推测已收到 `circuitOpen` / 额度 / 限速错误(§3.3 第 5 条);转写超过代理上限 `MAX_TRANSCRIPT_CHARS`(4000);非语音路径(键盘、补解析、Siri、重新解析) |
| 取消 | 推测进行中转写又变了(归一化后不同)→ 取消这次推测,等再次满足触发条件;用户取消录音、录音出错、被中断 → 取消 |
| 采纳 | `processTranscript` 的 live_voice 路径拿到最终转写后:归一化后与推测文本相同、locale 相同、推测没有失败 → 采纳;否则取消推测,照常发新请求 |
| 归一化 | 去掉全部空白和 Unicode 标点,拉丁字母转小写;不做其他改写 |
| 请求标识 | 推测请求与正式请求共用录音会话的 extractID(`X-Extract-ID`);推测请求额外带 `X-Speculative: 1` |
| 设备计费额度 | 同设备、同日、同 extractID **最多扣 1 次**,最多允许 3 次模型调用(2 次推测 + 1 次正式),第 4 次起照常扣费 |
| 退款 | 只有当这个 extractID **只发生过 1 次调用**时,退款才生效;推测请求在第一条待办闭合前断开,视为用户什么都没拿到,可退 |
| 其他闸门 | IP 日限、IP 每分钟速率、订阅桶、全局成本预算:**每次调用照常计数,不去重** |
| 已知取舍 | 两次推测都被取消、用户随后又取消了录音时,会扣 1 次(第二次推测是去重命中,第一次的退款因 `calls > 1` 不生效)。接受,不为它加逐次调用的记账 |
| 界面 | 本任务不改任何界面、文案和静音参数;确认面板仍在录音结束后出现;推测在完成采纳前对用户完全不可见 |

---

## 2. Part A(代理,先做):extractID 去重、断连退款可靠化、推测标记

### 2.1 QuotaCounter DO(`AIProxy/src/do/quota-counter.js`)

- `/consume` 增加可选参数 `dedupeKey`(与 `sanitizeExtractId` 同字符集,≤ 64 字符)和
  `dedupeMaxCalls`(正整数,1~10)。存储键用 ``storageKeyFor(`dedupe:${dedupeKey}`, date)``,即
  `<date>:dedupe:<dedupeKey>` → `{ calls }`。日期必须在最前,否则 `alarm()` 的清理(按 `datePartFromStorageKey`
  取前 10 个字符比日期)清不掉它。
  - 有记录且 `calls < dedupeMaxCalls` → **不扣**,`calls + 1`,返回 `{ allowed: true, taken: 0, deduped: true, used, remaining, limit }`;
  - 否则按现有逻辑扣费;扣成功时把记录写成 `{ calls: 1 }`(覆盖旧记录),返回体带 `deduped: false`;
  - 超限被拒时不动记录。
- `/refund` 增加可选参数 `dedupeKey`:
  - 记录 `calls == 1` → 按现有逻辑退 1,并删掉记录(下一次调用重新计费);
  - `calls > 1` → **不退**,返回 `{ refunded: false, reason: "dedupe_shared" }`;
  - 不带 `dedupeKey` → 行为与现在一致。
- 按上面的键格式,`alarm()` 的现有清理会自然覆盖去重记录,不需要改清理逻辑;加测试钉住。

### 2.2 Worker 接入(`AIProxy/worker.js`)

- 只在 **App 档 + `mode == "extract"` + `requestContext.extractId` 合法** 时启用去重:
  `enforceDailyLimitViaDO` 传 `dedupeKey = extractId`、`dedupeMaxCalls`(新 env
  `EXTRACT_DEDUPE_MAX_CALLS`,默认 3,写进 `wrangler.toml` 的 `[vars]` 并加注释)。其他情况与现在完全一致。
- `quotaState` 带上本次是否 `deduped`。所有设备桶退款路径都遵守:本次 `deduped` → 不退;否则调 `/refund`
  时带上 `dedupeKey`。涉及的路径包括 `refundDeviceQuotaOnUpstreamFailure`、
  `refundDeviceQuotaOnEmptyOutcome`、流式 `onFailure`,以及 §2.3 新增的断连退款。
- KV 降级路径(无 DO)不做去重,行为与现在一致,在注释里写明。
- 响应头 `X-Quota-*` 语义不变:去重命中时如实返回当前剩余,不额外减。

### 2.3 App 档断连退款改为 abort 事件登记

- 照 `registerWebDisconnectRefund` 的模式,给 App 档设备桶登记"客户端断开 → 退款":设备额度扣减完成后立刻
  在 `request.signal` 的 `abort` 上登记,退款任务放进 `ctx.waitUntil`;登记时信号已 abort 就立即执行。
- 幂等:与 catch / `onFailure` 里的现有退款共用一个标志(如 `requestContext.deviceRefunded`),同一请求只退一次。
- 结果已送达后再断开不退:
  - 普通请求:沿用现有规则,流式已发出文本(`emittedCount > 0`)就不退;
  - 推测请求(`X-Speculative: 1`):**第一条待办闭合之前**断开可退(以 round2 Part B 的
    `requestContext.firstTodoMs` 为准),闭合之后断开不退。
  - 推测请求不用 `emittedCount` 做判据,是因为它被取消时多半已经收到几个 token,但用户什么都没看到。
    以"第一条闭合"为界,也防止有人借推测标记白拿完整结果。
- 退款失败只告警不抛(与 web 档一致)。

### 2.4 推测标记落库

- `X-Speculative` 只认 `"1"`,写进 `requestContext.speculative`,所有日志带上。
- `extract_requests` 增加 `speculative INTEGER`(0/1)列,`schema.sql` 补列和 `ALTER` 迁移注释;
  `writeExtractRequestRow` 与 `createExtractMetrics.record` 同步。

### 2.5 测试(`AIProxy/src/do/quota-counter.test.js`、`AIProxy/worker.test.js`)

1. 同 extractID 连续 3 次调用 → 设备桶只 +1;第 4 次再 +1。
2. 单次调用后断开(第一条闭合前)→ 退款生效、记录删除;同 extractID 下一次调用重新扣费。
3. 两次调用,第一次断开 → 不退(`dedupe_shared`),全程只扣 1。
4. 去重命中的那次调用自己失败或断开 → 不发 `/refund`。
5. 不同日期、不同设备、缺失或非法 extractID → 互不影响 / 行为与现在一致。
6. abort 事件登记:用可触发的假 `AbortSignal` + 假 `ctx.waitUntil`,断言断开后退款任务被登记并执行;与 catch 路径同时触发时只退一次;结果送达后才断开的不退。
7. 推测请求在第一条闭合后断开 → 不退;普通请求原有 `emittedCount` 规则不变。
8. `speculative` 列正确落值;没带头的为 0。
9. `alarm()` 清掉过期 `dedupe:` 键。
10. 现有全部用例保持通过。

---

## 3. Part B(App):推测控制器与采纳

### 3.1 推测控制器(`App/` 下新类型,`@MainActor`,名字由执行者定)

职责:一次录音会话一个实例,订阅 `voiceInput.transcriptPublisher` 与 `audioLevelPublisher`,按 §1 的条件
发起、取消推测,把推测流的每一帧缓存在自己手里。

- 发起:绑定任务局部 `$extractID`(录音会话的 extractID)、`$requestPath`(沿用 `main`;推测与否由 §3.3
  第 1 条的任务局部值区分,客户端日志里带上它)以及自己的计时器(无 T0),调提取器的推测模式(§3.3)。
- 采纳:提供 `adopt(finalTranscript:locale:)`。匹配时返回一个流:先回放已缓存的帧,再接着转发后续的帧和终态
  (成功 / 错误);不匹配时取消推测,返回 nil。
- 被采纳的流必须能被下游取消:下游取消 → 推测任务取消 → URLSession 取消。
- 常量放 `Protocols/Constants.swift` 新的 `SpeculationConfig`(稳定时长 0.7s、静音时长 0.6s、最少 4 字符、
  每会话 2 次),不放 `Voice/`(App 层编排用,遵守模块边界)。

### 3.2 接入点

- `AppCoordinator.startRecording` 成功后创建控制器;录音取消、中断、出错、结束时停止监听。没被采纳的推测一律取消。
- `AppCoordinator.processTranscript`:仅 live_voice 路径(`extractContext != nil`)向控制器要采纳流,把它交给
  `TranscriptProcessingFlow.process`。
- `TranscriptProcessingFlow.process` 增加一个可选参数接收采纳流。有它就用它,代替 `ext.extractStreaming(...)`;
  其余流程(partial、success、手动卡片、各类兜底)完全不变。
- 动作按钮(`waitForAutoStop`)、手动发送(`stopRecordingAndProcess`)、识别器自行收尾等路径最后都走
  `processTranscript`,自然受益,不要为它们写单独分支。

### 3.3 提取器的推测模式(`TodoExtractorProtocol` / `TodoExtractorService` / `NetworkClient`)

接口形状由执行者定,必须满足以下不变量:

1. 推测请求带 `X-Speculative: 1`(建议用任务局部值让 `NetworkClient.buildProxyRequest` 读取,不改函数签名链)。
2. 推测流**不喂客户端熔断器**(不调 `noteSuccess` / `noteFailure`),**不记** `extract_outcome`。
   熔断打开时照常短路,控制器不再发起推测。
3. 被采纳后,由采纳方按正式请求的口径**补记一次**:成功 → `noteSuccess` + `extract_outcome`;
   服务类失败 → `noteFailure`(`countsAsServiceFailure` 同口径)+ 现有的失败遥测。可以在提取器上加一个
   补记接口,默认实现为空,以免影响 mock。
4. 没被采纳的推测:界面上不出现任何东西;不写库(不存离线 pending、不存手动卡片);不弹 toast、不报错。
5. 推测请求收到 429 额度用完 / 限速、`circuitOpen` → 本会话停止推测,不向用户暴露;正式请求照常走现有路径
   (paywall 等)。

### 3.4 边界情况(都要有处理,写进结果文档)

- 识别器回改前文(转写变短或中间变了)→ 按"转写变化"处理。
- 推测已经失败,最终转写又一致 → 不采纳失败的结果,照常发正式请求(这次 extractID 去重会生效,不多扣)。
- 采纳时推测流还没收到任何帧 → 正常接上,确认面板照常显示"还在识别"。
- 录音在后台继续(锁屏)时推测照常进行。

---

## 4. Part C(App):计时与遥测

- 采纳时,把推测计时器的 T1(请求发出)搬到本次会话的计时器(`ExtractTimingTracker`,T0 不变):
  - `speechToRequestMS` 可以为**负数**(请求在 T0 之前就发了),要允许;
  - T2(用户看到第一条)取 `max(推测流首条时刻, 采纳时刻)`,保证 `speechToFirstTodoMS` 仍然表示
    "说完 → 用户在面板上看到第一条"。
- `extract_outcome` 增加参数:
  - `speculation`:`none` / `adopted` / `mismatch`(有过推测但最终文本不一致或推测失败);
  - `speculationCount`:本会话实际发出的推测请求数(含被取消的);
  - `speculationHeadStartMS`:仅 `adopted` 时带,= T0 − 推测请求发出时刻。
- `TELEMETRY.md` 同步。`ExtractTimingInfo.resolve` 的负数差值要有单测。

---

## 5. 测试(App)

- 控制器(注入假时钟、假 voice 发布者、假提取器):
  - 满足条件才发起;转写变化时取消并在再次稳定后重发;每会话最多 2 次;离线、本地额度为 0 时不发起;
    推测收到 `circuitOpen` / 额度 / 限速错误后,本会话不再发起;
  - 采纳:文本一致(含只差标点、大小写)→ 返回回放流,帧顺序与原流一致;不一致 → nil 且推测被取消;
  - 推测失败后采纳 → nil;
  - 被采纳的流被下游取消 → 底层推测任务被取消。
- `TranscriptProcessingFlowTests`:用采纳流驱动时,partial / success / 兜底事件与普通流完全一致;没被采纳的
  推测不产生任何事件、不写 store。
- `AppCoordinatorTests`:一次录音只记一次 `extract_outcome`(`speculation = adopted`);不一致时
  `speculation = mismatch`,且正式请求照发;推测流的失败不进熔断器。
- `ExtractTimingInfo`:负的 `speechToRequestMS`、T2 取 max 的规则。
- 现有测试全部保持通过。

---

## 6. 真机验证(必须,模拟器跑不了语音,见 CLAUDE.md「Simulator Limitations」)

在结果文档里逐条写结果(带关键日志行),每条至少录 3 次:

1. 说「明天下午3点开会」,等自动提交:日志里推测在停顿约 0.7 秒时发出;采纳;确认面板打开后多久出现第一条。
2. 中间停顿 1 秒左右再接着说完:第一次推测被取消,第二次在说完后发出并被采纳。
3. 说完马上点发送:有推测在途就采纳,没有就走正常路径。
4. 飞行模式:不推测,走离线保存。
5. 免费档:一次录音(含两次推测)只扣 1 次额度(看 `X-Quota-Remaining`)。说一半停顿让推测发出,
   然后取消录音:额度不变(依赖 §2.3)。
6. 对比数据:同一句话、同一网络,改前改后「停嘴 → 面板出现第一条」各测 5 次,写出中位数。

---

## 7. 不要做

- 不改界面、文案、静音阈值和静音时长;不在录音界面显示推测结果。这是下一步(v2),需要产品拍板,
  本任务的数据(采纳率、提前量)是它的决策依据。
- 不改 prompt、输出 schema、`PROVIDERS`。
- IP 日限、IP 速率、订阅桶、全局预算不做去重(§1)。
- 不给键盘、补解析、Siri、重新解析路径加推测。
- 不部署,不对线上 D1 执行语句,不改 secret。
- 日志、遥测、D1 不出现 Key 的值、转写原文、待办标题、模型输出。

---

## 8. 上线顺序(写进结果文档,由人执行)

1. D1:`ALTER TABLE extract_requests ADD COLUMN speculative INTEGER;`(先 `--local` 再 `--remote`,先于部署)。
2. `npx wrangler deploy`(Part A)。部署后先观察一两天,确认没有异常退款或计费:
   reason 为 `client_disconnected` 的设备桶退款日志应明显增多(以前这条路径在线上执行不到)。
3. 再发 App(Part B、C)。顺序不能反:App 先上线而代理没有去重,每次推测都会多扣一次额度。

---

## 9. 结果文档格式(`docs/speculative-extraction-results.md`)

1. 分支名、各 Part 的提交 hash。
2. Part A:DO 新语义的测试名;abort 登记的实现说明;去重和退款规则与 §1 不一致之处(如有)。
3. Part B:控制器的接口与状态机说明(一张状态表即可);§3.4 每种边界情况怎么处理。
4. Part C:`extract_outcome` 新参数表(与 `TELEMETRY.md` 同步)。
5. 测试:`npm test` 改前改后通过数;`swift test`、`xcodebuild test` 结果(已知 DST 基线红灯除外)。
6. §6 真机验证逐条结果与改前改后对比数据。
7. 上线顺序(§8)。
8. 与任务书不一致的地方、自己做的判断,逐条写明(没有就写「无」)。

---

## 10. 执行约束

- 从基线拉 `task/speculative-extraction`,不直接改 `main`;推分支后交回审查,不合 `main`。
- 按惯例做双 review 循环直到收敛,收敛过程写进结果文档。
- 测试命令:`cd AIProxy && npm test`;`arch -arm64 swift test`;
  `xcodebuild test -scheme VoiceTodo -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`。
  `TodoDueDateShifterTests.testDSTSpringForward_fallsBackToMidnight` 是已知基线红灯。
- 不部署,不对线上 D1 执行语句,不改线上 secret。
- 提交信息里不写模型名称。
