# 任务书:首页头部压缩 + 月历网格铺高(释放中间空间)

> 2026-12-01 起草。本文档是**交给执行者的任务书**,不是结果。
> 代码基线:`main` @ `097e0d5`。本任务书提交在分支 `claude/vibrant-bohr-se1osk`(在 `097e0d5` 之上只多这一份文档)。
> 从基线拉分支 `task/home-header-compact` 开发,**只推这个分支,不要合进 `main`**,把分支名交回,审过再合。
> 分三个提交(§2.1 / §2.2 / §2.3 各一个),方便分别审查和回滚。
> 完成后写 `docs/home-header-compact-results.md`(格式见 §7)。
> 下文行号均按 `097e0d5`。
> 2026-12-02 更新:§0.3 各项已由用户逐项拍板;其中「日历收成周条后的高度保持现状」写进了 §2.2 第 3 步(原 §4 第 1 条风险)。

---

## 0. 背景

### 0.1 用户反馈

月历页中间的有效内容太少:顶部三行(月份标题、进度条、今日/日历切换)加上底部录音按钮区,把月历网格挤得很矮。
用户做过一个 HTML 对比原型(「Voice To-Do 布局空间优化对比原型」),认可「压缩头部 + 日历页按钮收小」的方向。
原型里另有几项改动不适合搬进 App,见 §3。

### 0.2 现状实测(440×956pt 机型)

用 `screenshots/zh/03-month.png` 对照代码核过,数值吻合:

| 区域 | 高度 | 来源 |
|---|---|---|
| 状态栏 | 62pt | 系统 |
| 头部 | 166pt | `HomeView.headerView`:上 padding 16 + 标题行 44 + 间距 12 + 进度条行 32 + 间距 12 + 切换行 38 + 下 padding 12 |
| 月历网格 | 560pt | `HomeLayoutMetrics.calendarExpandedHeight` = (可用高度 − 104) × 0.95 |
| 网格下方比例留白 | 30pt | `gridMonthFullHeightRatio = 0.95` |
| 录音按钮区 | 104pt | `listBottomInset` = `WarmSize.fab`(72)+ 16 × 2 |
| Home 指示条 | 34pt | 系统 |

网格只占屏幕 59%。头部里进度条那一行只有一根 3pt 细条和「X / Y」,却占了 32 + 12 = 44pt。

还有一个现有问题:进度条行在 `statsHidden`(选中日没有任务等)时整行隐藏,头部变矮 44pt,
月历网格的可用高度随之变化,整个网格重排一次。在日历页点一个没有任务的日子就会触发。

### 0.3 本次决定(用户 2026-12-02 逐项拍板,执行时不要改)

1. 头部三行改两行,总高 100pt(顶部、两行之间、底部留白都是 8pt);进度并到「今日/日历」那一行的最右边。
2. 月历网格向下铺到录音按钮上方 8pt,去掉 5% 比例留白;网格**不滚动**,仍然铺满一屏。
3. 日历 tab 的录音按钮从 72pt 缩到 56pt;今日 tab 保持 72pt。
4. 日历收成周条后的高度保持现状:不随这次月历变高而变高,见 §2.2 第 3 步。
5. 事件条保持两行;颜色不改(进度条和 tab 下划线保持墨色,已完成保持浅灰加删除线)。

### 0.4 预期数值(理论值,实测允许 ±3pt)

| 机型(竖屏) | 头部 | 月历网格(改前 → 改后) |
|---|---|---|
| iPhone SE 第 3 代(375×667) | 166 → 100 | 358 → 451(+26%) |
| iPhone 17 Pro(402×874) | 166 → 100 | 483 → 582(+21%) |
| iPhone 17 Pro Max(440×956) | 166 → 100 | 561 → 664(+18%) |

改后网格高度 = `monthHomeView` 里 GeometryReader 的高度 − 88 − 8(日历 tab)。

---

## 1. 目标行为

