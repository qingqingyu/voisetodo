# VoiceTodo Telemetry 设计文档

VoiceTodo 的遥测系统采集**匿名诊断数据**用于线上质量监控和功能使用统计。所有数据脱敏，不含 PII（个人可识别信息）。

## 设计目标

1. **生产可观测性**：用户设备上的崩溃/错误/失败率可见，弥补本地 OSLog 看不到的盲区
2. **PII 红线**：录音内容、Todo 标题、日历事件等一律不上报原文
3. **用户控制**：进后台即用系统 ~30s 额度补报一次 + 充电联网时的后台任务批量上报（2026-11-26 M1 起,电量友好,不限定 WiFi）,可随时关闭
4. **零第三方依赖**：自建接收端，复用 AIProxy Cloudflare Worker 基础设施

## 架构

```
iOS App                                AIProxy Cloudflare Worker
─────────────                          ─────────────────────────
调用点（见下方「核心事件」两表）         POST /v1/telemetry/events
  ↓                                       ↓
Telemetry.record(event)                 validate X-App-Token
  ↓                                       ↓
TelemetryQueue（AppGroup UD）           enforceTelemetryQuota
  ↓                                       (每设备 500/天，RATE_LIMIT_KV)
BGProcessingTask                          ↓
（充电 + 网络满足时触发；另 App 进后台即补报一次,见 M1） batch insert to D1
                                          ↓
                                       telemetry_events 表
                                       （90 天 Cron GC）
```

## 核心事件

### A 类：功能使用

