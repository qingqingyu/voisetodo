# 任务书：稍后里的大任务，一次只拿一步

> 2026-12-25 起草。状态：**A、B、C 的代码写好了，还没编译，也没在真机上试过。D、E 等你试过 C 再写。**
> 原型：`docs/prototypes/later-one-step.html`，可以直接操作。
> 代码基线：`main` @ `5604f66`。下文行号都按这个版本，动手时先按符号名找。
>
> §0 是给你看的。§1 以后是写代码时照着做的。

---

## 0. 先看这里

### 0.1 做完以后你会看到

1. **右滑，露出一个清单小图标。** 稍后里的任务往右滑，左边露出一个橙色细线的清单图标，没有底色，也没有字。滑开的地方都是圆角。点它，或者一滑到底，任务下面就地展开三步，第一步已经选好。
2. **只有一步进今天。** 点「今天先做这步」，这一步出现在今天，下面小字写「整理旧照片并导出备份 · 1/3」。原任务先收起来，稍后不会变长。
3. **做完一步，递上下一步。** 底部提示「做完 1/3。下一步：筛掉重复和废片」，右边是「接着做」。不点也行，原任务回到稍后，下一步写在它下面。
4. **当天没做，自动收回。** 第二天这一步不再出现，原任务回到稍后，还是同一步等着。不算过期。
5. **放久了提醒一件。** 稍后里满 5 天没动的，一天最多挑一件，把第一步写在它下面，旁边是「今天做」。没理它，7 天内不再提。再提时多一个「不做了」。

### 0.2 图标和圆角

图标是一份缩进的清单：上面一条，下面两条往里缩，意思是一件事拆成几条。它和任务前面的房子、标签、公文包是同一种画法：细线条，没有底色。颜色和「今天做」一样，是橙色。
之前的深色圆底剪刀不用了。复盘里的「拆小」现在也是剪刀，会一起换成这个，同一个动作只留一个图标。
字还留在两个地方：长按菜单里（忘了图标是什么意思时能看到），以及 VoiceOver 朗读。左滑「删除」的按钮不动。

滑开时，滑走的那一行和它留下的空位原来是直角，现在都是圆角，和卡片外圈一样大（16）。左滑删除时也一样。

### 0.3 四件我先替你定了的事

不同意哪条，直接说。

| 我先这样定 | 原因和代价 |
|---|---|
| 没做完的那一步第二天收回稍后，不进「之前还有 N 件没做完」 | 它本来就是从稍后拿出来试一下的，不该变成欠账 |
| 提醒前由 AI 先想好第一步，但要等用户自己用过一次「拆小」以后才开始，一天最多一次 | 不提前想，提醒只能问「先拆小？」，点了还要等几秒。代价是任务标题会在没点按钮时发给 AI，所以同意说明和隐私政策要各补一句。不扣用户额度，费用算你的 |
| 提醒节奏：满 5 天、一天一件、隔 7 天 | 三个数写在同一处，用几天不顺手再调 |
| 进度条照 2026-10-09 定的规则：列表里看得见的都算 | 每做完一步，总数会加 1，例如 2/7 变成 3/8 |

### 0.4 第一版先不做

- 今天列表和有日期的任务不能右滑拆，只做稍后。
- 展开的几步不能手写，也没有「说一句」。进了今天以后，可以像普通任务一样改标题。
- 复盘里的「拆小」不改，还是一次放进好几条。
- 没有推送通知。Siri 念列表时，原任务和那一步可能都会念到。

### 0.5 顺序

先请你在真机上过一遍 `c66c388`、`cff2a1a`、`5604f66` 三个标着「未验证」的首页改动。新代码会叠在它们上面。

| 提交 | 内容 | 你能看到什么 |
|---|---|---|
| A | 小修复：没同意过 AI 处理的人，复盘「拆小」不再把标题发出去 | 没同意时，表单直接让你手写 |
| B | 数据和规则，带单元测试 | 看不到变化 |
| C | 右滑、滑开时的圆角、拆步、只进一步、撤销 | **到这里就能用了** |
| D | 做完接下一步 | 提示和「接着做」 |
| E | 放久提醒、提前想好第一步、「不做了」 | 完整效果 |

