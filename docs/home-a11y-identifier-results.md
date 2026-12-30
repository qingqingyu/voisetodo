# 结果文档：首页子元素的测试标识被容器覆盖（a11y identifier 污染）

> 任务书：`docs/home-a11y-identifier-task.md`。2026-12-09 起草并实施，2026-12-10 双 review 收敛后定稿，按任务书 §6 的格式写。
> 原始层级证据在 `docs/home-a11y-identifier-dumps/`（采集方式与状态对照见该目录的 README）。

## 0. 结论

- 首页子元素的 identifier 恢复可查：`RecordFAB`、`TodayTabButton`、`CalendarTabButton`、`HomeSettingsButton`、`HomeStatsBadge`、`MonthGridCell_*`、`InputSendButton` 等在改后都能按 identifier 查到；容器 `HomeRootView` / `HomeHeader` / `MonthHomeView` / `BottomInputPanel` 和列表 `TodoList` 也都能查到，且 identifier 只落在容器自己身上。
- S11 由失败变通过。新加的回归测试在基线上失败（21 条断言）、改后通过。
- VoiceOver：月视图元素（星期标题、格子）、周条元素、输入面板的 label、提示、自定义动作改前改后逐项一致，frame 不变。周条 `WeekStripCard` 没有加 `.contain`——加了会让周条的日期按钮丢掉「上一周 / 下一周」动作（任务书 §4.2 的兜底条款）。
- **一处顺序变化，需要拍板**：今日 tab 下，录音按钮在 a11y 元素序列里从「任务列表之前」挪到了「任务列表之后」（§6.4）。展开态、收起态、输入面板的顺序不变。
- 没做到的：真机式的 VoiceOver 右滑走查。Xcode 26.6 的模拟器没有 VoiceOver 开关，用变通办法开起来后 app 内的触摸也不被 VoiceOver 接管（§6.1）。格子和周条的自定义动作只验证到「仍挂在原来的元素上」，没有实际用转子触发过。

## 1. 分支与提交

- 分支：`task/home-a11y-identifier`，基线 `origin/main` @ `6e34a5c3`。未合入 `main`，等审。
- 提交：代码与测试 `a1b4c397`；结果文档与层级证据在随后一个提交里（即本文件所在的提交）。

## 2. 实际改动

### 2.1 改了的容器

| 位置（改后行号） | identifier | 处理 | 运行时验证 |
|---|---|---|---|
| `App/VoiceTodoApp.swift:360` `HomeRootView` 处 | `HomeRootView` | identifier 前加 `.accessibilityElement(children: .contain)` | 今日 / 展开态 / 收起态 / 输入面板 dump：容器为 `Other`，子元素各自 identifier 可查 |
| `UI/Home/HomeView.swift:969` `body` 根 | `HomeView` | 同上 | 与外层 `HomeRootView` 合并成一个容器（§4 第 3 条），`HomeView` 这个名字改后仍查不到，与基线一致 |
| `UI/Home/HomeView.swift:1087` `headerView` | `HomeHeader` | 同上 | 容器为 `Other`，含星期 / 日期、设置、两个 tab、统计入口 |
| `UI/Home/HomeView.swift:2158` `monthHomeView` | `MonthHomeView` | 加 `.contain`；identifier 改为计算属性 `monthHomeContainerAccessibilityIdentifier`（`HomeView.swift:1806`）：今日 tab 下容器只有列表或错误态一个子元素，沿用该子元素自己的 identifier；其余情况才是 `MonthHomeView` | 日历 tab 展开 / 收起：容器为 `Other`；今日 tab：列表保持 `TodoList`；今日 tab 错误态：合并后的元素保持 `HomeCalendarErrorState` |
| `UI/Home/BottomInputPanelView.swift:98` body 根 | `BottomInputPanel` | 加 `.contain` | 输入面板 dump：容器为 `Other`，内含关闭 / 停止录音 / 改用键盘 |
| `UI/Home/HomeSelectedDayListView.swift:668` `HomeCalendarErrorView` | `HomeCalendarErrorState` | 加 `.contain`；identifier 提成常量 `errorStateAccessibilityIdentifier`（`:636`）供上一条复用 | 用临时启动参数强制进入错误态后 dump：日历 tab 下是独立容器，含空状态与「重试」按钮。产品代码里没有这个入口，属非产品路径验证 |
| `UI/Home/UnscheduledDrawer.swift:138` body 根 | `UnscheduledDrawer` | 加 `.contain` | **未做运行时验证**：app 里没有任何地方实例化 `UnscheduledDrawer`（`HomeView.voiceFABOverlay` 的注释也写着它是死代码），dump 不到。只做了编译和代码推理 |

