# App Intents 能力面(Siri / 快捷指令 / 聚焦搜索 / Apple Intelligence)

> 更新:2026-12-30 · 代码:`App/Intents/`、`App/TodoSystemIndexSync.swift`
> 目标:让 Siri、快捷指令和 Apple Intelligence 这类 Agent 能**直接调用** VoiceTodo
> 读写待办,而不是绕过它。Agent 负责理解用户的话,最后还是要把待办写进某个地方、
> 在准点由某个东西提醒——这一层要做到「可被调用」。

## 1. 能力一览

| Intent | 做什么 | Siri 短语 | 输出值 | 备注 |
|---|---|---|---|---|
| `StartRecordingIntent` | 打开 App 立即录音 | ✅ | — | Action Button / 控制中心 |
| `AddTodoIntent` | 一句话经 AI 拆成多条 | ✅ | `[TodoEntity]` | 耗 AI 额度、需 AI 同意;兜底存原文 |
| `GetTodayTodosIntent` | 今天要做的事 | ✅(新) | `[TodoEntity]` | 今天到期 + 今天的重复任务 + 逾期未完成 |
| `CompleteTodoIntent` | 标记完成 | ✅ | `TodoEntity` | 重复任务只完成今天这一次 |
| `OpenTodoIntent` | 打开详情页 | ✅(新) | — | `OpenIntent`;聚焦搜索点击也走它 |
| `DeleteTodoIntent` | 删除 | ✅ | — | |
| `QueryTodosIntent` | 按状态 + 时间范围查询 | ✅ | `[TodoEntity]` | 新增 `scope`(不限/今天/逾期) |
| `CreateTodoIntent` | 按结构化字段新建(新) | — | `TodoEntity` | **不经 AI**,见 §3.1 |
| `ReopenTodoIntent` | 恢复未完成(新) | — | `TodoEntity` | |
| `ToggleTodoIntent` | Widget 打勾 | — | — | `isDiscoverable = false`,快捷指令里不显示 |

没注册短语的 intent 仍出现在快捷指令 App 里,对系统同样可见(Siri / Apple Intelligence 能调用 App Intents 时可以用到)。
一个 App 最多 10 个 App Shortcut,目前用了 7 个。

`TodoEntity` 暴露的属性(`@Property`,快捷指令「获取 xx 的详细信息」/ 过滤可用):
标题、备注、截止时间、是否完成、是否重复、优先级、分类。`Priority` / `TodoCategory`
已是 `AppEnum`(`App/Intents/TodoAppEnums.swift`),可直接作参数。

## 2. 这次修掉的既有问题

1. **按名字找待办从未生效**:`TodoEntityQuery` 只遵循 `EntityQuery`,`entities(matching:)`
   不是它的协议要求,系统不会调用。改为遵循 `EntityStringQuery`;同时匹配范围从
   「前 40 条未完成」扩到全部未完成 + 最近 200 条已完成,并按 完全相同 > 前缀 > 包含 排序,
   忽略大小写/全角半角(`TodoEntityMatcher`)。
2. **「完成 ${todo}」短语里的待办名从不刷新**:带实体参数的 App Shortcuts 需要在数据变化后
   调 `updateAppShortcutParameters()`,此前没有任何地方调用。现在由 `TodoSystemIndexSync`
   (App 内改动)和 intent 写库后统一调用。
3. **快捷指令编辑器里参数摘要显示原始 key**:Xcode 提取的 key 是 `siri.complete.summary ${todo}`
   这种 `${参数}` 形式,译文却写在已 stale 的 `%@` 版本上。已迁移译文并删掉 4 个 stale key。
4. **重复任务完成态**:`TodoItem.isCompleted` 对重复任务恒为 false,Siri 完成「每天吃药」后
   再查询仍显示未完成。现由 `TodoEntityFactory` 按今天的 `TodoOccurrenceCompletion` 补算。
5. **查询报数错误**:超过 10 条时 Siri 报的是截断后的条数。现在报筛选后的总数,
   snippet 显示前 5 条 +「还有 N 条」。
6. **冷启动深链**:通知点击 / 打开待办在 HomeView 挂载前写入的 `deepLinkTodoId`
   因 `onChange` 不对初始值触发而被忽略,HomeView `onAppear` 现在补消费一次。
7. **凌晨在 Widget / Siri 打勾记错日子**:`ToggleTodoMutation` 用自然日记重复任务的完成记录,
   而 Widget 读的是用户日(`DayClock`)。用户把一天起点设成非 0 点(比如 3 点)时,凌晨 1:30
   在 Widget 打勾会记到「明天」那一次,Widget 上看起来没勾上。现在写入也按用户日,与 Widget、
   App 内今日视图同口径(与 docs/day-clock-day-boundary-inconsistencies.md 是同一类问题)。
   一天起点为 0 点(默认)时行为不变。