停在任何一个提交都能发版。每个提交交给你时，附上 §6 里对应的几条真机检查。

---

## 1. 规则

### 1.1 数据

`TodoItem` 加两个可选字段，属于轻量迁移，按 `docs/swiftdata-schema-v1-baseline.md` 更新快照测试后照常发版。

- `stepPlanRaw: String?`：步骤，JSON。
  `{"v":1,"small":false,"steps":[{"t":"把手机相册导到电脑","id":"<步骤任务的 UUID，没拿出来过就没有>","done":false}]}`
- `laterSince: Date?`：最近一次放进稍后、拿走一步或做完一步的时间。空就用 `createdAt`。

拿进今天的那一步是一条普通 `TodoItem`，`parentTodoId` 指向原任务（字段已经有了）。
原任务**不写** `abandonedAt`，这是和现有 `splitTodo` 的根本区别。

### 1.2 藏谁露谁：只有一条规则

`LaterSteps.hiddenIDs(in:today:stillInPlace:calendar:) -> Set<UUID>`

看每一条没做完的步骤任务。前提是它的原任务有步骤、没完成、没划掉，并且这条步骤没被改成重复任务：

- 只认登记在步骤清单里的任务。复盘「拆小」的子任务也有 `parentTodoId`，但不在清单里，不受影响。
- 日期是今天或以后：藏原任务，露步骤。
- 日期已过，或者没有日期：藏步骤，露原任务。

这一条同时管住了「第二天自动收回」「把步骤移到稍后」「把步骤移到明天」，不需要定时任务。小组件约 30 分钟刷新一次，过了零点最多晚这么久跟上。

- `today` 用语义今天（`semanticToday` / `DayClock.startOfUserDay`），不要用自然日。
- `stillInPlace` 传 `deferredCompletionIDs`。刚勾掉的 0.75 秒里那一行还留在原位，原任务先别冒出来。

### 1.3 拿一步

1. 把选中的步骤提到没做完的最前面。小字里的「1/3」永远是「已做完的 + 1 / 总数」。
2. 这一步已经有没做完的任务（上次没做完收回的），就用 `rescheduleUpdate` 的写法挪到今天，用户改过的标题和备注都还在。它没有日历事件时只写库，不走 `updateTodoDetail`，不然开着日历同步会补建一个事件。没有就新建一条：标题是步骤文字，日期今天，没有钟点，分类、优先级、语言跟原任务。
3. 写 `laterSince`。
4. 撤销：步骤恢复原样，新建的删掉，挪过的改回原日期。

「接着做」点下去时重新取当前的下一步，不用弹提示那一刻记下的。用户可能刚把上一步取消勾选。

### 1.4 勾选联动

写成一个共用函数，`TodoStore.toggleComplete` 和 `ToggleTodoMutation.apply` 都调。后者管小组件和 Siri。

- 勾选或取消勾选步骤任务：同步 `done`。原任务已划掉时也要同步。
- 全部做完：原任务自动完成。
- 取消勾选：只有**之前是全部做完**的，才把原任务改回未完成。用户自己勾掉的原任务不动。
- 原任务**刚变成**完成、被划掉、被删除、在复盘里被 `splitTodo`：删掉手上没做完的步骤任务。带系统日历事件的不删，露出来当普通任务，因为数据库这一层删不了日历事件。
- 点「换一批」等于重来：手上没做完的步骤任务用 `coordinator.deleteTodo` 删，日历事件一起清掉。
- 步骤任务自己被删除或「不做了」：当作还没拿出来过。原任务回到稍后，同一步还在，也可以在展开区改选别的步骤。
- 联动改了别的条目时，`TodoStore` 要 `refreshTodos()`，不能只更新被点的那一行。

### 1.5 提醒谁