配套改动：`HomeSelectedDayListView.listAccessibilityIdentifier`（`"TodoList"`，`:56`）提成常量，供 `monthHomeView` 在今日 tab 下复用，避免两处各写一个字面量。

测试侧：

- `VoiceTodoUITests/CalendarHomeUITests.swift:65` 新增 `testHomeContainerIdentifiersDoNotOverrideChildren`。
- `VoiceTodoUITests/ScenarioTests.swift:425-429` S11：`MonthDay_` 改成 `MonthGridCell_`，并把日期格式化的 locale 固定为 `zh_Hans`（§9 第 5 条）。

### 2.2 候选里没改的，以及 dump 里看到但没改的

| 位置 | identifier | 没改的原因 |
|---|---|---|
| `UI/Home/HomeMonthHeaderView.swift:647` `WeekStripCard` | `WeekStripCard` | 加 `.contain` 后周条的 7 个日期按钮和图例文字上只剩「展开整月」，`MonthHomeView` 下发的「上一周 / 下一周」被截在无 label 的容器上，VoiceOver 聚焦不到（§6.3 有对照）。周条自己的提示和「展开整月」不受影响。按任务书 §4.2「动作丢了就不改」处理，只在代码里加了一段注释说明原因。代价：它的 identifier 仍下发到 7 个日期按钮和图例文字上（这些元素本来没有自己的 identifier，没有东西被盖掉） |
| `UI/Home/HomeSelectedDayListView.swift` `List` | `TodoList` | 列表 cell 的 identifier 本来就没被它盖（基线上 `TodoCell_0` 就能查到），任务书 §4.3 要求不加 |
| `UI/Home/BottomTabBar.swift` `VoiceFAB` 的 ZStack | `RecordFAB` | 它是 `RecordFAB` 落到按钮上的唯一途径（ZStack 本身不是元素，按钮自己没写 identifier）。加 `.contain` 会让 identifier 落到容器上，`app.buttons["RecordFAB"]` 反而查不到 |
| `UI/Home/HomeSelectedDayListView.swift` 空状态行 | `EmptyState` | 它盖掉了里层 `ProductEmptyStateView` 容器的 `ProductEmptyState`。但实测这一行和里层容器本来就合并成一个节点（单子元素容器，§4 第 3 条），加不加 `.contain` 结果一样，`app.otherElements["EmptyState"]` 和它的 `staticTexts` 都查得到。没有测试查 `ProductEmptyState`，保持现状 |
| `UI/Shared/ToastView.swift` `ToastView` body 根 | `Toast` | 裸 identifier，子元素没有自己的 identifier，没有东西被盖。实测（`xcui-after/8-toast.txt`）改后它不再被 `HomeRootView` 覆盖，但 identifier 落在 toast 内部的图标 / 文案 / 「去看看」按钮三个元素上，**`app.otherElements["Toast"]` 仍然查不到**，要按 `app.buttons["Toast"]` 或文案查。它是详情页也在用的共享组件，不在本次范围 |
| `UI/Home/HomeSelectedDayListView.swift` 加载态、`UI/Home/HomeView.swift` `RecordingIndicator` | `HomeCalendarLoadingState` / `RecordingIndicator` | 都是裸 identifier，子元素没有自己的 identifier，没有东西被盖。改后都不再被 `HomeRootView` 覆盖：`RecordingIndicator` 在输入面板 dump 里可查；加载态的转圈和文案两个元素带 `HomeCalendarLoadingState`（双 review 时用临时探针看到，dump 未入库） |

## 3. 改前 / 改后 dump 摘要

全部在 iPhone 17 Pro 模拟器上采集，中文界面，改前改后用同一套临时测试、同一份预置数据（今天 1 条、明天 1 条、后天 1 条），2026-12-10 同一天先后采完。「✗」表示按该查法查不到。

### 3.1 今日 tab（有待办）

