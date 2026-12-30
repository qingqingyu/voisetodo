# 任务书：首页子元素的测试标识被容器覆盖（a11y identifier 污染）

> 2026-12-09 起草。本文档是**交给执行者的任务书**，不是结果。来源：头部压缩改造的 review，用户 2026-12-09 决定另开小任务修。
> 代码基线：分支 `claude/vibrant-bohr-se1osk` 最新提交（= `main` @ `644c263` + 两个注释/文档小提交 + 本任务书）。下文行号均按这个基线。
> 从基线拉分支 `task/home-a11y-identifier`，**只推这个分支，不要合进 `main`**，把分支名交回，审过再合。
> 需要 Xcode + 模拟器：要跑 UI 测试、看 a11y 层级、开 VoiceOver 走查。
> 完成后写 `docs/home-a11y-identifier-results.md`（格式见 §6）。
> 2026-12-09 修订（执行前）：用户决定由写这份任务书的会话自己执行，不交给另一个 AI。按会话的分支规则，改动提交在 `claude/vibrant-bohr-se1osk`，不另拉 `task/home-a11y-identifier`；"验证前不合进 `main`"不变。
> 同日查代码后修正了四处，正文已就地改好：§2 第 3 步的判断方法、S11 另有一个过期 identifier（§2 第 6 步）、待办卡片 `TodoCell_` 不加 `.contain`（§2 第 2 步）、回归测试放进 `CalendarHomeUITests.swift`（§2 第 4 步）。

---

## 0. 背景

### 0.1 现象

首页 a11y 树里，几乎所有子元素的 identifier 都变成了 `HomeRootView`。
2026-12-02 头部压缩改造时实测过层级 dump：头部、格子、录音按钮、周条全是（`VoiceTodoUITests/HomeHeaderCompactShotsTests.swift:20-23`）。
按 identifier 查元素会静默落空，所以 UI 测试里到处是绕路写法：

- 录音按钮按屏幕坐标点：`AppLaunchHelper.swift:267` 的 `tapRecordFABByCoordinate`，`ScenarioTests.swift` 里调用了 6 次。
- tab、统计条、toast、设置齿轮按 label 文案查，例如 `ScreenshotUITests.swift:141-152`、`ScenarioTests.swift:600-611`、`:1006`。
- S11 一直失败：`ScenarioTests.swift:417` 的 `app.buttons["RecordFAB"].exists` 查不到。

`ScreenshotUITests.swift:141-143` 还记录过更糟的情况：对查不到的 identifier 调 `waitForExistence`，
失败时 XCTest 会把整棵 a11y 树 dump 出来取证，runner 因此两次被系统杀掉（2026-09-27）。

### 0.2 根因

SwiftUI 里，`.accessibilityIdentifier` 挂在**本身不是 a11y 元素的容器**上时，会下发给容器里的每个子元素，
覆盖子元素自己的 identifier。首页这条链上有好几层这样的容器，最外层的 `HomeRootView` 生效，所以现在全是它。

**只改最外层不够**：去掉 `HomeRootView` 的覆盖后，下一层 `HomeView` 会接着覆盖，再往里还有 `HomeHeader`、`MonthHomeView` 等。
候选容器（内层几个要用改前 dump 确认它们确实在覆盖子元素）：

| 位置 | identifier | 里面套着 |
|---|---|---|
| `App/VoiceTodoApp.swift:356` | `HomeRootView` | 整个 `HomeView` |
| `UI/Home/HomeView.swift:968` | `HomeView` | `HomeView` 的 body 根 |
| `UI/Home/HomeView.swift:1084` | `HomeHeader` | tab、统计条、设置齿轮、额度胶囊 |
| `UI/Home/HomeView.swift:2134` | `MonthHomeView` | 日历 tab 的月网格、周条、选中日列表 |
| `UI/Home/HomeMonthHeaderView.swift:641` | `WeekStripCard` | 周条的 7 个日期按钮 |
| `UI/Home/UnscheduledDrawer.swift:137` | `UnscheduledDrawer` | 未排期抽屉里的内容 |
| `UI/Home/BottomInputPanelView.swift:97` | `BottomInputPanel` | 发送、切换键盘/语音、关闭等按钮 |
| `UI/Home/HomeSelectedDayListView.swift:658` | `HomeCalendarErrorState` | 重试按钮 `HomeCalendarRetryButton` |