- 只在今日 tab、并且正在看今天的时候。
- 按稍后的显示顺序取第一件：离 `max(createdAt, laterSince)` 满 5 个用户日，7 天内没提过。当天选定后不换。
- 真的显示出来才算提过一次。第二次起换成「还想做吗？」，多一个「不做了」。
- 已经做过至少一步的原任务，下一步一直写在它下面，这不算提醒。
- 历史存 App Group UserDefaults，照 `ReviewPinningStore` 写（锁、JSON、清理不存在的 id）。

### 1.6 这些规则试过了

§1.2–1.4 先写成一个小的 Swift 模拟，随机跑了 120 万次操作：拿一步、勾选、取消勾选、移到稍后、移到明天、换一批、删除、不做了、过一天、撤销。
没有出现原任务和步骤都看不见、两个同时出现、过期步骤露在外面、完成状态对不上。

模拟抓到过一处错：手动勾掉原任务后，再取消勾选其中一步，那一步会被删掉。§1.4 里「刚变成」三个字就是为它加的。
写代码时，把同样的随机测试放进 `LaterStepsTests`。

---

## 2. 改哪些文件

### 提交 A：复盘「拆小」补同意检查

现状有两处对不上：

- 没同意过的人在复盘里点「拆小」，标题照样会发给 AI，而同意卡上写的是「你已保存的待办仍只留在本机」。录音、键盘输入、笔记、深读都有检查，只有这里漏了。影响的是从旧版本升级上来、还没点过同意的人，新装的人不同意就过不了引导页。
- 隐私政策写着待办内容不会上传。有了「拆小」以后，这句话对所有人都不准了。

改法：

- `UI/Review/Flow/ReviewStepTriage.swift` 的 `startSplitLoad`（930）：开头加 `guard AppGroupConfig.aiConsentGranted()`，没同意就 `splitPhase = .failed`，走现成的手写路。打开、换一批、说一句都从这里过。这里不弹同意卡，避免和正在弹出的表单抢位置。
- `PRIVACY_POLICY.md` 第 61 行：改成「只有用到拆小时，才会发送那条任务的标题」。第 102、107、113 行同步。线上页面不在这个仓库，要你自己更新。

### 提交 B：数据和规则

- `Store/SwiftDataModels.swift`、`Protocols/Models.swift`：加两个字段，`init`、`toData()`、`from(_:)` 一起补。
- 新文件 `Protocols/Domain/LaterSteps.swift`：步骤的编解码、`hiddenIDs`、拿一步和联动的纯计算。
- 新文件 `Store/LaterStepLinkage.swift`：联动里要读写数据库的部分。
- 两个新文件 App 和小组件都要编译：`project.yml` 里 `VoiceTodoWidget` 的源文件清单（147 行起）各加一行，`project.pbxproj` 一起登记。
- `Store/TodoStore.swift`：加 `saveStepPlan`、`takeStep`、`undoTakeStep`；`toggleComplete`（257）、`delete`（284）、`abandon`（410）、`splitTodo`（614）接联动；`updateFull`（301）里日期从有变成没有时写 `laterSince`。
- `App/Intents/ToggleTodoIntent.swift` 的 `ToggleTodoMutation.apply`（110）：非重复分支接联动。
- `Protocols/TodoStoreProtocol.swift`：新协议 `LaterStepWriting`，只并进 `ReviewFlowStore`（266）。首页用已有的 `reviewStore` 写库，`MockStore` 和测试替身都不用改。没注入时右滑不出现。

### 提交 C：右滑、拆步、只进一步

- `UI/Home/HomeSelectedDayListView.swift` 的 `todoRow`（521）加右滑。不要加在 `unscheduledTodoCardBase`（574）上，已完成的行也用它。

  ```swift
  .swipeActions(edge: .leading, allowsFullSwipe: true) {
      Button { onSplit(todo) } label: {
          Label {
              Text(String(localized: "review.flow.triage.action.split"))
          } icon: {
              Image(uiImage: LaterStepIcon.swipe)   // 颜色画在图里，原因见 §4
          }
      }
      .labelStyle(.iconOnly)          // 只留图标；VoiceOver 仍读「拆小」
      .tint(WarmTheme.background)     // 和页面底色一样，看起来就是没有底
  }
  ```