| 查询 | 改前 | 改后 |
|---|---|---|
| `app.buttons["RecordFAB"]` | ✗（按钮的 identifier 是 `HomeRootView`） | ✓ |
| `app.buttons["TodayTabButton"]` / `["CalendarTabButton"]` | ✗ | ✓ |
| `app.buttons["HomeSettingsButton"]` | ✗ | ✓ |
| `app.buttons["HomeStatsBadge"]` | ✗ | ✓ |
| `app.buttons["TodoCell_0"]` | ✓（基线就不受影响） | ✓ |
| `app.otherElements["HomeRootView"]` | 查得到，但命中的是被覆盖了 identifier 的遮罩元素，不是容器；全树 9 个元素共用这个 identifier | ✓ 是容器本身，且全树只有 1 个元素带它 |
| `app.otherElements["HomeHeader"]` | ✗ | ✓ |
| `app.tables["TodoList"]` | ✗ | ✗——SwiftUI `List` 的元素类型是 `CollectionView`，要用 `app.collectionViews["TodoList"]`，改后 ✓ |
| `app.otherElements["MonthHomeView"]` | ✗ | 不存在（今日 tab 下与列表合并，见 §2.1） |
| `app.otherElements["HomeView"]` | ✗ | ✗（与外层合并，identifier 取 `HomeRootView`） |

### 3.2 日历 tab 展开

| 查询 | 改前 | 改后 |
|---|---|---|
| `app.buttons["MonthGridCell_2026年12月10日"]` | ✗ | ✓ |
| `MonthGridBar_2026-12-10_0` | ✓（格子的 `.ignore` 元素挡住了外层覆盖，基线就幸免） | ✓ |
| `app.otherElements["MonthHomeView"]` | ✗ | ✓，全树唯一 |
| identifier `WeekStripCard`（周条此时透明但仍 in tree） | ✗ | ✓（落在 7 个日期按钮 + 图例文字上） |

### 3.3 日历 tab 收起

| 查询 | 改前 | 改后 |
|---|---|---|
| identifier `WeekStripCard` | ✗（7 个日期按钮 + 图例文字全是 `HomeRootView`） | ✓，7 个日期按钮 + 图例文字带它 |
| `app.otherElements["MonthHomeView"]` | ✗ | ✓ |
| `app.collectionViews["TodoList"]` | ✗ | ✓ |

### 3.4 输入面板展开（录音模式）

| 查询 | 改前 | 改后 |
|---|---|---|
| `app.buttons["InputSendButton"]` / `["InputSwitchToKeyboard"]` / `["InputPanelCloseButton"]` | ✗ | ✓ |
| `app.otherElements["BottomInputPanel"]` | ✗ | ✓，全树唯一 |
| `app.otherElements["RecordingIndicator"]` | ✗ | ✓ |

### 3.5 其余状态

- **空库（今日 tab）**：`app.otherElements["EmptyState"]` ✓，其内两条文案 ✓；列表仍是 `TodoList`。
- **日历加载失败态**（临时启动参数强制进入）：今日 tab 下合并后的元素带 `HomeCalendarErrorState`，内含 `ProductEmptyState` 与 `HomeCalendarRetryButton`；日历 tab 下 `MonthHomeView` 容器里有独立的 `HomeCalendarErrorState` 容器。基线上这个状态无法在不改代码的前提下进入，没有改前 dump。
- **确认弹窗**（添加待办前）：改后弹窗内部的覆盖依旧，见 §8。
- **添加成功 toast**：`Toast` 落在内部三个元素上，见 §2.2。

### 3.6 布局

改前 / 改后同状态截图逐像素对比（`XCUIScreen` 直出，1206×2622）：今日 tab、展开态、确认弹窗三个状态的差异只在状态栏时钟的分钟数字上；收起态多出首次收起时的一次性下拉引导动画和录音按钮的呼吸光晕；输入面板多出录音时长的秒数。头部 / 网格 / 周条 / 列表 / 面板区域零像素差。app 进程内读出的每个元素 `accessibilityFrame` 也逐项相同（今日 tab 见 §6.4 的顺序说明，frame 本身不变）。

## 4. 实测到的 SwiftUI 行为（后面的判断都基于这几条）