1. 头部第 1 行不变:左边标题(日历 tab 的月份 / 今日 tab 的星期+日期 / 回到今天按钮),右边额度胶囊 + 齿轮。
   这一行的高度由齿轮的 44pt 命中区决定,不要压缩。
2. 头部第 2 行:左边「今日」「日历」两个 tab(样式不变),右边进度(3pt 细条,固定宽 48pt,后面跟「X / Y」)。
   点进度仍然打开复盘。
3. 默认字号下头部高 100pt,两个 tab 一样;进度显示或隐藏时头部高度**不变**,只淡入淡出。
4. 大字号(Dynamic Type)下头部可以变高,但文字**不能被裁切**。
5. 日历 tab 展开态:月历网格底边到录音按钮顶边留 8pt;按钮直径 56pt。
6. 切 tab 时按钮在 72pt 和 56pt 之间带动画过渡;两种尺寸下按钮底边位置一致。
7. 今日 tab 的列表、按钮、首次语音试用提示,位置和现在一样。
8. 日历收成周条后,周条和下方列表的位置在所有 iPhone 机型上都和现在一样。

---

## 2. 做法

### 2.1 提交一:头部两行化(`UI/Home/HomeView.swift`)

1. `headerView`(第 990 行起):
   - 删掉标题行和切换行之间的独立进度行(第 1048–1054 行的注释和 `if !statsHidden { progressBarRow(...) }`)。
   - 进度移进切换行:`viewSwitcher`(第 1081 行)的内容改成
     `[今日][日历] Spacer() [if !statsHidden { progressBarRow(...).transition(.opacity) }]`。
     `statsHidden` 和 `dayStats` 的算法不变;需要的话把 `viewSwitcher` 改成函数,把这两个值作为参数传进去。
   - 保留 `.animation(motionAnim(.easeOut(duration: 0.3)), value: statsHidden)`。
   - 间距:VStack 的 `spacing` 从 `WarmSpacing.sm`(12)改成 `WarmSpacing.xs`(8);
     `.padding(.top, WarmSpacing.md)`(第 1068 行)改成 `.xs`;`.padding(.bottom, WarmSpacing.sm)` 改成 `.xs`。
     合计 8 + 44 + 8 + 32 + 8 = 100pt。
   - 切换行的 `.frame(height: HomeLayoutMetrics.viewSwitcherRowHeight, alignment: .top).clipped()`(第 1057–1058 行)
     改成 `.frame(minHeight: HomeLayoutMetrics.viewSwitcherRowHeight)`,去掉 `.clipped()`。
     原因:`WarmFont` 用 `relativeTo:` 跟随动态字号,固定高度加裁切会在大字号下切掉 tab 文字,违反「文本截断零容忍」。
   - 水平 padding、背景、阴影、入场动画(`headerOffset` / `headerOpacity`)、`accessibilityIdentifier("HomeHeader")` 都不动。
2. `HomeLayoutMetrics.viewSwitcherRowHeight`(`UI/Home/HomeMonthHeaderView.swift` 第 196 行):38 → 32。
   32 等于进度按钮的 `minHeight`,保证进度隐藏时这一行高度不变。
3. `progressBarRow`(第 1600 行):
   - 细条从「占满整行」改成固定宽:新增 `HomeLayoutMetrics.headerProgressBarWidth: CGFloat = 48`,
     细条用 `.frame(width: HomeLayoutMetrics.headerProgressBarWidth, height: 3)`。
   - 其他全部保留:Button 打开复盘(`showReviewFromStats`)、轨道和填充颜色(`sketch.opacity(0.25)` / `textPrimary`)、
     「X / Y」的字体和 `numberPop`、`frame(minHeight: 32)`、`contentShape`、整组无障碍设置,
     以及 `accessibilityIdentifier("HomeStatsBadge")`(UI 测试和商店截图脚本靠这个 id 进复盘)。
4. 同步改注释:第 1048–1050 行「统计入口独占一行,位于标题行和 tab 行之间」改成新位置和原因
   (标题行已有额度胶囊和齿轮,不再往里加东西;放在切换行右侧,进度隐藏时头部不再变高变矮)。
   `progressBarRow` 上方的注释(第 1594–1599 行)同步。