- 图标用系统符号 `list.bullet.indent`，和分类图标的 `house`、`tag`、`briefcase` 是同一套，细节以系统符号为准，和原型画的会有一点出入。在 `LaterStepViews.swift` 里放一个 `LaterStepIcon`：
  - `name` 是符号名，长按菜单和复盘直接用。
  - `swipe` 给滑动按钮用：`UIImage(systemName:withConfiguration:)`，20pt、regular，再 `withTintColor(UIColor(WarmTheme.primaryText), renderingMode: .alwaysOriginal)`。
- 复盘的 `padSplitButton`（`ReviewStepTriage.swift` 739）把 `"scissors"` 换成同一个符号名。白色圆底不变，和旁边三个按钮一致。
- `UI/Shared/GroupedCardRow.swift` 加滑开时的圆角。现在行底是自己画的（`listRowBackground`），只有整张卡的头尾是圆角，中间的行一滑开就是直角。
  - 行底抽成一个小视图，用 `onGeometryChange` 看自己有没有横向移动、往哪边。坐标用列表自己的（`.named`），不用 `.global`，不然整页横移时所有行都会变圆。状态放在行底里面，滑动途中不重画整行。
  - 滑开的行：四个角都用 `WarmRadius.section`，0.2 秒过渡，收回时变回原样。
  - 上下两行：只圆朝着空位的那个角。列表的 environment 里放一个 `@Observable`，记下哪个分区的第几行滑开了、往哪边，邻行读它。`groupedCardRow` 为此多收两个参数：分区和序号。
  - 今天、稍后、待定日期、已完成都用这个文件，左滑删除一起生效。「没能识别」的卡有自己的形状，不动。
- 展开区和「下一步」那一条放在**同一行里**：卡片按钮外包一层 `VStack`，下面接新文件 `UI/Home/LaterStepViews.swift` 里的视图，按钮用 `.buttonStyle(.plain)`。`ForEach` 里多出一行会让 `.onMove` 的下标错位。展开时关掉这一行的拖动和左右滑。行高不用加档，`groupedCardRow` 给的是最小高度。
- `UI/Home/WarmTodoCard.swift`：长按菜单（432）加「拆小」，图标加字，只在稍后没做完的行出现。第二行支持「原任务 · 1/3」，`hasMetadataLine`（177）同步。
- `UI/Home/HomeView.swift`：用 `hiddenIDs` 算一次，传给三处：
  - `HomeCalendarState.make`（1901）：`store.todos` 和 `occurrencesByDay` **都要过滤**。有日期的行来自月历缓存，不是 `store.todos`。
  - `selectedDayStats()`（1304）。
  - `overdueTodosForList`（1875）。
- `Protocols/Domain/WidgetTodoFilter.swift`、`ReviewFlowState.triageInput`（`ReviewFlowView.swift` 407）：同一条规则。`pendingOneOffCount` 不改，手上有一步时会多算 1，不影响复盘流程。
- 拆步请求：先过 `coordinator.ensureAIConsent()`，再调 `coordinator.reviewSplitter`。拆好就存进 `stepPlanRaw`，下次打开不再调用。做过至少一步以后，展开区只列剩下的步骤，不给「换一批」。
- 「已经够小」：`splitSteps` 加一个参数，在标题后面补一句「如果这件事 20 分钟内就能做完，只返回它自己这一条」，三种语言各一句，写法照 `alternativeInstruction`。**代理不用改，也不用部署。** 只返回一条时显示「这件已经够小了，不用拆。」和「今天就做」。
- 没拆出来：显示「没拆出来，检查一下网络再试。」和「重试」。

### 提交 D：做完接下一步

- `HomeView.handleToggleFeedback`（521）之后：勾的是步骤任务，就用底部那条提示（`addedToast…`）显示进度和「接着做」。最后一步显示「整件做完了：…」。
- 做过至少一步的原任务，在稍后里一直带着「下一步 · 2/3」和「今天做」。