1. **裸 identifier 挂在非元素容器上，会覆盖所有后代元素的 identifier**，连后代自己显式写的也算（直接挂在 `Button` 上的 `HomeSettingsButton`、`.contain` 容器上的 `ProductEmptyState` 都被盖）。覆盖止于两处边界：显式元素的子级（格子 `.ignore` 里的 `MonthGridBar_*` 幸免）和 UIKit 平台视图（`List` 的 cell 内容、sheet 里的滚动区）。
2. **`.contain` 之前写的 a11y 修饰符照旧下发给子元素，之后的只落在容器上。** `MonthHomeView` 的 `.accessibilityActions`（`HomeView.swift:2095`）写在 `.contain` 之前，所以「上个月 / 下个月」仍然挂在每个格子和星期标题上。代码里加了注释标明这个顺序不能动。
3. **只含一个 a11y 子元素的 `.contain` 容器会被并入该子元素，容器上的 identifier 覆盖子元素自己的。** 三个实例：`HomeRootView` 和 `HomeView` 两层容器合并成一个；今日 tab 下 `MonthHomeView` 唯一的子元素是任务列表，列表的 `TodoList` 会被换成 `MonthHomeView`；今日 tab 错误态下同理，错误视图的 `HomeCalendarErrorState` 会被换成 `MonthHomeView`。§2.1 因此把 identifier 改成了按子元素取值的条件值。
4. **内层 `.contain` 容器会截住外层下发的修饰符。** 外层挂在非元素容器上的动作 / 提示，落到遇到的第一个显式元素或容器上，不再往下走。周条不加 `.contain` 就是这条的直接后果（§6.3）。
5. `.contain` 容器是 `isAccessibilityElement = false` 的语义分组（`containerType = semanticGroup`），不改变任何子元素的 frame。VoiceOver 开启和关闭两种状态下，app 暴露的元素树逐项一致。

## 5. 测试

环境：iPhone 17 Pro 模拟器（iOS 26.5），Xcode 26.6。「legacy 场景集」指 `ScenarioTests` 加 `TEST_RUNNER_RUN_LEGACY_SCENARIOS=1` 跑全量；SE 列是 iPhone SE（第 3 代）模拟器（`iPhone SE test`）。改前改后用同一套命令，每套跑前冷重启模拟器。

| 套件 | 基线（`6e34a5c3`） | 改后 |
|---|---|---|
| 单元测试 | 537：535 通过 / 0 失败 / 2 跳过 | 537：535 通过 / 0 失败 / 2 跳过，逐用例一致 |
| UI 默认套件（17 Pro） | 53：22 通过 / 6 失败 / 25 跳过 | 54：24 通过 / 5 失败 / 25 跳过 |
| legacy 场景集（17 Pro） | 24：5 通过 / 19 失败 / 0 跳过 | 24：6 通过 / 18 失败 / 0 跳过 |
| legacy 场景集（SE） | 24：8 通过 / 16 失败 / 0 跳过 | 24：10 通过 / 14 失败 / 0 跳过 |

逐用例对比，四套都**没有新增失败**。变化只有这些：

- **S11**：三套里都由失败变通过。基线在 `ScenarioTests.swift` 的「应该显示底部录音入口」处失败（`RecordFAB` 查不到）。
- **S16**（legacy SE）：由失败变通过。它用 `tapRecordFABWithFallback()`，改后第一级 identifier 就命中，不再落到按 SE 校准的坐标。
- **S01**（两套 legacy）：仍然失败，但失败点后移了——基线卡在「录音指示器」`RecordingIndicator` 查不到（`:85`），改后这一步通过，卡在确认弹窗里的「应该显示 3 条 TODO」（`:98`）。后者是弹窗内部的覆盖（§8），不在本次范围。
- UI 默认套件多出的 1 条是新回归测试，通过。

改后仍然失败、与基线逐条相同的：

- UI 默认套件 5 条：S17（同意卡 walker）、S18 / S18a / S18b / S19。S18 系不是走兜底，而是直接调用按 SE 校准的 `tapRecordFABByCoordinate()`，在 17 Pro 上点不中录音按钮；在 SE 上它们是通过的。
- legacy 17 Pro 18 条、SE 14 条：绝大多数卡在确认弹窗内部（`DeleteTodo_*` 计数为 0、按 `TodoTitleText_` 查不到标题）或 `app.tables["TodoList"]` 查不到，都是 §7、§8 列的既有问题。S20 是 CLI 注入不了 StoreKit 配置，S17 见上。

跳过的 25 条 UI 默认用例是环境变量门禁的截图套件（`HomeHeaderCompactShotsTests` 7 条、`ScreenshotUITests` 3 条、`ReviewFlowV6ScreenshotUITests` 1 条）和默认不启用的 14 条 legacy 场景。两条跳过的单测是既有的 `VoiceInputTests` 权限方法测试。