### 2.2 提交二:月历网格铺到按钮上方(`UI/Home/HomeMonthHeaderView.swift`、`UI/Home/HomeView.swift`)

1. `HomeLayoutMetrics`:
   - 删掉 `gridMonthFullHeightRatio`(第 150 行;全仓只有 `calendarExpandedHeight` 用它)。
   - 新增:
     ```swift
     /// 日历 tab 底部为录音按钮让出的高度:按钮(fabCompact 56)+ 上下各 md。
     static let calendarBottomReserve: CGFloat = WarmSize.fabCompact + WarmSpacing.md * 2   // 88
     /// 月历网格底边到录音按钮顶边的留白。
     static let gridBottomGap: CGFloat = WarmSpacing.xs   // 8
     ```
   - `calendarExpandedHeight(availableHeight:selectedTab:)`(第 249 行)改成:
     ```swift
     let reserve = calendarBottomReserve + gridBottomGap
     guard selectedTab == .calendar, availableHeight > reserve else { return 0 }
     return availableHeight - reserve
     ```
     函数上方的注释同步:删掉 5% 留白的说明,写清 88 + 8 的来源。
   - `bottomBarHeight` / `listBottomInset` / `bottomListFadeHeight` **不改**:它们服务今日 tab(按钮仍是 72pt)和列表的底部留白。
2. 底部渐隐带(`HomeView.swift` 第 684–697 行):高度按 tab 取,日历 tab 用 `calendarBottomReserve`,
   今日 tab 仍用 `bottomListFadeHeight`。这样渐隐带的顶边落在网格底边下方 8pt,不会盖住最后一行。
3. 日历收成周条后的高度保持现状(用户 2026-12-02 拍板):
   - 原因:`collapsedHeight`(`HomeView.swift` 第 1803 行)现在是 `max(48 + actualRowHeight, 周条实测高 + 4)`,
     `actualRowHeight` 来自 `dayRowHeight(availableHeight: fullHeight)`。改前所有 iPhone 机型的 `dayRowHeight` 都被下限钳在 80
     (最大的 Pro Max 算出来也只有 78.75);这次网格变高后,Plus / Pro Max 上会变成 92–96,
     收起后周条和列表之间会多出 12–16pt 空白。
   - 做法:`HomeLayoutMetrics` 新增
     ```swift
     /// 日历收成周条后的容器高度。行高部分固定用 gridMonthMinRowHeight(80),不跟随展开态行高:
     /// 改前所有机型 dayRowHeight 都被钳在 80,这样收起后和改前完全一致(用户 2026-12-02 拍板)。
     static func collapsedCalendarHeight(weekStripHeight: CGFloat) -> CGFloat {
         max(calendarFixedSectionHeight + gridMonthMinRowHeight, weekStripHeight + WarmSpacing.xxs)
     }
     ```
     `HomeView` 里的 `collapsedHeight` 改成调用它。
   - `actualRowHeight`、`rowStride`、`gridOffset` **不改**,收起动画里选中周的推移距离照旧。
   - 改写第 1798–1802 行的注释。原注释说「不能用 gridMonthMinRowHeight 兜底值,实际行高 > 80pt 时折叠容器装不下整行就截断」,
     要改成三点:为什么现在改用固定 80(用户决定收起后保持原样);接受的代价(收起动画进行中,选中靠下的周时,
     那一周底部最多多被裁掉 `actualRowHeight − 80`,Pro Max 上约 16pt,网格同时在淡出;任务多的周本来就比平均行高更高,
     改前也会被裁);`weekStripHeight` 那一项的作用照旧(图例换行时不裁周条)。

### 2.3 提交三:日历 tab 录音按钮收小(`UI/Shared/DesignSystem.swift`、`UI/Home/BottomTabBar.swift`、`UI/Home/HomeView.swift`)