| 事件名 | 触发点 | 脱敏参数 |
|--------|--------|----------|
| `app_launch` | App 启动 | `coldLaunch: Bool`, `hasCompletedOnboarding: Bool` |
| `recording_started` | 录音开始 | `source: button / action_button`(枚举里的 `manual_input` **已定义、从未发送**——键盘路径不记本事件,键盘的可观测信号是 `extract_outcome(path='keyboard')`;2026-11-26 标注,防规格再照抄枚举) |
| `recording_outcome` | 录音结束 | `outcome: success / interrupted / silence_timeout / watchdog_expired`, `durationMS: Int`, `transcript: textSummary`, `extractID`（本次录音会话的提取关联 ID，与 `extract_outcome` / 代理 `X-Extract-ID` 同源；未能取得时不带） |
| `extract_outcome` | AI 抽取结束 | `outcome: success / failed / offline_fallback / cancelled`, `todosCount`, `durationMS`, `attempts`, `path`（`live_voice` / `pending_recovery` / `siri` / `keyboard` / `reextract` / `main`）, `speechToRequestMS` / `speechToFirstTodoMS` / `speechToDoneMS`（「说完话→出清单」分段耗时，毫秒；**仅 live_voice 路径携带**，缺失即不带——补解析/Siri/键盘的等待时长不进该统计） |
| `todo_saved` | Todo 保存 | `source: confirm / siri_add / intent_create`, `count`(枚举里的 `widget_toggle` **已定义、从未发送**——Widget 无添加入口;即便将来发送,「切换完成状态」也不算捕捉,不进 R1/R4 口径。另:App 内离线原文保存不发本事件,覆盖面见 docs/behavior-funnel-and-p0-activation.md §4.5;2026-11-26 标注。`intent_create` = 快捷指令 / Apple Intelligence 经 `CreateTodoIntent` 按结构化字段新建、不经 AI,是真实捕捉,按事件名统计的 R1/R4 会把它算进去;只看语音捕捉时按 `source` 排除,见 docs/app-intents.md;2026-12-30 新增) |
| `first_voice_trial` | 首次语音试用引导进度 | `stage: armed / hint_shown / dismissed / completed` |
| `paywall_shown` | paywall 曝光 | `source: first_wow / recording_count / quota_exhausted / manual` |
| `onboarding_step` | onboarding 进入某步(含首步) | `step: welcome / demo / voicePermissions / speechLanguage / actionButton / completion`(actionButton 仅支持的机型出现;用户点「后退」再前进会重复记同一 step,分析按 step 去重) |
| `purchase_initiated` | 用户点购买 CTA | `productID` |
| `purchase_succeeded` | 购买成功 | `productID`, `path: direct / reconciled / pending_approval` |
| `purchase_failed` | 购买失败 | `productID`, `reason: unverified / unknown_outcome / 错误 case 名` |
| `purchase_cancelled` | 用户在系统弹窗取消购买 | `productID` |
| `purchase_pending` | 等待家长审批(Ask to Buy) | `productID` |
| `restore_outcome` | 恢复购买结果 | `outcome: recovered / already_pro / nothing / cancelled / failed` |
| `review_entry_impression` | 回顾页出现(入口卡曝光,**按 app 会话去重**;仅入口卡实际渲染时记) | `hasPending: Bool` |
| `review_flow_started` | 复盘流程首次呈现(点「开始」→ cover 创建) | `pendingCount: Int` |
| `review_flow_finished` | 复盘收尾 finishSession | `decidedCount: Int`, `durationMS: Int` |
| `parse_confirmed` | 确认面板点确认一次(解析准确率口径入口,详见下方「解析准确率口径」) | `path`(`live_voice` / `keyboard` / `pending_recovery`;复用 `extract_outcome` 的 path 取值), `locale`(`zh`/`en`/`ja`/`other`,只取语言代码), `extracted` / `kept` / `dropped` / `added` / `edited` / `dateEdited` / `timeEdited` / `titleEdited` / `recurrenceEdited` / `reminderEdited` / `categoryEdited`(计数), `kinds`(保存条目按原始说法类型的计数,JSON 对象串如 `{"weekday":2,"none":1}`,只含枚举名和数字——D1 侧 `json_each` 可直接拆);extractID 随 payload 携带,可与 `extract_outcome` / 代理 `extract_requests` 对上号(pending_recovery 一次确认覆盖多次提取,该场景存恢复流程 flowID,只关联日志) |
| `parse_field_corrected` | 一条待办一个被改的日期/时间字段记一枚(确认面板内改 + 保存后详情页改) | `stage`(`confirm_sheet` / `after_save`), `field`(`date` / `time`), `change`(`changed` / `added` / `removed`), `dayDelta`(仅 date+changed:改后−原日期的用户日差,截断 ±60), `minuteDelta`(仅 time+changed:分钟差,截断 ±1440), `expressionKind`(原始时间说法的类型,手机本地归类,见下), `basis`(仅 confirm_sheet:原始解析的 `due_date_basis`,没有不带), `recurring: Bool`, `locale`, `minutesSinceCreated`(仅 after_save) |
| `parse_date_audit` | 解析日期审计(纠错器 Phase 2):AI 的 `due_date` 与客户端按产品口径(周日起始,与 prompt 规则 4/PR#6 机械算法同源)复算值的比对结论,一条待办一枚,流式/非流式均在最终解析后记一次 | `outcome`(`agree` 闭集内一致 / `mismatch` 闭集内不一致 / `observed` 有日期表达但闭集外或 hint 表达在转写原文找不到 / `missing` hint 属闭集但模型 dueDate 为空 / `none` hint 无日期表达), `kind`(说法类型,同 `expressionKind` 取值), `dayDelta`(仅 mismatch:复算−模型的用户日差,截断 ±60), `basis`(原始 `due_date_basis`,没有不带), `overrideApplied: Bool`(当前恒 false——覆盖开关 `ExtractDateAuditorConfig.overrideEnabled` 默认关,纯观察起步) |

#### `first_voice_trial` 口径限制（分析必读）

1. **`hint_shown` 是会话级曝光，不是展示次数**。hint 触发集有 5 个入口
   （挂载/切 tab/关面板/关 confirm sheet/回前台），同一会话会反复展示；
   事件已做会话内去重（每次启动最多一条）。
2. **`completed` 混入键盘输入，不能直接当语音激活数**。完成钩子不区分
   语音/键盘来源；还原真实语音激活率需用 `todo_saved(source:)` 与本事件的
   时序关联。权限未齐直接落 `.dismissed` 的路径也记 `armed`（其特征是
   永不出现 `hint_shown`）。
3. **`dismissed` 率是本功能的必盯指标**（`dismissed / armed`）。「知道了」
   一点即永不重提；若该比值偏高，说明显式出口在吞激活，需要二次 arm 策略。

#### `paywall_shown` 与弹点决策

四来源由 `AppCoordinator.presentPaywall(source:)` 统一收口——新增曝光入口
必须走该方法，否则来源维度漏记。它是「wow 后立即弹 vs 撞墙后弹」
（docs/onboarding-first-voice-trial.md §1.5.1，PROMOTION_PLAN 漏斗偏差决策）
的度量基础：`first_wow` 与 `quota_exhausted` 两列对比即 A/B 弹点的对照组。

### B 类：线上质量

| 事件名 | 触发点 | 脱敏参数 |
|--------|--------|----------|
| `recording_failed` | 录音失败 | `reason: case 名`, `errorCode: nil` |
| `extract_failed` | AI 抽取失败 | `reason: case 名`, `attempt` |
| `widget_load_failed` | Widget 读取失败 | `reason: case 名` |
| `intent_failed` | AppIntent 失败 | `operation: add / toggle / complete / reopen / delete / create / query / today`, `stage: container / fetch / fetch_todo / fetch_completion / save / unknown`(2026-12-30 按代码补全:complete / delete / query 早已在发,此前表里漏列;reopen / create / today 为新增) |
| `extractor_circuit_changed` | 客户端熔断器状态迁移 | `state: opened / closed / reset`, `reason` |
| `mx_diagnostics` | MetricKit 崩溃/卡顿诊断交付(每日聚合,下次启动送达,仅真机) | `crashes`, `hangs`, `diskWrites`, `cpuExceptions`(计数,不含堆栈) |

#### 核心转化漏斗(事件串联)

下载 → 完成引导 → 第一次语音记录 → 看到 paywall → 付费:

1. `app_launch(hasCompletedOnboarding=false)` — 首次启动(下载的代理指标)
2. `onboarding_step` → `first_voice_trial(stage=armed)` — 引导分步与完成
3. `recording_started` / `recording_outcome(outcome=success)` — 第一次语音记录
4. `paywall_shown(source=...)` — paywall 曝光
5. `purchase_initiated` → `purchase_succeeded`(或 `purchase_cancelled` / `purchase_failed` / `purchase_pending`) — 付费转化

> `purchase_succeeded` 已知窄窗竞态:`pending`(Ask to Buy)路径下,购买后立即执行的
> 对账与 `Transaction.updates` 推送可能对同一笔购买各记一条(`reconciled` +
> `pending_approval`),窗口毫秒级、真实审批间隔为分钟~小时级,概率趋近于零。
> 分析口径:按 `sessionID` + `productID` 短窗去重(与 `onboarding_step` 按 step 去重对称)。

#### `review_*` 口径限制(复盘漏斗,分析必读)

三环漏斗 `review_entry_impression`(session 去重)→ `review_flow_started`(每次流程一枚)→
`review_flow_finished`(每次收尾一枚):

- **曝光是「本次启动见过入口的用户数」,不是页面浏览量**——同一 app 会话反复进出统计页
  只记一次(去重标志生命周期=一次启动);入口卡不渲染的路径(设置深链注入不了
  store)不记,没见过入口不进分母。started/finished 不去重,分子按流程数计。
- **started 记在流程视图首次呈现(`.task`),不记在 init**——fullScreenCover 的
  内容闭包随父视图 body 重评估会重复执行 init(复盘内每次写库都触发回顾页
  `@Query` 更新),记 init 会让一个流程刷多枚 started。每次呈现一枚,
  「点了开始但没走完」以 started-without-finished 形式可见(漏斗流失口径)。
- `pendingCount`(started)与入口卡 N、卡堆输入同口径(=`ReviewFlowState.triageInput`):
  未完成 && 未划掉 && 一次性 && **非已排未来**(v5.1 决定人口,已排用户日=已有去向不进)。
- `decidedCount`(finished)= 账本「决定了 N 件」口径:排下周 + 今天就做 + 不做了 +
  拆小;批量推「稍后」不计(拍板 4)。
- `durationMS`(finished)= 流程首次呈现 → finishSession,含用户中途停留。
- 参数只有布尔/数字,**绝不带笔记文本**(PII 红线同全局)。

#### `parse_confirmed` / `parse_field_corrected` 口径(解析准确率,分析必读)

两个事件只传**枚举和数字**,回答三个问题:AI 解析结果用户改了多少、日期差几天、
哪类时间说法最容易错。任务书 `docs/task-parse-correction-telemetry.md`。

**`parse_confirmed`** 每次确认面板点确认记一枚,对比原始解析(`extractedTodos`
快照)与用户确认结果(按 `id` 配对):

- `extracted` = 原始条数;`kept` = 其中被确认保存的;`dropped` = 在面板里删掉的
  (不进任何字段统计);`added` = 面板手动新增的(不是 AI 解析结果,只进本计数,
  当前 UI 不支持,恒 0);`edited` = 至少改了一个字段的保存条数。
- 字段级计数(`dateEdited` 等):标题按去首尾空白比较;提醒按排序后的值比较
  (空数组 ≡ nil,顺序不产生误报);`added` 的条目不计入。
- `kinds` 是**各说法类型的分母**:保存条目按原始 `dueHint` 本地归类的计数,
  按 `expressionKind` 分组算错误率时用它做分母。
- Siri 新建不经过确认面板,不记本事件;它保存后的修改按 after_save 正常判定。

**`parse_field_corrected`** 只针对日期/时间两个字段记明细,`stage` 两个取值:

- `confirm_sheet`:面板里改的,每条待办每个被改的字段一枚。
- `after_save`:保存后在详情页又改的。**只有同时满足以下四条才记**(避免把
  正常改计划算成解析错误):
  1. `origin == .detail`(详情页直改)。首页「移到明天」、复盘排期
     (`origin == .app / .review`)是用户改计划,不记;
  2. 条目是 AI 解析来的(`source == .voice` 且 `extractionOutcome == .parsed`,
     含语音/键盘/Siri;日历导入与原文兜底的手动卡片不算);
  3. 距创建(`createdAt`)≤ 120 分钟;
  4. 这条待办的这个字段**第一次**被改(App Group UserDefaults 记「已上报的
     待办id+字段」,条目 48 小时过期,集合上限 500,超出删最旧)。

**`expressionKind`(时间说法类型)** 在手机本地按关键词归类,取值:
`none`(原始无日期)/ `relative_day`(今天/明天/后天/大后天)/ `weekday`
(星期几,含本周/下周/下下周/上周/周末)/ `month_part`(月初/月中/月底/月末)/
`relative_offset`(N 天/周/月/年后)/ `absolute_date`(具体日期)/ `holiday`
(节日)/ `time_only`(只有时间没有日期)/ `other`(认不出——占比高本身是信号)。
多类型同时命中按此顺序取第一个(「下周五下午三点」→ `weekday`)。规则三语
(中英日)并集匹配——内容语言跟随用户输入而非系统语言。

**指标算法**(SQL 见 `AIProxy/schema.sql` 末尾):

| 指标 | 算法 |
|---|---|
| 确认面板修改率 | Σ`edited` ÷ Σ`kept` |
| 删除率 | Σ`dropped` ÷ Σ`extracted` |
| 日期修改率(确认面板) | Σ`dateEdited` ÷ Σ`kept` |
| 日期修改率(含保存后) | `parse_field_corrected` 中 `field=date` 条数 ÷ Σ`kept` |
| 日期差分布 | `field=date AND change=changed` 的 `dayDelta` 直方图(重点 ±1、±7) |
| 哪类说法最容易错 | 按 `expressionKind` 分组:分子 = `field=date` 的 `parse_field_corrected` 条数,分母 = `parse_confirmed.kinds` 对应类型计数 |
| 分语言 | 以上全部按 `locale` 分组 |

## PII 红线

### ❌ 绝不上报

- 录音 transcript 原文
- Todo title / detail
- 日历事件内容（EventKit notes/title）
- 用户名 / 邮箱 / 电话
- 设备原始标识（IDFV/IDFA/MAC 地址）

### ✅ 可上报（脱敏后）

- 事件名 + 时间戳
- 匿名 session ID（每次启动 UUID，**不持久化**，仅本次会话内关联）
- 设备 ID（sha256 哈希，复用 AIProxy 已有匿名标识）
- 系统信息（iOS 版本、App 版本）
- 计数与时长（todosCount、durationMS、attempts）
- 文本摘要（`VoiceTodoLog.textSummary()`：chars / lines / exceedsLimit）
- 枚举与差值（`parse_confirmed` / `parse_field_corrected` 的计数、改动方式、
  dayDelta/minuteDelta、`expressionKind` 类型名）。
  **`expressionKind` 是手机上算出的类型**（`ParseExpressionClassifier` 本地关键词
  归类）：`dueHint` 原文只在本地消费，**不上传、也不写日志**
  （`ParseCorrectionTelemetry.swift` 全链路无 hint 日志）；`kinds` 编码串只含
  枚举名和数字。测试里有 PII 金丝雀（`testPIICanaryNeverAppearsInEventParams`）
  用可识别字符串验证标题与时间短语原文不出现在编码后的事件参数里。

> 同一条红线适用于 `ALERTING.md` 的客户端故障信标（`/v1/incident`）：信标只回答
> 「通不通」，不回答「用户说了什么」，绝不携带 transcript / Todo 标题。

## App Store Connect 隐私问卷

- 「追踪用户」：**否**
- 数据类型：按 Apple 口径（离开设备且被保留即算 collected）声明 4 类 ——
  Device ID（哈希）/ Purchase History / Other User Content / Other Usage Data，
  全部 App Functionality 或 Analytics 用途、不关联身份、不追踪。
  逐项答案与依据见 `APPSTORE_REVIEW_KIT.md` §2
- 关联文件：`VoiceTodo/PrivacyInfo.xcprivacy`（已按上述口径声明）

## 部署步骤（AIProxy）

1. **创建 D1 数据库**：
   ```bash
   wrangler d1 create voicetodo-telemetry
   ```
   把返回的 `database_id` 填入 `wrangler.toml`。

2. **初始化 schema**：
   ```bash
   wrangler d1 execute voicetodo-telemetry --file=./schema.sql
   ```

3. **配置 wrangler.toml**：
   - 取消注释 `[[d1_databases]]` 块，填入 `database_id`
   - 取消注释 `[triggers] crons = ["0 3 * * *"]`
   - 建议配置 `LOG_HASH_SALT`（不复用 APP_TOKEN）

4. **部署**：
   ```bash
   wrangler deploy
   ```

5. **验证**：
   ```bash
   # 触发 App 内事件后
   wrangler d1 execute voicetodo-telemetry --command "SELECT COUNT(*) FROM telemetry_events;"
   ```

## 查询示例

### 代理端：`extract_requests` 表（解析耗时监控）

代理每次 AI 解析（`mode=extract`）往 D1 `extract_requests` 写**一行**（2026-10-29 起，
任务书 `docs/extract-latency-monitoring-task.md`）：走了哪个服务商条目/模型/哪把
Key（**只存 secret 名，绝不存 Key 的值**）、试了几家、是否切到备用、上游首字耗时、
总耗时（流式按流结束时刻）、结果分类（`outcome`）与解析出的待办数。App 带的
`X-Extract-ID` 落在 `extract_id` 列，可与 `telemetry_events.extract_id` 精确关联。

- **写库失败不影响用户请求**（只 logWarn）；一个请求只写一行（failover 也只一行）
- 90 天保留，与 `telemetry_events` 同一个 Cron GC
- 汇总查询：`GET /v1/admin/extract-metrics?hours=24`（`X-Admin-Token` 鉴权，hours
  上限 168）——整体/按模型/按 Key 的成功率、P50/P95、429 次数、按 outcome 计数、
  `userLimitRejections`（窗口内被用户自己的额度/限速拦下的次数）
- 告警（cron 每 30 分钟）：最近 30 分钟样本 ≥20 次且 P95 > `ALERT_EXTRACT_P95_MS`
  （默认 20000）或成功率 < `ALERT_EXTRACT_SUCCESS_MIN`（默认 0.9）→ Telegram 推送，
  恢复后再推一条；两阈值在 `AIProxy/wrangler.toml [vars]` 可调
- 成功率口径：`success` / `cache_hit` / `empty_todos` 计成功；
  `client_disconnected`（用户主动取消）**不计入分母**、也不进 P50/P95；
  `quota_rejected` 按 `error_type` 分两类——用户自己的限制
  （`quota_exceeded`/`subscription_quota_exceeded`/`rate_limited`/
  `deepread_limit_exceeded`）不计入分母与耗时（按设计拦下，非故障），
  我方容量问题（`key_pool_full`/`global_budget_exceeded`(_pro)）照旧计为失败
- 常用 SQL（按模型成功率、按 Key 的 429、与 `telemetry_events` 联查）见
  `AIProxy/schema.sql` 末尾

```sql
-- DAU
SELECT date(received_at / 1000, 'unixepoch') AS day,
       COUNT(DISTINCT device_id) AS dau
FROM telemetry_events
GROUP BY day ORDER BY day DESC LIMIT 14;

-- 事件计数（最近 7 天）
SELECT event_name, COUNT(*) AS count
FROM telemetry_events
WHERE received_at > (strftime('%s','now','-7 days') * 1000)
GROUP BY event_name ORDER BY count DESC;

-- 录音失败率
SELECT
  SUM(CASE WHEN event_name = 'recording_outcome' THEN 1 ELSE 0 END) AS total,
  SUM(CASE WHEN event_name = 'recording_failed' THEN 1 ELSE 0 END) AS failed,
  ROUND(100.0 * SUM(CASE WHEN event_name = 'recording_failed' THEN 1 ELSE 0 END) /
        NULLIF(SUM(CASE WHEN event_name = 'recording_outcome' THEN 1 ELSE 0 END), 0), 2) AS failure_rate
FROM telemetry_events
WHERE received_at > (strftime('%s','now','-7 days') * 1000);

-- 某设备最近事件流
SELECT event_name, event_timestamp, params
FROM telemetry_events
WHERE device_id = 'sha256:xxx'
ORDER BY received_at DESC LIMIT 50;
```

## 数据保留

- **D1 保留**：90 天，由 Cron Trigger（每天 03:00 UTC）自动清理
- **本地队列**：7 天 GC，超出容量 500 时丢老的
- **不上报到第三方**：所有数据留在 VoiceTodo 自己的 Cloudflare 账户

## 关闭遥测

用户可在 App 内「设置 → 诊断与隐私 → 匿名诊断上报」关闭（2026-09-23 实现，
`TelemetrySettings`，App Group 存储，默认开启）。关闭后：
- 本地 `Telemetry.record()` 仍可调用，但 `TelemetryUploader` 不再上报（队列原样保留，7 天 GC 兜底）
- BGProcessingTask 不再 schedule；重新开启后下次进后台即恢复调度
- 与 `PRIVACY_POLICY.md` "You can turn diagnostic reporting off at any time in the app's settings" 的承诺对齐

## 后续扩展（不在当前 plan）

- **漏斗分析（C 类）**：上线后观察 1-2 周再决定
- **看板**：D1 直接 SQL 查询足够，后续可接 Grafana Cloud 免费层
- **实时上报**：不做（进后台补报一次 + 充电联网批量上报是用户决策;2026-11-26 M1 起）
- **A/B 测试**：未来需求

## 相关文件

| 文件 | 用途 |
|------|------|
| `Protocols/Telemetry.swift` | 事件枚举 + 入口 |
| `Protocols/TelemetryQueue.swift` | 持久化队列 |
| `App/TelemetryUploader.swift` | 批量上报 + BGTask |
| `VoiceTodo/PrivacyInfo.xcprivacy` | 隐私 manifest |
| `AIProxy/worker.js` | `/v1/telemetry/events` endpoint |
| `AIProxy/schema.sql` | D1 表结构 |
| `AIProxy/wrangler.toml.example` | 部署配置示例 |
| `LOGGING.md` | 本地日志规范（与遥测区分） |
| `ALERTING.md` | 实时告警设计（与遥测的分工见该文档「与 TELEMETRY.md 的分工」一节） |