### 提交 E：放久提醒

- 新文件 `Protocols/LaterNudgeStore.swift`：提醒历史、5 / 7 / 1 三个常量、「首页用过拆小」的标记。
- 四种样子：有第一步、还没拆（「先拆小？」）、已经够小（「今天做掉？」）、第二次（「还想做吗？」加「不做了」，用现成的 `abandonTodo`，带撤销）。
- 提前想好第一步，要同时满足：同意过 AI 处理、在首页成功拆过一次、今天还没提前拆过、选中的任务没有步骤。失败不重试，退回「先拆小？」。
- `aiconsent.body` 三种语言和隐私政策各补一句：用过拆小以后，放久的任务标题会提前发送，用来想好第一步。
- 遥测加一个事件 `later_step`：`stage` = shown / taken / done / dropped，`source` = swipe / menu / nudge / toast / next。不带任务文字。更新 `TELEMETRY.md`。

---

## 3. 不要做

- 不改 `splitTodo` 的行为，不改代理，不加新的数据库表。
- 不记 `split` 事件。它现在的意思是「原任务已划掉」，这里的原任务还在。
- 不把步骤写进系统日历。新建时不写；用户自己改了步骤日期的，按现有规则走。
- 不动左滑删除的行为、56 / 76 两档行高、今日列表的排序。
- 不做首次引导动画。提醒条和长按菜单已经能让人知道有这个功能。

---

## 4. 风险