**回归测试** `testHomeContainerIdentifiersDoNotOverrideChildren`：把新测试放进基线构建里跑，21 条断言失败（第 1 步 10 条：子元素 identifier 查不到、`HomeRootView` 被 9 个元素共用、`HomeHeader` / `TodoList` 查不到；第 2 步 3 条；第 3 步 4 条；第 4 步 4 条）；改后通过。双 review 期间在 17 Pro 连跑 4 次 4/4，SE 上也通过。

## 6. VoiceOver 走查

### 6.1 做到了什么、没做到什么

模拟器的限制：Xcode 26.6 的 Simulator 菜单里没有 VoiceOver 开关，「设置 → 辅助功能」里也没有「旁白」一行。变通办法是写 `com.apple.Accessibility` 偏好、拉起 `VoiceOverTouch` 守护进程、重启 `backboardd`。这样 app 内 `UIAccessibility.isVoiceOverRunning` 为真，VoiceOver 的焦点光标会出现，焦点落在首屏第一个元素上；但第三方 app 进程内的触摸没有被 VoiceOver 接管：真实滑动（XCUITest 合成的和往 Simulator 窗口里发的鼠标拖动都试了）会直接变成 app 的翻月手势，而不是移动 VoiceOver 焦点。

所以任务书 §4 第 1、2 条里的「开 VoiceOver 从头部滑到录音按钮」没有做成。做到了的替代验证：

- 在 VoiceOver 运行的状态下，从 app 进程内导出 a11y 元素（VoiceOver 读的 label、提示、traits、自定义动作），改前改后对比。
- 截屏确认两种版本下 VoiceOver 的初始光标都落在月视图标题上。
- 对比 VoiceOver 开 / 关两种状态下的元素树，确认 VoiceOver 运行本身不改变树。

没验证、留给真机的：真实右滑的朗读顺序；转子「容器」列表里是否多出未命名项；格子的「打开 ××」、周条的「展开整月」用转子实际触发。

### 6.2 展开态（任务书 §4 第 1 条）

改前 / 改后逐项相同（`inapp-before/2-*` 与 `inapp-after/2-*`）：

| 元素 | 改前 = 改后 |
|---|---|
| 星期标题（一 ~ 日） | `actions = [下个月, 上个月]` |
| 无待办的格子 | `hint = 点击选择此日`，`actions = [下个月, 上个月]` |
| 有待办的格子 | 同上，外加 `[打开 ××]`（每条可见事件一个） |
| 元素顺序、frame | 相同（48 个可聚焦元素） |

### 6.3 收起态与周条（任务书 §4 第 2 条）

改前 = 改后（周条没改，`inapp-before/3-*` 与 `inapp-after/3-*`）：

- 7 个日期按钮和图例文字：`hint = 在此区域下滑可展开整月。`，`actions = [下一周, 上一周, 展开整月]`。
- 任务列表容器对象上带 `[下一周, 上一周]`（和基线一样）。

对照：如果给 `WeekStripCard` 加 `.contain`（远端 WIP 提交的写法，2026-12-09 实测），日期按钮上只剩 `[展开整月]`，「上一周 / 下一周」落到了无 label、无法聚焦的 `WeekStripCard` 容器上。这就是 §2.2 不改它的原因。

### 6.4 一处顺序变化（需要拍板）

只发生在**今日 tab**。基线下首页所有元素平铺在宿主视图下，任务列表（UIKit 视图）排在录音按钮之后；改后列表被归进容器，排在录音按钮之前：

| | 元素序列 |
|---|---|
| 今日 tab，改前 | 头部 → 录音按钮 → 任务列表 |
| 今日 tab，改后 | 头部 → 任务列表 → 录音按钮 |

按 a11y 元素顺序推断，VoiceOver 在今日 tab 下会把录音按钮排到任务列表之后，而不是像以前那样排在列表之前。这和任务书目标 3「顺序不变」不符。新顺序和视觉上的从上到下一致，倾向于认为是改善；但这是推断，没有真实右滑佐证，请真机确认后决定接受还是另想办法。

其余状态顺序不变：展开态没有列表；收起态基线本身就是「头部 → 周条 → 任务列表 → 录音按钮」，改后相同；输入面板与确认弹窗的元素序列逐项相同。

### 6.5 容器本身