项目里已经有正确写法：在 identifier 前加 `.accessibilityElement(children: .contain)`。
这样容器自己成为带 identifier 的 a11y 容器，子元素保留各自的 identifier。
参考 `UI/Home/FirstVoiceTrialHintView.swift:98-100`，另外 `App/OnboardingView.swift:652`、`:802`、`UI/Shared/EmptyStateView.swift:36` 也是这么写的。

---

## 1. 目标

1. 首页各状态下，子元素都能按自己的 identifier 查到。至少检查：
   - 今日 tab（有待办）：`RecordFAB`、`TodayTabButton`、`CalendarTabButton`、`HomeSettingsButton`、`HomeStatsBadge`、`TodoCell_0`。
   - 日历 tab 展开：今天的 `MonthGridCell_<日期>`。
   - 日历 tab 收起：`WeekStripCard`。
   - 输入面板展开：`InputSendButton`。
2. 容器自己的 identifier 照样能查到。现有测试在用 `HomeRootView`、`HomeHeader`、`MonthHomeView`、`BottomInputPanel`、`TodoList`：
   `AppLaunchHelper.swift:112-115`、`ScreenshotUITests.swift:115-119`、`:180`、`ReviewFlowV6ScreenshotUITests.swift:353-357`。
3. VoiceOver 读到的内容、顺序、自定义动作都不变。
4. S11 由失败变为通过。

---

## 2. 做法

一个提交即可。如果 §2 第 3 步发现还要改卡片、列表这类内层组件，单独放第二个提交。

1. **改之前先 dump。** 在模拟器上进首页，按 §1 第 1 条的四个状态各打印一次 `app.debugDescription`（或用 Accessibility Inspector 看层级），
   摘要写进结果文档。**不要用 `waitForExistence` 去试查不到的 identifier**（§0.1 的 runner 被杀问题），用 `.exists` 或直接 dump。
2. **从外到内加 `.contain`。** 按 §0.2 的表，在每个纯容器的 `.accessibilityIdentifier(...)` 前加
   `.accessibilityElement(children: .contain)`，写法照 `FirstVoiceTrialHintView.swift:98-100`。
   - 只改现在**不是** a11y 元素的容器。已经是 `.combine` / `.ignore`、或者本身就是元素（Button、加了 label 的视图）的不要动，否则 VoiceOver 的读法会变。
   - `HomeRootView` 和 `HomeView` 套的是同一棵树。两个都加 `.contain`，一个都不要删：`HomeRootView` 测试在用，删 `HomeView` 不在本次范围。
   - **待办卡片的 `TodoCell_<n>`（`WarmTodoCard.swift:464`）不加。** 它在 List 行里，没被 `HomeRootView` 覆盖（`ScreenshotUITests.swift:306` 记录"实测存活"）。
     现有测试按按钮和 cell 两种类型查它（`ScreenshotUITests.swift:310` 的 `app.buttons["TodoCell_0"]`、`AppLaunchHelper.swift:381` 的 `todoList.cells[...]`），加 `.contain` 会改变它的元素类型。
     它是否盖掉了卡片里的 `TodoCheckbox_<n>`，在改后 dump 里看，结果写进结果文档，本次不处理。
3. **改完再 dump 一次**，逐条核对 §1 第 1、2 条。
   - 表里 8 个容器**全部加**。改前 dump 判断不了内层容器会不会覆盖：最外层的 `HomeRootView` 把所有子元素都盖成了自己，内层的覆盖被它挡住了，看不出来。
     去掉外层覆盖后，内层带裸 identifier 的容器一定会接着覆盖它的子元素，所以 8 个都要加，再用改后 dump 确认所有子元素都露出来了。
   - 某个容器加了以后 VoiceOver 行为变了（§4 第 1、2 条），就单独撤掉那一个，在结果文档里写明。
   - dump 里如果还发现别的首页容器在覆盖子元素，按同样规则处理，逐个写进结果文档。