1. `WarmSize` 新增 `static let fabCompact: CGFloat = 56`,注释写明「日历 tab 用;今日 tab 是主输入入口,仍用 `fab`(72)」。
   `fab` 本身**不改**。
2. `VoiceFAB`(`BottomTabBar.swift` 第 16 行)加参数 `var diameter: CGFloat = WarmSize.fab`:
   - 光晕直径改成 `diameter + WarmSize.fabHaloOverflow * 2`;
   - 按钮 `frame(width: diameter, height: diameter)`;
   - 图标按比例:`.font(.system(size: 28 * diameter / WarmSize.fab))`(56pt 时约 22pt);
   - 加 `.animation(WarmAnimation.springFast, value: diameter)`,让尺寸变化不依赖调用方有没有包 `withAnimation`。
     需要它的原因:新增成功 toast 的「去看看」(`attachGoLookAction`,第 1588 行)直接赋值 `selectedBottomTab = .calendar`,没有动画;
   - `.padding(.bottom, WarmSpacing.md)`、光晕外溢 16、呼吸动画、玻璃效果、描边、`accessibilityIdentifier("RecordFAB")` 都不变。
     这样按钮**底边位置不随尺寸变**,只有中心上移 8pt。
3. `voiceFABOverlay`(`HomeView.swift` 第 454 行):
   `VoiceFAB(diameter: selectedBottomTab == .calendar ? WarmSize.fabCompact : WarmSize.fab, ...)`。
4. 不用改:`FirstVoiceTrialHintMetrics.overlayOffsetY`(`FirstVoiceTrialHintView.swift` 第 118 行)按 72pt 按钮算位置,
   但这个提示只在今日 tab 出现(`isFirstTrialHintEligible`,`HomeView.swift` 第 2247 行,要求 `selectedBottomTab == .today`)。

---

## 3. 不要做

用户的 HTML 原型里有下面这些改动,**都不做**(滚动、单行事件条、颜色、进度位置这几项用户 2026-12-02 已确认):

| 原型里的改动 | 不做的原因 |
|---|---|
| 月历网格可上下滚动,底部补一周下个月 | 网格上的竖向拖动是「月视图折叠成周条」,加滚动会冲突;行高分配器本来就会铺满可用高度,不需要补周 |
| 事件条改成单行截断 | 列宽只有约 51–60pt,单行只剩三四个字(原型里两条「弄明白 …」分不出来);保持两行 |
| 加深分类字色、加深灰色事件条 | 未完成的条对比度已是 6.6–8.5:1(`WarmTheme.monthGridText`);灰条是已完成任务,故意做成 1.7:1 加删除线,加深后就和未完成的分不开了 |
| 进度条填充、tab 下划线改成红色 | 红色(`WarmTheme.primary`)只用于今天的日期圆和录音按钮 |
| 进度胶囊放在标题旁边 | 标题行已有额度胶囊和齿轮,大字号下容易把标题挤成竖排 |
| 切换行右边加「行高反映每日任务负荷」之类的说明文字 | 那是原型的设计说明,不是产品文案 |
| 今日列表的行改矮 | 行高 56/76 是现有设计规范,和这次的问题无关 |

另外不要动:行高分配器 `allocateRowHeights` 及其常量、`WeekStripCard`、`listBottomInset`、`FirstVoiceTrialHintMetrics`、
App Store 截图(`screenshots/`,之后单独重拍)、`headerTitleRowHeight` / `weeklySummaryRowHeight` 这类看起来没用的常量(不在本次范围)。

---

## 4. 已知风险(实测后在结果文档里写明)

1. **收起动画中的裁切(用户已接受)。** 按 §2.2 第 3 步,大屏机型上收起动画进行中,如果选中的是靠下的周,
   那一周底部会多被裁掉最多约 16pt,网格同时在淡出。在 Pro Max 上选中最后一周、慢慢下拉收起,录屏看一下,
   在结果文档里写明是否明显;录屏不用入库,明显的话截一帧放进 shots。