改后多出 `HomeRootView`、`HomeHeader`、`MonthHomeView`、`BottomInputPanel`、`HomeCalendarErrorState` 五个无 label 的语义分组容器。它们不是可聚焦元素，不应成为朗读的停留点；是否出现在转子「容器」里未实测。

## 7. 现有测试里可以简化的绕路写法（本次都没动）

修好后下面这些按 identifier 的路径已经可用，可以择机清理：

| 位置 | 现在的写法 | 说明 |
|---|---|---|
| `VoiceTodoUITests/AppLaunchHelper.swift:267` `tapRecordFABByCoordinate()` | 按窗口坐标点录音按钮 | `ScenarioTests` 里 6 处调用（`:593` `:746` `:788` `:864` `:913` `:1103`）。`app.buttons["RecordFAB"]` 现在能查到，帧是含光晕的 104×104，中心即按钮中心 |
| `VoiceTodoUITests/ScenarioTests.swift:1092` `tapRecordFABWithFallback()` | identifier → label → 坐标三级兜底 | 改后第一级就命中，后两级成为死代码 |
| `VoiceTodoUITests/AppLaunchHelper.swift:141-164` `recordButton` / `homeHeader` / `switchToKeyboardButton` / `inputSendButton` | identifier 查不到就用 label | label 分支不再走到 |
| `VoiceTodoUITests/ScreenshotUITests.swift:146` `buttonByLabel()`、`:153` `statsBadgeButton()`、`:163` `tapRecordFAB()` | tab、统计入口、录音按钮按 label / 正则 / 坐标 | 可换成 `CalendarTabButton`、`HomeStatsBadge`、`RecordFAB` |
| `VoiceTodoUITests/ScreenshotUITests.swift:295` | 用月份大标题当月视图就绪信号 | 可以直接等 `MonthHomeView` 容器 |
| `VoiceTodoUITests/ScenarioTests.swift:606-620` 等 S18 系的庆祝 toast、「去看看」 | 按文案匹配 | 仍需按文案或 `app.buttons["Toast"]`：`ToastView` 没有容器元素，`app.otherElements["Toast"]` 查不到（§2.2） |
| `VoiceTodoUITests/HomeHeaderCompactShotsTests.swift` 文件头注释与各锚点 | 全部按 label | 注释里「identifier 全被覆盖」的前提已不成立，锚点可以不改，注释该更新 |
| `VoiceTodoUITests/AppLaunchHelper.swift:178` `todoList`，以及 `:115`、`ScreenshotUITests.swift:117`、`ReviewFlowV6ScreenshotUITests.swift:355` 三处就绪探测 | `app.tables["TodoList"]` | 与本次无关的既有问题：SwiftUI `List` 是 `CollectionView`，`tables` 查不到，应改 `collectionViews`。S11 第 2 步的 `cells.count == 0` 因此是个空断言 |

另有一条与本次无关的观察：S02 断言的「未识别到待办事项」toast 在当前产品流程里已经不出现（纯感受输入现在落成「没能识别」卡片），属 legacy 测试债。

## 8. 首页以外仍有同类问题的容器

运行时确认的两处：

- **确认弹窗**（`xcui-before/5-*`，与本次改动无关）：`ConfirmSheet` 的三个头部按钮（取消 / 提醒 / 添加）identifier 全是 `ConfirmSheet`；列表区里「待安排」标题、每行的标题 / 时间 / 删除按钮 identifier 全是 `ExtractedTodoList`。同在弹窗里的 `TranscriptArea`、`TranscriptExpandToggle` 没被盖——它们在滚动视图里，被 UIKit 平台视图边界挡住了。这是 legacy 场景集里 `DeleteTodo_*` 计数为 0 等失败的一个原因。
- **「没能识别」卡片**：`UnparsedCard_<id>` 盖住卡内的原文片段、「重新解析」「编辑」「删除」按钮（任务书 §3 明确本次不动）。

其余为静态走查（读代码，未逐个运行时验证）：