1. **滑动可能卡。** 有人报过 iOS 26.6 上，行高不一样的列表慢慢拖滑动按钮会卡（[Apple 论坛 843465](https://developer.apple.com/forums/thread/843465)），官方没有回复。现在的列表已经有两种行高，展开区会更高，真机重点看。
2. **图标可能带上字、变白，或者多出一个底。** iOS 26 的滑动按钮默认是图标加字，[去掉字的写法](https://nilcoalescing.com/blog/ShowIconsOnlyInSwiftUISwipeActionsOnIOS26)来自网上资料。系统还会把滑动按钮里的符号图标一律变成白色，改颜色不管用，所以用自带颜色的图片（[Apple 论坛 773175](https://developer.apple.com/forums/thread/773175)，只看到搜索摘要）。都没在真机上试过。去不掉底，就用浅橙底（`WarmTheme.primaryTint`）配橙色图标；图标还是变白，就用橙底（`WarmTheme.primaryDark`）配白色图标。都不回到深色底。
3. **滑开时的圆角可能量不到。** iOS 26 的邮件 App 滑动时，行会自动变圆角，自己画的行底多半没有这个效果（[Apple 论坛 811328](https://developer.apple.com/forums/thread/811328)，只看到搜索摘要，没读到原文）。自己量横向位移的办法也没找到能确认的资料，所以做 C 时先试这一条。量不到，就往上找到系统的 `UICollectionViewCell`，看 `configurationState.isSwiped`。还不行就先保持直角，功能不受影响。iOS 27 有现成的回调 [`onPresentationChanged`](https://developer.apple.com/documentation/swiftui/view/swipeactions(edge:allowsfullswipe:content:onpresentationchanged:))，但 App 最低支持 iOS 26，不能只靠它。
4. **「已经够小」不一定判得准。** 拿 10 个真实标题试，5 大 5 小。不准再改代理的提示词。
5. **旧数据升级。** 用带数据的上一版覆盖安装，App 和小组件都要能打开。

---

## 5. 测试

- `VoiceTodoTests/Protocols/LaterStepsTests.swift`：§1.2–1.4 的每一条，加固定种子的随机操作。
- `VoiceTodoTests/Store/LaterStepStoreTests.swift`：拿一步、撤销、联动、收尾、带日历事件的不删、坏 JSON 当作没有步骤。
- `HomeCalendarStateGroupingTests`、`WidgetTodoFilterTests`：原任务和过期步骤都不出现，月历格子里也不出现。
- `StoreTests` 的字段快照，`TelemetryTests` 的新事件。

云端这边没有 Xcode，只能查语法、跑不依赖 Apple 框架的规则测试。构建、全量单元测试和真机要在你的 Mac 上跑。

---

## 6. 真机检查

| 提交 | 做什么 | 应该看到 |
|---|---|---|
| A | 在 Xcode 断点里执行 `AppGroupConfig.setAIConsentGranted(false)`，再去复盘点「拆小」 | 直接是手写，没有请求发出去 |
| B | 用带数据的上一版覆盖安装 | 任务都在，小组件正常 |
| C | 稍后里慢慢右滑、快速一滑到底，各 5 次 | 只有橙色细线的清单图标，没有字，没有深色圆底；不卡；一滑到底直接展开 |
| C | 滑开第一行、中间一行、最后一行，左右各一次 | 滑走的那一行四个角是圆的，上下两行朝着空位的角也是圆的；收回后还是一整张卡，没有缺口 |
| C | 点「今天先做这步」，再点「撤销」 | 今天多一步、稍后少一件；撤销后完全复原 |
| C | 拿一步以后看桌面小组件 | 只有那一步，没有原任务 |
| C | 拿一步不做，把系统日期往后调一天 | 那一步不见了，原任务回到稍后，过期横幅里没有它 |
| C | 右滑「买牛奶」这类小事 | 「这件已经够小了，不用拆。」 |
| D | 勾掉那一步，点「接着做」 | 下一步进今天，小字变成 2/3 |
| D | 在小组件上勾掉最后一步，回到 App | 原任务也完成了 |
| E | 把系统日期往后调 5 天，打开 App | 只有一件带提醒；再调一天，换成另一件或没有 |
| E | 开飞行模式，再往后调一天，轮到一件没拆过的 | 显示「先拆小？」，没有报错 |

---

## 7. 新文案

已有的直接用：拆小、换一批、不做了、今天就做、正在想怎么拆…、撤销、重试、收起。
「先拆成三步试试」不能直接用：AI 会给 2 到 4 步，所以另加了带数字的 `later.step.header`。

| 键 | 中文 | English | 日本語 |
|---|---|---|---|
| `later.step.header` | 先拆成 3 步试试 | Try it in 3 steps | まず3ステップに分けてみましょう |
| `later.step.remaining` | 还剩 2 步 | Steps left: 2 | 残り2ステップ |
| `later.step.take` | 今天先做这步 | Do this step today | 今日はこのステップから |
| `later.step.today` | 今天做 | Today | 今日やる |
| `later.step.next` | 下一步 · 2/3 | Next step · 2/3 | 次のステップ · 2/3 |
| `later.step.taken` | 今天先做这步，剩下 2 步收着 | Just this step today, 2 more saved | 今日はこのステップだけ。残り2つは後で |
| `later.step.taken_last` | 最后一步放进今天了 | Last step moved to today | 最後のステップを今日に移動しました |
| `later.step.done` | 做完 1/3。下一步：… | 1/3 done. Next: … | 1/3 完了。次：… |
| `later.step.continue` | 接着做 | Keep going | 続ける |
| `later.step.all_done` | 整件做完了：… | All done: … | すべて完了：… |
| `later.step.small` | 这件已经够小了，不用拆。 | This one is already small enough. | これ以上分けなくて大丈夫です。 |
| `later.step.failed` | 没拆出来，检查一下网络再试。 | Couldn't split it. Check your connection and try again. | 分割できませんでした。通信環境を確認してください。 |
| `later.nudge.step` | 放了 6 天，先做这一步 | 6 days here. Start with this | 6日そのまま。まずはこのステップ |
| `later.nudge.ask` | 放了 6 天。先拆小？ | 6 days here. Split it first? | 6日そのまま。先に分割しますか？ |
| `later.nudge.small` | 放了 6 天。今天做掉？ | 6 days here. Do it today? | 6日そのまま。今日やりますか？ |
| `later.nudge.again` | 放了 13 天。还想做吗？ | 13 days here. Still want to do it? | 13日そのまま。まだやりますか？ |
| `later.nudge.first_step` | 先做一步 | Do one step | まず1ステップ |