2. **按坐标点击录音按钮的 UI 测试。** `AppLaunchHelper.tapRecordFABByCoordinate()`(`VoiceTodoUITests/AppLaunchHelper.swift` 第 264 行)
   点的是「窗口中线,maxY − 52」。按 §2.3 的做法按钮底边不动,应该不受影响。跑一遍用到它的 `ScenarioTests`;
   如果有在日历 tab 上点按钮的用例,确认仍能点中。
3. **VoiceOver 朗读顺序变化。** 进度从 tab 前面挪到了 tab 后面,属于预期变化,不用处理。

---

## 5. 测试

1. 单元测试加进现有的 `VoiceTodoTests/UI/HomeMonthAllocatorTests.swift`(放现有文件里,不用重新生成工程):
   - `calendarExpandedHeight(availableHeight: 600, selectedTab: .calendar) == 504`
   - `calendarExpandedHeight(availableHeight: 600, selectedTab: .today) == 0`
   - `calendarExpandedHeight(availableHeight: 96, selectedTab: .calendar) == 0`(刚好等于让出的高度时返回 0)
   - `calendarBottomReserve == WarmSize.fabCompact + WarmSpacing.md * 2`
   - `collapsedCalendarHeight(weekStripHeight: 0) == 128`(48 + 80)
   - `collapsedCalendarHeight(weekStripHeight: 140) == 144`(周条更高时按周条)
2. 全量单元测试:`xcodebuild test -only-testing:VoiceTodoTests`,报执行 / 失败 / 跳过数。
3. UI 测试:跑 `ScenarioTests`,报结果;有失败的写明是不是这次改动导致的。

---

## 6. 截图验收(放 `docs/home-header-compact-shots/`,`before/` 和 `after/` 里同名成对)

以 iPhone 17 Pro 模拟器为主;第 1 条三台都拍,SE 第 3 代查最窄宽度,Pro Max 查折叠态。

| # | 场景 | 设备 | 文件名 |
|---|---|---|---|
| 1 | 日历 tab 展开月视图,中文,选中日有任务(进度可见),用一个任务多的月份 | SE / 17 Pro / Pro Max | `month-zh-se.png`、`month-zh-pro.png`、`month-zh-promax.png` |
| 2 | 同 1,英文和日文 | SE | `month-en-se.png`、`month-ja-se.png` |
| 3 | 日历 tab,选中一个没有任务的日子(进度隐藏) | 17 Pro | `month-empty-day-zh.png` |
| 4 | 日历 tab 折叠态(周条 + 列表) | Pro Max | `collapsed-zh-promax.png` |
| 5 | 今日 tab,列表滚到最底 | 17 Pro | `today-bottom-zh.png` |
| 6 | 日历 tab,动态字号调到 AX3 | 17 Pro | `month-ax3-zh.png` |

每张写出实测值(可以在 UI 测试里读 `app.otherElements["HomeHeader"].frame`,或者直接在截图上量):

- 头部高度,对照 §0.4。第 1 条(17 Pro)和第 3 条的头部高度必须**完全相同**。
- 月历网格高度(星期行顶边到最后一行底边),对照 §0.4。
- 网格底边到录音按钮顶边的距离(应约 8pt);按钮直径(日历 tab 56,今日 tab 72)。
- 第 1 条 before / after 用同一份数据:数出可见事件条的条数和「+N」的变化。
- 第 2 条:英文、日文下切换行不换行、不截断,进度完整显示。
- 第 4 条:周条底边到列表第一张卡片顶边的距离,改前、改后必须相同(±1pt)。
- 第 6 条:tab 文字没有被裁切。

某一条做不到时,**不要自己换方案**:截图交回,写明实测数据。

---

## 7. 结果文档格式(`docs/home-header-compact-results.md`)

1. 分支名、三个提交的 hash。
2. 改动文件,每个写一两句说明。
3. 单元测试、UI 测试的执行 / 失败 / 跳过数。
4. 截图表,以及每张的实测数据(对照 §0.4 和 §6)。
5. §4 三项风险的实测情况。
6. 和任务书不一致的地方、自己做的判断,逐条写明。