| 位置 | identifier | 盖住的子元素 |
|---|---|---|
| `App/OnboardingView.swift` 引导根视图 | `OnboardingView` | `NextButton`、`BackButton`、`SkipVoicePermissionsButton`、`OpenSettingsButton`、`AuthorizeMicButton` 等，以及 `OnboardingDemoStep` / `OnboardingSpeechLanguageStep` 两个容器 |
| `UI/ConfirmSheet/ConfirmSheetView.swift` | `ConfirmSheet`、`ConfirmSheetHeader`、`ConfirmEmptyState` | 见上；`ConfirmEmptyState` 盖 `ConfirmEmptyRetryButton` |
| `UI/ConfirmSheet/ConfirmGroupedList.swift` | `ExtractedTodoList` | `ConfirmGroupHeader_*`、`ConfirmStreamingFooter`、`TodoRow_*` |
| `UI/ConfirmSheet/TodoItemRow.swift` | `TodoRow_<n>` | `TodoTitleText_`、`TodoDateText_` / `TodoTimeText_`、`PriorityLabel`、`DeleteTodo_` |
| `UI/Home/WarmTodoCard.swift` 卡片根 | `TodoCell_<n>` | 卡片内的 `TodoCheckbox_<n>`、`TodoDueStatus_<n>`、`PriorityLabel`——任务书留的开放问题，答案是「会盖」：基线和改后，勾选框的 identifier 都是 `TodoCell_0` 而不是 `TodoCheckbox_0` |
| `UI/Detail/TodoDetailView.swift` | `DetailStartDatePicker` | `DetailDatePopoverTrigger` |
| `UI/Review/Flow/ReviewStepInsights.swift`、`InsightCardView.swift` | `ReviewFlowYourListCard`、`ReviewFlowBacklogAgeFloor`、`ReviewFlowInsightCard_<id>` | 其内的下拉 / 菜单 / 拖放目标 |
| `UI/Review/Flow/ReviewStepTriage.swift` | `ReviewFlowSplitSheet` | `ReviewMicRowStart`、`ReviewSplitCandidateField` |

## 9. 与任务书不一致的地方、自己做的判断

1. **`WeekStripCard` 没加 `.contain`。** 任务书 §4.2 允许，但触发条件和任务书设想的不同：任务书担心的是周条自己的「展开整月」动作会丢，实测它没丢（修饰符写在 `.contain` 之前），丢的是 `MonthHomeView` 下发的「上一周 / 下一周」。另外在代码里加了一段注释，防止以后有人顺手补上。
2. **`MonthHomeView` 的 identifier 改成了条件值**，并把 `TodoList`、`HomeCalendarErrorState` 提成常量。任务书只要求加 `.contain`；实测直接加会把今日 tab 的 `TodoList` 盖掉（§4 第 3 条），今日 tab 错误态还会盖掉 `HomeCalendarErrorState`（双 review 发现）。副作用：今日 tab 下 `app.otherElements["MonthHomeView"]` 不存在，现有测试对它的三处用法都是「任一出现即就绪」的探测，另有备选信号，不受影响。
3. **`HomeView` 的 identifier 改后仍查不到。** 任务书要求两层都加、一个都不删，照做了；实测两层 `.contain` 被合并，identifier 取外层的 `HomeRootView`。`HomeView` 在引导完成后的首页上基线也查不到，没有测试依赖它。
4. **回归测试按 `app.collectionViews["TodoList"]` 查列表**，而不是任务书和现有测试里的 `app.tables["TodoList"]`（后者在 iOS 26 SDK 下查不到 SwiftUI `List`，见 §7 末行）。
5. **S11 除改名外，把日期格式化的 locale 固定为 `zh_Hans`。** 任务书只说把旧名改成新名。`AppLaunchHelper` 把 app 语言固定为 zh-Hans，格子 identifier 里的日期是 app 按 zh-Hans 格式化的；测试进程默认用自己的系统 locale。本机模拟器恰好是 zh_CN 所以不改也能过，换成 en_US 的机器就会对不上。
6. **回归测试比任务书多断言了「容器 identifier 全树唯一」。** 任务书只要求断言 `HomeRootView` 容器还在；多加的这一条能同时抓住「容器还在但子元素又被盖回去」的情况。
7. **收起态的就绪信号用的是「下方任务列表挂载」**，不是任务书 §1 列的 `WeekStripCard`：周条的 7 个日期按钮在展开态（透明）也留在 a11y 树里，拿它当信号分不出收没收起（双 review 发现）。这是测试里唯一按 identifier 的就绪信号，在基线上这一步会失败，不影响「基线失败、改后通过」。
8. **收起态对 `WeekStripCard` 的断言是「7 个日期按钮带这个 identifier」**，而不是「存在一个容器」。原因见第 1 条。
9. **分支名用了 `task/home-a11y-identifier`。** 任务书的修订版写的是由起草会话在自己的分支上做；这次改由另一个会话执行，按原始规则从基线拉分支。远端 `claude/vibrant-bohr-se1osk` 上那个自标「未验证」的 WIP 提交（8 个容器全部加 `.contain`）没有直接采用：实测它会让今日 tab 的 `TodoList` 被盖掉、周条丢掉切周动作（§4 第 2、3、4 条），`HomeView` 两层合并这个副作用它也没有发现。
10. **没有验证的**：`UnscheduledDrawer`（死代码）；`HomeCalendarErrorState` 只在临时强制进入的错误态里看过；真实 VoiceOver 右滑、转子动作触发、转子「容器」列表。
11. **顺手看到、没有处理的既有现象**：① 格子内「日期数字」按钮和事件条共用 `MonthGridBar_*` 这个 identifier；② 任务卡片节点的提示是「点击查看详情、点击查看详情」（重复拼接）；③ 日历 tab 加载失败态下，错误视图被月网格整个挤到屏幕外（「重试」按钮顶边 y≈943，屏幕高 874），在临时强制进入的错误态里观察到，建议单独确认。