4. **加一个 UI 回归测试**，放进现有的 `CalendarHomeUITests.swift`（不新建文件，免得改 `project.pbxproj`）。在 §1 第 1 条的各状态下，逐个断言子元素 identifier `.exists`，
   并断言 `HomeRootView` 容器还在。目的是以后有人再往容器上挂裸 identifier 时能马上发现。
   先等现有的首页就绪信号，再用 `.exists` 断言，不要对可能不存在的 identifier 用 `waitForExistence`。
5. **跑全部单元测试和 UI 测试**，和基线对比。
6. **修 S11 的过期 identifier。** `ScenarioTests.swift:425` 查的是 `MonthDay_<日期>`，但 app 里已经没有这个 identifier 了，格子现在叫 `MonthGridCell_<日期>`（`HomeMonthGridButton.swift:93`）。
   只修覆盖问题，S11 还会在第 426 行失败。把旧名改成新名。这是过期的名字，不算 §3 说的绕路写法。

---

## 3. 不要做

- **不要改写现有测试里的绕路写法**（坐标点击、label 查询）。修好后它们照样能跑，`ScenarioTests.swift:1084` 的三级兜底会自动先走 identifier。
  哪些可以简化，列进结果文档，之后另开任务清理。
- **不要动首页以外的同类问题**：`OnboardingView`（`App/OnboardingView.swift:248`）、未解析卡片的 `UnparsedCard_`（`UnparsedEditUITests.swift:12-14`）。
  用户这次只定了首页；在结果文档里列出来即可。
- 不要改任何可见的 UI、文案、布局。
- 不要改 `accessibilityLabel` / `accessibilityHint` / `accessibilityAction`。

---

## 4. 已知风险（实测后在结果文档里写明）

1. **VoiceOver 分组可能变化。** `.contain` 会让 VoiceOver 把容器当成一组，转子里可能多出"容器"导航项。
   开 VoiceOver，从头部一路滑到录音按钮，日历 tab 展开、收起各走一遍，对比改前改后的朗读顺序。
   格子的自定义动作（`HomeMonthGridButton.swift` 的 `accessibilityActions`）要还在。
2. **周条最容易出问题。** `WeekStripCard` 的「展开月视图」动作和提示（`HomeMonthHeaderView.swift:637-640`）也挂在这个容器上。
   加 `.contain` 后，要确认 VoiceOver 里这个动作还能触发。如果动作丢了，周条这一处就不改，在结果文档里写明。
3. **容器在 a11y 树里的类型可能变。** 加 `.contain` 后容器应该还是 `otherElements`，但要实测 §1 第 2 条列的查询都还能命中。
   `TodoList` 是 `List`，现有测试按 `app.tables["TodoList"]` 查。除非 dump 证明它在覆盖 cell 的 identifier，否则不要给它加 `.contain`。
4. **原先走兜底的测试会改走 identifier**，可能暴露新问题，比如一个 identifier 同时命中两个元素。逐个看，不要为了变绿去改断言。

---

## 5. 验收

- 单元测试全过（本任务不应影响单测）。
- UI 测试：S11 由失败变通过（需要 §2 第 6 步一起改）；其余用例相对基线不新增失败。基线上已知失败的还有 S17，原因是同意卡 walker（`docs/home-header-compact-results.md:92`），与本任务无关。
- 改前 / 改后 dump 对比：§1 第 1 条的 identifier 改后都能查到，第 2 条的容器 identifier 都还在。
- VoiceOver 走查：§4 第 1、2 条，朗读顺序和自定义动作不变。
- 新加的回归测试在基线代码上失败、改后通过：先在基线上跑一次，证明它真能抓住问题。

---

## 6. 结果文档格式（`docs/home-a11y-identifier-results.md`）

1. 分支名、提交 hash。
2. 实际改了哪些容器（文件:行）；哪些候选没改，为什么。
3. 改前 / 改后 dump 摘要：每个状态列出关键 identifier 查到还是查不到。
4. 单元测试、UI 测试的执行 / 失败 / 跳过数，和基线对比。
5. VoiceOver 走查结果。
6. 现有测试里可以简化的绕路写法清单（文件:行）。
7. 首页以外仍有同类问题的容器清单。
8. 和任务书不一致的地方、自己做的判断，逐条写明。