## 3. 设计决定

### 3.1 结构化新建不经 AI、不占额度

`CreateTodoIntent` 收的是已经结构化好的字段:用户在快捷指令里自己填的,或 Apple
Intelligence 已经理解完语义后传来的。和用户在 App 详情页手动改字段同性质,所以不调 AI、
不占免费额度、不需要 AI 处理同意。AI 额度限制的是「AI 拆句」这项有成本的能力,
不是「新建待办」本身。

- 日期参数只选日期时快捷指令传来当天 00:00,按**全天待办**处理(`CreateTodoDraft.hasExplicitTime`);
  代价是真想定在午夜 0 点的会变成全天,可接受。
- 有钟点时套用 App 的「默认提前提醒」设置,与 AI 新建同口径。
- 遥测:`todo_saved(source: intent_create)`。按事件名统计的 R1/R4 会算进去(它确实是一次捕捉);
  只看语音捕捉时按 `source` 排除。

### 3.2 聚焦索引只放未完成的待办

`TodoEntity` 是 `IndexedEntity`。`TodoSystemIndexSync` 订阅 `TodoStore.todos`,按指纹差量
写入/移除(拖动排序不触发重建);冷启动全量重写一次,并用持久化的 ID 集合清掉 App 不在时
变得不该在索引里的条目(如在 Widget 里完成的)。intent 写库后经 `TodoSystemIndex` 就地更新。

- 索引内容来自 `displayRepresentation`,副标题用**绝对日期**(「1月20日 · 9:00」)。
  相对日期(「明天」)写进索引后第二天就是错的;snippet 里仍用相对日期(`dueText`)。
- 用户可在 设置 → Siri → VoiceTodo 关掉「在搜索中显示内容」,系统层面生效。
- 索引失败只记日志,不影响写库。

### 3.3「今天」的口径

`.today` = 今天到期 / 今天发生的重复任务 / 覆盖今天的跨天事件 **+ 逾期未完成**,
与系统「提醒事项」的「今天」一致。一天的起点用 `DayClock`(与 Widget / 今日视图同口径),
重复任务「今天这一次」的完成记录也按同一个用户日读写(见 §2 第 7 条),
保证「完成 → 查询」读写同一条记录。

## 4. 没做的,以及原因

- **改期 / 编辑待办的 intent**(「把看牙改到周五」):写 dueDate 会牵动三处——系统日历镜像
  (补审 #8 的结论是不在 intent 里复刻 EventKit 操作,以免把日历权限请求带进 Siri;日历清理归哪一层
  仍待拍板,见 docs/review-findings-unreviewed-modules.md #8)、复盘埋点的 `deferred` 事件
  (origin 集合不含 widget / intent,前提正是「intent 没有改 dueDate 的入口」,见
  docs/todo-review-flow-design.md 拍板 5)、通知重排。需要先对前两处拍板再做。
- **Apple Intelligence 的 intent schema**(`@AssistantIntent(schema:)` 一类):没有套。这次没有核实
  目前公开的 schema 域里有没有待办 / 提醒类;如果有,给 CreateTodoIntent / CompleteTodoIntent 套上对应
  schema 能让 Apple Intelligence 调用得更稳,值得单独查一次。

## 5. 真机验收清单

本次改动在 Linux 环境写成,**未经编译**。合并前请在 Xcode 里编译并跑 `VoiceTodoTests`
(新增 `VoiceTodoTests/Intents/` 下 5 个测试文件,`WidgetTodoFilterTests` / `TelemetryTests`
各补一条),再在真机上过一遍:

1. 快捷指令 App → 新建快捷指令 → 搜「VoiceTodo」:能看到 新建待办 / 恢复为未完成 / 今天的待办,
   看不到「Toggle Todo」;各动作的参数摘要显示正常文案(不是 `siri.xxx` key)。
2. 「新建待办」填标题 + 只选日期 → App 里是全天待办;选日期 + 时间 → 有钟点,且按默认提前量提醒。
3. 「查询待办」接「对每一项重复」+「获取待办的标题」,能拿到结构化字段。
4. Siri:「VoiceTodo 今天有什么待办」/「What's on today in VoiceTodo」/「VoiceTodoで今日のタスク」。
5. Siri:先在 App 里新建「买菜」,再说「在 VoiceTodo 完成 买菜」——不打开 App 也能命中(验证短语参数刷新)。
6. 每日重复任务:Siri 完成后问「今天有什么」,它不再出现在未完成里。
7. 聚焦搜索搜待办标题能看到未完成的待办,点开进详情页;完成后再搜,不再出现。
8. App 完全退出后,从聚焦搜索点一条待办冷启动,能直接进详情页。
9. 设置里把一天起点改成凌晨 3 点,凌晨 0–3 点之间在 Widget 上勾一条每日任务:Widget 和 App 里都显示已完成。