## 10. 双 review 记录

按 `/dual-review-loop`（Three Check 与 code-review-expert 交替，每次修复后重跑单测与两条 UI 测试），**3 轮收敛**：第 3 轮两边都是 0 问题。全程只改工作树，未 commit。

**Three Check：发现 6 条 / 修复 6 条**，都是低严重度：

| 轮次 | 位置 | 问题 | 处置 |
|---|---|---|---|
| 1 | `HomeView.swift` `monthHomeContainerAccessibilityIdentifier` | 今日 tab 错误态下容器同样会并入错误态视图，返回的 `MonthHomeView` 盖掉 `HomeCalendarErrorState` | 改为按 tab + 加载状态取值；新增 `HomeCalendarErrorView.errorStateAccessibilityIdentifier` |
| 1 | `HomeSelectedDayListView.swift` `listAccessibilityIdentifier` 注释 | 写成「按 `app.tables` 查」，实际查不到，且与同一 diff 里测试注释的结论相反 | 改为 `app.collectionViews` |
| 1 | `CalendarHomeUITests.swift` 第 4 步 | 切换按钮断言漏了自动回落到键盘态才有的 `InputRetryVoice`，该模式下必误报 | 改为三种模式的按钮任一存在 |
| 1 | `CalendarHomeUITests.swift` 第 3 步 | 拿「7 个日期按钮出现」当收起信号，展开态（它们透明但仍在树里）也恒真 | 改用「下方任务列表挂载」 |
| 2 | `HomeMonthHeaderView.swift` `WeekStripCard` 注释 | 归因写反了（写成周条自己的动作和提示会丢） | 按对照实验更正；不加 `.contain` 的决定不变 |
| 2 | `CalendarHomeUITests.swift` 测试注释 | 「导航与就绪信号一律按 label」在第 1 轮修复后不再成立 | 注明第 3 步是唯一例外 |
| 3 | — | 0 条 | — |

**code-review-expert：P0–P2 共 0 条。** 去重后 6 条 P3 非阻塞建议，都没有采纳：

1. `MonthGridCell_<日期>` 的格式化在 S11 和新测试里各写一遍，可以提成辅助方法——两处都带说明，提出来要多动一个文件。
2. S11 仍对 identifier 用 `waitForExistence`——既有写法，任务书 §3 不让改现有测试写法；树不再被污染后，失败取证的 dump 小得多。
3. `UnscheduledDrawer` 是死代码——任务书要求 8 个容器全加。
4. 新测试的 `count == 7` 把「周条保留裸 identifier」固化成了预期——有意的现状守卫，注释已说明。
5. 错误态 identifier 映射没有自动化回归覆盖——产品代码没有强制错误态的入口，已手动验证。
6. 新测试声明了 `throws` 但没有 throwing 语句——与同文件既有写法一致。

review 另外独立做过的验证：回归测试在基线 app 代码上 21 条断言失败（第 1 步 10 条、第 2 步 3 条、第 3 步 4 条、第 4 步 4 条），改后通过；17 Pro 连跑 4 次 4/4，SE 模拟器 1 次通过；完整默认 UI 套件相对基线无新增失败（数字见 §5）。
