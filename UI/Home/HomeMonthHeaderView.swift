import SwiftUI
import UIKit

struct HomeMonthHeaderView: View {
    let state: HomeCalendarState
    let onSelectDay: (Date) -> Void
    /// 从 Unscheduled 拖任务到日期格时触发（UUID = 任务，Date = 格子日期）。
    var onDropTodo: ((UUID, Date) -> Void)? = nil
    /// 左右滑翻月回调：参数 +1 = 下一月，-1 = 上一月。
    /// 手势挂在本视图（日历区域）本身——挂在这里的 recognizer，
    /// 其 host view 的 bounds 只覆盖日历区，起点天然在日历区，不需要 startLocation 判定。
    ///
    /// 调用方契约：本视图自带手势在 `onShiftPeriod != nil` 时始终激活,Header **不做 tab 守卫**——
    /// 外层(HomeView.monthHomeView)必须仅在 `selectedBottomTab == .calendar` 时渲染本视图,
    /// 否则「今日」tab 误挂载时左右滑仍会触发翻月。
    var onShiftPeriod: ((Int) -> Void)? = nil
    /// 点击月格事件条 → 打开 todo 详情。nil = 事件条不可点。
    /// 透传给 HomeMonthGridButton.onOpenTodo。
    var onOpenTodo: ((TodoItemData) -> Void)? = nil
    /// 事件条长按菜单与拖动(2026-12)。透传给 HomeMonthGridButton.barActions。
    var barActions: MonthGridBarActions? = nil
    /// 网格总预算高度(来自 GeometryReader)。0 = 不约束,用默认行高。
    var availableHeight: CGFloat = 0

    /// 把 42 天按周分组,过滤掉全是跨月溢出的行(如纯下月 3-9 号那一行)。
    /// 保留跨月混合行(如上月 30-31 + 本月 1-2,或本月 29-31 + 下月 1-2)。
    /// 对齐 HTML 参考稿 `weeks.filter(w => w.some(d => !d.out))`。
    /// 删掉纯溢出行后,剩余周分到更多高度,格子内能显示更多事件条。
    private var weekGroups: [[Date]] {
        let raw = stride(from: 0, to: state.visibleDays.count, by: 7).map {
            Array(state.visibleDays[$0..<min($0 + 7, state.visibleDays.count)])
        }
        return raw.filter { week in
            week.contains { state.calendar.isDate($0, equalTo: state.visibleMonthAnchor, toGranularity: .month) }
        }
    }

    /// 注水法分配结果:行高 + 每周可显示条数 + 内部用的 weekGroups。
    /// 把 weekGroups / demandPerDay / 分配三步合并到单一 computed property,
    /// 让 body 只触发一次完整计算(而不是三个独立 computed 各自重建数组)。
    private struct AllocationResult {
        let weekGroups: [[Date]]
        let rowHeights: [CGFloat]
        let barsShown: [Int]
    }

    private var allocation: AllocationResult {
        let weeks = weekGroups
        // 2026-11:每天传两个数(未完成 / 全部),分配器先按未完成分高度,
        // 已完成的只用剩余空间——已完成多的周不再抢走今天待办的高度(用户 2026-11-23 反馈)。
        let demandPerDay = weeks.map { week in
            week.map { day -> HomeLayoutMetrics.DayDemand in
                let key = TodoOccurrenceData.dayKey(for: day, calendar: state.calendar)
                let occurrences = state.occurrencesByDay[key] ?? []
                let open = occurrences.lazy.filter { !$0.isCompleted }.count
                return HomeLayoutMetrics.DayDemand(open: open, total: occurrences.count)
            }
        }
        let budget = max(0, availableHeight - HomeLayoutMetrics.calendarFixedSectionHeight)
        let (rowHeights, barsShown) = HomeLayoutMetrics.allocateRowHeights(
            demandPerDay: demandPerDay, budgetHeight: budget
        )
        return AllocationResult(weekGroups: weeks, rowHeights: rowHeights, barsShown: barsShown)
    }

    var body: some View {
        VStack(spacing: WarmSpacing.xs) {
            // weekday 标签行:居中对齐,与下方日期格内居中的日数字对齐(Apple Calendar 式布局:
            // 日数字居中在格子顶部,事件条左对齐填满宽度)。weekday 中心和日数字中心都在列中心。
            // spacing 必须与下方格子行 (gridColumnSpacing=2) 一致:7 列等宽分配,
            // spacing 不同会逐位累积偏移,weekday 不在对应格子正上方。
            HStack(spacing: HomeLayoutMetrics.gridColumnSpacing) {
                ForEach(state.weekHeaderDays, id: \.self) { day in
                    Text(state.weekdayTitle(for: day))
                        .font(WarmFont.caption(9))
                        .foregroundColor(WarmTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
            }

            // 注水法变高行网格:忙的周高,空的周矮。
            // 注意:此处用 VStack+HStack 而非 LazyVGrid —— 因为每行高度由分配器独立决定(变高),
            // LazyVGrid 的 GridItem sizing 无法给每行不同 rowHeight。
            // 代价:失去行级懒加载。但月视图展开态下 6 行通常全部可见(等同 LazyVGrid 会渲染的量),
            // 仅在折叠态 + 小屏可能只看到 1-2 行——那时 ZStack 内 WeekStripCard 占据可见区,
            // 网格层 opacity 已淡到接近 0,SwiftUI 仍会构建但其开销可接受(42 格 × 简单 Text)。
            let alloc = allocation
            VStack(spacing: HomeLayoutMetrics.gridRowSpacing) {
                // id 用每周第一天:offset 会在翻月时复用(新月份第 0 周 offset 仍=0),
                // SwiftUI diff 认为"同一 id"不重建子视图,旧周 cell 的 @State(isDropTargeted)
                // 被新周继承 + alloc 结果延迟一帧应用。用周首日作 id 保证月份切换时
                // SwiftUI 识别为全新的 week identity,正确重建子树。
                ForEach(Array(alloc.weekGroups.enumerated()), id: \.element.first) { weekIndex, weekDays in
                    HStack(spacing: HomeLayoutMetrics.gridColumnSpacing) {
                        ForEach(weekDays, id: \.self) { day in
                            dayCell(day, maxBars: alloc.barsShown[weekIndex], rowHeight: alloc.rowHeights[weekIndex])
                        }
                    }
                    .frame(height: alloc.rowHeights[weekIndex])
                }
            }
        }
        // 水平 padding 用 xxs(4):七列格里中文条目宽度紧张("要…"只能塞两三个字),
        // 容器每侧 24pt padding 占去 ~12% 屏宽纯属浪费。从 24pt 一路降到 4pt 后,
        // 相比 8pt 再多 ~4pt 可用宽度(每格 +0.57pt,中文条目约多塞 0.5 个字)。
        // 留 4pt 不归零:防边格被 iPhone 屏幕圆角裁切、避免格子贴屏幕边显得溢出。
        // 纯留白方案:格子无独立白底/描边,贴边靠 4pt 边距 + 事件条自身圆角区分。
        // 上方 headerView 保留水平 20pt padding(WarmSpacing.lg),形成"上呼吸、下铺满"的层次;
        // 折叠态 WeekStripCard 外层复用本常量(见 HomeView),周/月同宽同列。
        .padding(.horizontal, HomeLayoutMetrics.monthGridPaddingHorizontal)
        .padding(.top, WarmSpacing.xxs)
        .padding(.bottom, WarmSpacing.sm)
        // 横向翻月：只识别水平主导（horizontal > vertical）且超过阈值的滑动。
        // 垂直方向的网格折叠由 monthHomeView 外层手势处理——
        // 两个手势都用 SimultaneousDragGesture(allow simultaneous)，可共存不互斥。
        .gesture(
            SimultaneousDragGesture(minimumDistance: HomeLayoutMetrics.periodDragThreshold) { drag in
                let vertical = abs(drag.translation.height)
                let horizontal = abs(drag.translation.width)
                guard horizontal > vertical,
                      horizontal > HomeLayoutMetrics.periodSwipeThreshold else { return }
                onShiftPeriod?(drag.translation.width < 0 ? 1 : -1)
            }
        )
    }

    /// 日期格:maxBars 由注水法分配器决定(动态 cap,跟着每行物理高度走),rowHeight 是该周行高。
    /// maxBars 在传入前夹紧到 [0...gridMaxBarsPerCellHardLimit]:
    /// 分配器已保证不超过上限,但夹紧作为防御,防止未来分配器改动引入超大的值导致格子撑爆。
    /// 这是唯一调用 HomeMonthGridButton 的路径,clamping 集中在这里。
    @ViewBuilder
    private func dayCell(_ day: Date, maxBars: Int, rowHeight: CGFloat) -> some View {
        let dropCallback = onDropTodo.map { callback in { (id: UUID) in callback(id, day) } }
        let clampedBars = max(0, min(HomeLayoutMetrics.gridMaxBarsPerCellHardLimit, maxBars))
        HomeMonthGridButton(
            dayState: state.dayState(for: day),
            onSelect: onSelectDay,
            onDropTodo: dropCallback,
            rowHeight: rowHeight,
            maxVisibleEvents: clampedBars,
            onOpenTodo: onOpenTodo,
            barActions: barActions
        )
    }
}

// MARK: - Home layout constants

enum HomeLayoutMetrics {
    /// 网格+月单格最小行高。
    static let gridMonthMinRowHeight: CGFloat = 80
    /// 月历表头固定段高度（星期表头 + VStack spacing + padding）≈ 48pt。
    static let calendarFixedSectionHeight: CGFloat = 48
    /// 单行日期格最小高度。
    static let dayRowMinHeight: CGFloat = 22
    /// 悬浮 FAB 的实心占地(不含柔性光晕)。
    /// 组成:WarmSize.fab(按钮直径) + WarmSpacing.md * 2
    ///   - 一份 md = VoiceFAB 自身 .padding(.bottom),让按钮浮在 home indicator 上方
    ///   - 一份 md = 最后一张卡底边到 FAB 按钮顶边的可读间隙
    /// 2026-07-27 注:VoiceFAB 改为悬浮 overlay 后,光晕不占 safeAreaInset,
    /// 此值仅用于:1) List contentMargins 底部留白;2) 渐隐带高度;3) 月网格 expand 态扣减。
    static let bottomBarHeight: CGFloat = WarmSize.fab + WarmSpacing.md * 2
    /// 底部列表渐隐高度:独立常量,用于 LinearGradient 遮罩高度。
    /// 需覆盖整个悬浮 FAB,卡片才能从按钮背后穿过并溶入背景,
    /// 而不是从按钮左右两侧半露出来。当前与 bottomBarHeight 等值。
    static let bottomListFadeHeight: CGFloat = bottomBarHeight
    /// 列表底部滚动留白:静止滚到底时,最后一张卡完整可读,不被 FAB 遮。
    /// 悬浮改造后此值 = bottomBarHeight(fadeHeight 不再叠加进 inset,
    /// 渐隐只负责视觉过渡,不负责推高列表最后一项的位置)。
    static let listBottomInset: CGFloat = bottomBarHeight
    /// 空状态 top inset。
    static let emptyStateTopInset: CGFloat = 80
    /// 网格折叠手势的最小跟踪距离(pt)。低于此值不派发 onChanged,防误触。
    static let collapseDragThreshold: CGFloat = 40
    /// 网格折叠的位移满量(pt):用户滑满此距离即 progress 0→1。
    /// 必须 > collapseDragThreshold,否则首帧 delta 立刻超 1。
    static let collapseTravelDistance: CGFloat = 80
    /// 松手时认定为"快速轻扫"的速度阈值(pt/s)。超过此值直接 snap 到目标端,
    /// 不走 progress>0.5 的位移判定。对齐 SwiftUI DragGesture 默认 minimumTouchDuration 语义。
    static let collapseFlickVelocity: CGFloat = 500
    /// 翻月水平滑动触发阈值(pt)。
    static let periodSwipeThreshold: CGFloat = 60
    /// 翻月手势的最小跟踪距离(pt)。略低于 periodSwipeThreshold,
    /// 保证达 60pt 触发前已开始跟踪,避免 UIKit 内置 ~10pt 阈值直接派发事件。
    static let periodDragThreshold: CGFloat = 40
    /// Calendar tab 列表可见/可点击的 progress 阈值:progress 高于此值才渲染
    /// HomeSelectedDayListView。opacity 与 allowsHitTesting 共用同一阈值,
    /// 避免"看得见但点不动"的交互死区。
    /// 0.3:对齐 opacity 视觉感受——progress<0.3 时网格几乎不透明(>70%),
    /// 列表即使渲染也基本不可见,提前挂载只浪费内存与初次 layout 开销。
    static let collapseListVisibleThreshold: CGFloat = 0.3

    // MARK: - Header 常量
    static let headerTitleRowHeight: CGFloat = 50
    /// 切换行(今日/日历 tab + 右侧统计入口)的最小行高。
    /// 2026-12 头部两行化:统计入口并进本行,38→32 对齐 progressBarRow 的
    /// frame(minHeight: 32)——进度显示/隐藏时行高恒 32,头部总高恒定。
    static let viewSwitcherRowHeight: CGFloat = 32
    static let weeklySummaryRowHeight: CGFloat = 30
    /// 切换行右侧统计入口里 3pt 进度条的固定宽(pt)。
    /// 头部两行化(2026-12)后统计入口不再占满整行——固定宽让它与「X / Y」
    /// 只占行尾一小块,tab 文字优先取宽。
    static let headerProgressBarWidth: CGFloat = 48

    // MARK: - MonthGrid(展开态月历网格)布局常量
    /// 月历网格容器水平 padding(= WarmSpacing.xxs = 4pt)。
    /// 折叠态 WeekStripCard 的外层水平 padding(HomeView)复用同一常量——
    /// 周/月两视图必须同宽,折叠/展开动画里日期才不会横向跳(用户 2026-09-19 反馈)。
    /// 仍留极少边距,避免边格被 iPhone 屏幕圆角裁切、不让格子贴屏幕边显得溢出。
    /// 引用 WarmSpacing.xxs 而非裸字面量,design system 调整 xxs 时自动跟随。
    static let monthGridPaddingHorizontal: CGFloat = WarmSpacing.xxs

    // MARK: - MonthGrid 底部让位(2026-12 网格铺满改造,docs/home-header-compact-task.md §2.2)
    /// 日历 tab 底部为录音按钮让出的高度(88),组成见本段末尾。
    /// 自安全区底边向上的实际占位(对照 VoiceFAB 布局):0..16 底 padding(md)、
    /// 16..32 光晕下半外溢、32..88 按钮本体(按钮顶边 = 本值 = reserve 顶)。
    /// 注意光晕**上半**外溢(88..104)越出本值,会以约 0.22 透明度盖到网格容器
    /// 底部约 8pt(96..104)。这 8pt 落在网格自身 12pt 下内边距里,末行内容碰不到;
    /// 以后若收掉这段下内边距,光晕就会盖到末行。渐隐带(顶边 88)不盖网格。
    /// 今日 tab 不用它——按钮仍是 72pt,底部让位照旧走 bottomBarHeight(104)。
    /// 组成 = 按钮(fabCompact 56)+ 下 padding(md 16)+ 光晕下半外溢(fabHaloOverflow 16):
    /// 后两项现值恰好相等,按各自语义引用,design system 单独调其中一个时自动跟随。
    static let calendarBottomReserve: CGFloat = WarmSize.fabCompact + WarmSpacing.md + WarmSize.fabHaloOverflow
    /// 月历网格底边到录音按钮顶边的留白。
    static let gridBottomGap: CGFloat = WarmSpacing.xs

    // MARK: - WeekStripCard(折叠态周条)布局常量
    // 集中管理 WeekStripCard 内部布局字面量,调间距改这里,不散落在 View body 里。
    /// 根 VStack spacing(7 天行 / 图例行)。
    static let weekStripSectionSpacing: CGFloat = 8
    /// 7 天行 HStack 列间距。必须等于 gridColumnSpacing:周条与月网格共用同一套
    /// 7 列几何(同容器宽 + 同列距),列距不同会让七列中心线在折叠/展开过渡中
    /// 横向错位。引用而非重复字面量,改列距两处自动同步。
    static let weekStripDaySpacing: CGFloat = gridColumnSpacing
    /// 单格 VStack(weekday / 圆 / 圆点)spacing。
    static let weekStripCellSpacing: CGFloat = 7
    /// 日期圆直径。
    static let weekStripCircleDiameter: CGFloat = 28
    /// 圆点直径(每个事件一个)。
    static let weekStripDotDiameter: CGFloat = 5
    /// 圆点行 spacing。
    static let weekStripDotSpacing: CGFloat = 3
    /// 圆点行区域固定高度(两行)。
    /// 2 * weekStripDotDiameter + 1 * weekStripDotSpacing = 2*5 + 3 = 13pt。
    /// 锁死高度避免完成/取消时 cell 高度抖动导致 HStack 内 7 天垂直对齐错位。
    /// 无论当天 1 个点还是 7 个点,都占这个高度——大多数天第二行会留空,换取视觉稳定。
    static let weekStripDotsAreaHeight: CGFloat = 13
    /// 图例 FlowLayout 横向间距(单项之间)。
    static let legendRowSpacing: CGFloat = 14
    /// 图例 FlowLayout 换行时的行间距。4pt 与 WarmSpacing.xxs 对齐,保持紧凑。
    static let legendRowVerticalSpacing: CGFloat = 4
    /// 图例单条(圆点 + 文字)spacing。
    static let legendItemSpacing: CGFloat = 5
    /// 图例圆点直径。
    static let legendDotDiameter: CGFloat = 6
    /// 图例文字字号。
    static let legendFontSize: CGFloat = 11
    /// 周条上下 padding(去卡片底后保留的呼吸空间;水平方向不另加 padding,
    /// 由 HomeView 外层统一用 monthGridPaddingHorizontal 对齐月网格)。
    static let weekStripPaddingTop: CGFloat = 12
    static let weekStripPaddingBottom: CGFloat = 10

    /// 月历展开态高度（容器封顶值）。
    /// 2026-07-27 注:VoiceFAB 改为悬浮 overlay 后,root ZStack 不再被 safeAreaInset
    /// 砍掉底部 144pt(旧 bottomBarHeight),传给本函数的 availableHeight 相应变大。
    ///
    /// 2026-12 网格铺满改造(用户拍板,docs/home-header-compact-task.md §0.3 第 2 条):
    /// 去掉 5% 比例留白,底边直接铺到录音按钮上方 8pt(gridBottomGap)。
    /// 让出的 88 + 8 的来源(均从 safe area 底边起算):
    ///   - calendarBottomReserve 88 = 按钮直径(fabCompact 56)
    ///     + 下方 VoiceFAB 的 .padding(.bottom, md)(16,按钮浮在 home indicator 上方)
    ///     + 光晕下半外溢(fabHaloOverflow 16,夹在 padding 与按钮底边之间,按钮顶边=88 处);
    ///   - gridBottomGap 8 = 网格底边到按钮顶边的留白。
    /// 当 availableHeight ≤ reserve(极小窗口/横屏小高度)时返回 0,
    /// 月网格让位给列表 —— 由调用方决定是否回退到周视图。
    static func calendarExpandedHeight(availableHeight: CGFloat, selectedTab: BottomTab) -> CGFloat {
        let reserve = calendarBottomReserve + gridBottomGap
        guard selectedTab == .calendar, availableHeight > reserve else { return 0 }
        return availableHeight - reserve
    }

    /// 日历收成周条后的容器高度(2026-12 用户拍板 §0.3 第 4 条:收起后保持现状,不随网格变高)。
    /// 行高部分固定用 gridMonthMinRowHeight(80),不跟随展开态行高:
    /// 改前所有 iPhone 机型的 dayRowHeight 都被下限钳在 80(最大的 Pro Max 也只算出 78.75),
    /// 固定 80 保证收起后的周条/列表位置与改前完全一致。
    /// weekStripHeight 项的作用照旧:图例 FlowLayout 换行时按周条实测高度兜底,不裁周条。
    static func collapsedCalendarHeight(weekStripHeight: CGFloat) -> CGFloat {
        max(calendarFixedSectionHeight + gridMonthMinRowHeight, weekStripHeight + WarmSpacing.xxs)
    }

    // MARK: - 注水法行高分配器常量
    /// 单条事件文字条高度(pt),容纳两行 9pt 标题。
    static let gridBarHeight: CGFloat = 24
    /// 事件条之间的垂直间距(pt)。
    static let gridBarSpacing: CGFloat = 2
    /// 每格固定开销(日数字行 + padding ≈ 20pt)。
    static let gridCellChrome: CGFloat = 20
    /// 「+N」与日数字(胶囊)之间的最小水平间隙(pt,2026-11-26)。
    /// 格子内宽 ~49pt、两位数胶囊 ~21pt 居中,右半段只剩 ~14pt —— 「+N」再贴上来
    /// 会连读成「24+14」(实测仅隔 ~0.3pt)。此值只约束最小间隙;「+N」位数放不下时
    /// 由 minimumScaleFactor 缩字号(最多 0.6)保证间隙,不截断 —— 「+N」的数字
    /// 没有上限(当天所有未显示的未完成数,今天格还会注入「稍后」「待定日期」任务),
    /// 三位数必须能显示。见 docs/month-grid-plus-n-gap-task.md。
    static let gridOverflowMinGap: CGFloat = 2
    /// 网格行间距(pt)。
    /// 纯留白方案:去卡片描边后唯一分隔手段是间距。8pt(= WarmSpacing.xs)对齐 Notion Calendar
    /// 周间留白感;再大会吃掉预算导致 barsShown 减少,再小则周与周贴在一起失去层级。
    /// 列间用 gridColumnSpacing(2pt),不改——列宽紧张(中文事件条),2pt 已够。
    static let gridRowSpacing: CGFloat = 8
    /// 网格列间距(pt)。
    static let gridColumnSpacing: CGFloat = 2
    /// 单格事件条数的**硬上限**(防极端屏幕尺寸导致 cap 过大)。
    /// 实际显示上限由下方 `allocateRowHeights` 内的 `estimatedCap` 根据每行物理高度反推,
    /// 这里只作为天花板。15 对应格子高度 408pt(need(15) = gridCellChrome + 15*gridBarHeight + 14*gridBarSpacing
    /// = 20 + 360 + 28 = 408),仅在超大屏 + 1~2 周的极端月份下被命中。正常月份下 estimatedCap 才是实际生效值。
    static let gridMaxBarsPerCellHardLimit: Int = 15

    /// 单日对行高的**两层需求**(2026-11)。
    /// - `open`:未完成条数。这是「必须尽量显示出来」的一层。
    /// - `total`:全部条数(未完成 + 已完成)。已完成只应吃剩余空间。
    /// 恒有 `open <= total`。
    struct DayDemand {
        let open: Int
        let total: Int
    }

    /// 显示 bars 条事件条所需的行高:日数字行(chrome)+ bars 条 + 条间 gap。
    /// bars <= 0 时只剩 chrome。分配器内部与测试共用同一份公式。
    static func needHeight(bars: Int) -> CGFloat {
        bars <= 0 ? gridCellChrome
            : gridCellChrome + CGFloat(bars) * gridBarHeight + CGFloat(bars - 1) * gridBarSpacing
    }

    /// 注水法行高分配(对齐 HTML month-view-allocator.html 的 allocate 函数)。
    ///
    /// 核心思路:忙的周行高更高,空的周更矮,但不会饿死任何一周。
    /// 1. **估算 cap**:用平均行高(avail/n)反推能容几条事件条,作为 Pass 1+2 注水的
    ///    `initialDemand` 上限。用途:防止单周抢光预算(一个 15 条事件的周不该饿死其他周)。
    /// 2. **真实 demand(两层)**:每周最忙日的条数,只受 `gridMaxBarsPerCellHardLimit` 截断。
    ///    `openDemand` 只数未完成,`totalDemand` 数全部。不被估算 cap 砍——Pass 3a 直接按它们继续,
    ///    避免"行高被撑高后却仍卡在估算上限"。
    /// 3. Pass 1:给每个有未完成任务的周分 1 条
    /// 4. Pass 2:注水,受 initialDemand 约束,反复提升"当前显示最少条数"的周
    ///    (tie-break: 未完成的隐藏数更多优先)
    /// 5. Pass 3a (新增):剩余像素优先给还有真实隐藏事件的周继续加条,不受 initialCap 砍。
    ///    先按 openDemand 补未完成,全部补完后才按 totalDemand 补已完成(2026-11)
    /// 6. Pass 3b:Pass 3a 因 slack 不够一条完整 bar 中断时,把剩余 slack 平均分给
    ///    还有隐藏事件的周,优先未完成没显示完的周,其次任何隐藏周(空周不参与,保持自然高度)。
    ///    所有周都已满足时退化为平均分,保证网格填满屏幕
    /// 7. Pass 4 (新增):按 Pass 3 最终行高回补 shown——Pass 3b 给的 slack 可能让某周
    ///    正好多装一条,这里按真实 rows[i] 反推 actualCap 把 shown 拉满
    ///
    /// 修复历史:原算法 Pass 3 平均撒 slack,出现"格子高度够装 4 条却只显示 2 条"的视觉 bug
    /// (估算 cap 把 demand 砍到 2,Pass 3 撑高行高却没回头加条),用户 2026-07-26 反馈。
    ///
    /// 两层需求的行高分配:未完成层先吃满,再给全部层。
    ///
    /// 改动原因(2026-11,用户反馈):原实现按「当天全部事项数」分高度,已完成也计入需求。
    /// 已完成多的周会在 Pass 3a(隐藏最多的周优先)里抢走高度,今天 7 件未完成只露出 1 条。
    /// 现在 Pass 1/2 与 Pass 3a 第一段只看未完成(`openDemand`),已完成的在 Pass 3a 第二段
    /// 用剩余 slack 补进来。
    ///
    /// 回归保证:没有已完成的输入下 `openDemand == totalDemand`,第二段立即退出,
    /// 其余各 pass 与旧实现逐行等价(HomeMonthAllocatorTests 锁住)。
    static func allocateRowHeights(
        demandPerDay: [[DayDemand]],   // [周][日] = 未完成数 / 全部数
        budgetHeight: CGFloat
    ) -> (rowHeights: [CGFloat], barsShown: [Int]) {
        let n = demandPerDay.count
        guard n > 0 else { return ([], []) }

        let barH = gridBarHeight
        let gap = gridBarSpacing
        let chrome = gridCellChrome
        let rowGap = gridRowSpacing

        let avail = budgetHeight - rowGap * CGFloat(n - 1)

        // 真实需求(两层):每周最忙日的条数,只受 hardCap 截断(防极端屏幕 15 条以上)。
        // openDemand 给 Pass 3a 第一段用,totalDemand 给第二段 / 3b / Pass 4 用——不受估算 cap 砍。
        let openDemand = demandPerDay.map { week in
            min(gridMaxBarsPerCellHardLimit, week.map(\.open).max() ?? 0)
        }
        let totalDemand = demandPerDay.map { week in
            min(gridMaxBarsPerCellHardLimit, week.map(\.total).max() ?? 0)
        }

        // 估算 cap:用平均行高反推,作为 Pass 1+2 注水的 demand 上限。
        // need(N) = chrome + N*barH + (N-1)*gap = (chrome - gap) + N*(barH + gap)
        // 反推 N = (rowHeight - chrome + gap) / (barH + gap)
        // 4 周的月每行高度大 → cap 大,6 周的月 → cap 小。
        // 估算 cap 只用于防止 Pass 2 注水阶段一忙周抢光预算;Pass 3a 之后用真实 demand 不再受此约束。
        // initialDemand 只按未完成数夹(2026-11):已完成不占 Pass 1/2 的注水名额。
        let estimatedRowHeight = avail / CGFloat(n)
        let estimatedCap = max(0, Int((estimatedRowHeight - chrome + gap) / (barH + gap)))
        let initialDemand = openDemand.map { min(estimatedCap, $0) }

        let need = needHeight(bars:)
        var shown = Array(repeating: 0, count: n)

        /// 从 shown[i] 到 shown[i]+1 的实际像素增量。
        /// 第 0→1 条:只加 barH(无前导 gap);后续每条:加 barH+gap。
        func increment(forCurrentShown cur: Int) -> CGFloat {
            cur == 0 ? barH : barH + gap
        }

        var used = need(0) * CGFloat(n)

        // Pass 1: 给每个有未完成任务的周分 1 条(受 initialDemand 约束)
        for i in 0..<n {
            let inc = increment(forCurrentShown: shown[i])
            if initialDemand[i] > 0 && used + inc <= avail {
                shown[i] = 1
                used += inc
            }
        }

        // Pass 2: 注水——反复提升当前最少条数的周(受 initialDemand 约束)
        while true {
            var best = -1
            var bestShown = Int.max
            var bestHidden = -1
            for j in 0..<n {
                if shown[j] >= initialDemand[j] { continue }
                let inc = increment(forCurrentShown: shown[j])
                if used + inc > avail { continue }
                // tie-break 只数未完成的隐藏数(已完成不算"被藏起来的待办")。
                let hidden = demandPerDay[j].reduce(0) { $0 + max(0, $1.open - shown[j]) }
                if shown[j] < bestShown || (shown[j] == bestShown && hidden > bestHidden) {
                    bestShown = shown[j]
                    bestHidden = hidden
                    best = j
                }
            }
            if best < 0 { break }
            used += increment(forCurrentShown: shown[best])
            shown[best] += 1
        }

        // 计算进入 Pass 3 的初始 rows 和 slack
        var rows = shown.map(need)
        var slack = avail - rows.reduce(0, +)

        // Pass 3a (新增): slack 优先给还有真实隐藏事件的周继续加条。
        // 这里是「高度够却显示少」bug 的核心修复:Pass 2 因 estimatedCap 估算偏低
        // 导致 initialDemand 被砍,这里用真实 demand 把条数补回来。
        // 同时实现「忙的周高、空的周矮」——没有未完成的周(openDemand=0)不参与第一段,
        // 它们的 slack 先流向有未完成的周。
        //
        // 复杂度:O(n × Σ totalDemand),n≤6 且 Σ totalDemand ≤ 6*hardCap=90 → 最坏 540 步/段,两段可接受。
        //
        // 两个出口:
        //   (a) best<0 —— 这一层的需求已全部满足(第二段出口 a 时 Pass 3b 的第 1/2 档收件人必为空,走平摊 fallback)
        //   (b) slack<inc —— slack 不够一条完整 bar,但仍有周 demand>shown,Pass 3b 的对应档位收件人非空
        //
        // 返回 true = 出口 (a),false = 出口 (b)(或进函数时已无 slack)。
        func pass3a(_ demand: [Int]) -> Bool {
            while slack > 0 {
                // 选当前隐藏事件最多的周;tie-break:shown 最少优先(与 Pass 2 注水哲学一致),
                // 仍并列时取 index 最小(稳定排序)
                var best = -1
                var bestHidden = 0
                var bestShown = Int.max
                for j in 0..<n {
                    let hidden = demand[j] - shown[j]
                    if hidden <= 0 { continue }
                    if hidden > bestHidden
                        || (hidden == bestHidden && shown[j] < bestShown) {
                        bestHidden = hidden
                        bestShown = shown[j]
                        best = j
                    }
                }
                if best < 0 { return true }  // 出口 (a)

                let inc = increment(forCurrentShown: shown[best])
                guard slack >= inc else { return false }  // 出口 (b)
                shown[best] += 1
                rows[best] = need(shown[best])
                slack -= inc
            }
            return false
        }

        // 2026-11 两层需求:第一段只给未完成,第二段才轮到已完成。
        // 第一段因 slack 不够而中断时(出口 b)不进第二段——未完成还没吃满,
        // 剩下的零头留给 Pass 3b 分给还有未完成的周,不能让已完成插队。
        if pass3a(openDemand) {
            _ = pass3a(totalDemand)
        }

        // Pass 3b: Pass 3a 出口 (b) 时,把剩余 slack 平均分给还有隐藏事件的周——
        // 它们行高再补一点,Pass 4 可能正好够多装一条。
        // 收件人分三档,先到先得(2026-11-24 review 修复):
        //   1. 还有未完成没显示完的周——第一段(未完成层)出口 b 时,零头只能流向它们;
        //      否则零头被「只剩已完成没显示」的周分走,本来能在 Pass 4 多装一条未完成的周
        //      装不上,变成已完成让未完成少显示一条(违反「空间不够时先缩已完成的」)。
        //   2. 没有第 1 档时:还有任何事项没显示完的周(未完成已显示完,轮到已完成)。
        //   3. 都没有时:所有周(出口 a 的 fallback,平摊保证网格填满屏幕;
        //      此时多余空间无法转化为条,平摊是最不破坏视觉的选择)。
        // 没有隐藏事件的周不参与第 1/2 档分配(空周保持 need(shown) 自然高度)。
        if slack > 0 {
            let weeksWithOpenHidden = (0..<n).filter { openDemand[$0] > shown[$0] }
            let weeksWithAnyHidden = (0..<n).filter { totalDemand[$0] > shown[$0] }
            let recipients = !weeksWithOpenHidden.isEmpty ? weeksWithOpenHidden
                : !weeksWithAnyHidden.isEmpty ? weeksWithAnyHidden
                : Array(0..<n)
            let per = floor(slack / CGFloat(recipients.count))
            for i in recipients {
                rows[i] += per
            }
            var rem = Int((slack - per * CGFloat(recipients.count)).rounded())
            var k = 0
            while rem > 0 {
                rows[recipients[k % recipients.count]] += 1
                rem -= 1
                k += 1
            }
        }

        // Pass 4 (新增): 按真实行高回补 shown。
        // Pass 3b 给的 slack 可能让某周正好多装一条(实际高度 ≥ need(shown+1)),
        // 这里按真实 rows[i] 反推 actualCap 把 shown 拉满。
        // 数学保证安全:need(actualCap) ≤ rows[i] 恒成立。
        // 证明:actualCap = floor((rows[i] - chrome + gap) / (barH + gap))
        //      ≤ (rows[i] - chrome + gap) / (barH + gap)
        //   ⇒ need(actualCap) = chrome + actualCap*barH + (actualCap-1)*gap
        //                      = (chrome - gap) + actualCap*(barH + gap)
        //                      ≤ (chrome - gap) + (rows[i] - chrome + gap) = rows[i]  ∎
        for i in 0..<n where totalDemand[i] > shown[i] {
            let actualCap = max(0, Int((rows[i] - chrome + gap) / (barH + gap)))
            // precondition(而非 assert):Release build 也守护不变量。
            // 不变量被破坏 = 算法逻辑错误,应当显式崩溃而非静默错排版本。
            precondition(need(actualCap) <= rows[i], "Pass 4 invariant violated: need(\(actualCap))=\(need(actualCap)) > rows[\(i)]=\(rows[i])")
            shown[i] = min(actualCap, totalDemand[i])
        }

        return (rows, shown)
    }

    static func dayRowHeight(availableHeight: CGFloat) -> CGFloat {
        guard availableHeight > 0 else { return WarmSpacing.xxxl }
        let rows: CGFloat = 6
        let usable = max(0, availableHeight - calendarFixedSectionHeight - gridSpacing(forRows: rows))
        return max(dayRowMinHeight, max(usable / rows, gridMonthMinRowHeight))
    }

    private static func gridSpacing(forRows rows: CGFloat) -> CGFloat {
        gridRowSpacing * max(0, rows - 1)
    }
}

/// 测量 WeekStripCard 的实际渲染高度,上报给父容器(HomeView 的折叠态 ZStack)。
/// 折叠态容器高度(collapsedHeight)原本按"月网格表头 + 单行图例"预估,固定为
/// calendarFixedSectionHeight + actualRowHeight。当本周 7 种类型齐全、图例 FlowLayout
/// 换到第二行时,卡片实际高度会超出该固定值,被外层 .clipped() 裁切——表现为最后一项
/// ("Other")被盖住、卡片底部圆角被直角框切平。父容器取 max(原值, 实测高度) 即可容纳。
/// 跟 `UI/ConfirmSheet/ConfirmSheetView.swift` 的 `SheetContentHeightKey` 同套路。
struct WeekStripHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Week strip card (折叠态周条)

/// 折叠态的周条:7 天 + 圆点 + 图例。
/// 与月网格同款「纯留白」方案:无卡片底/描边,水平边距与列间距同月网格
/// (用户 2026-09-19 反馈:周/月两视图宽度不一致不美观,折叠/展开时列线错位)。
///
/// **展开整月入口**:可见按钮已删除(用户通过下拉手势展开,首次由 `ExpandMonthHintView` 引导)。
/// `onExpand` 保留——仅供 VoiceOver `accessibilityAction` 兜底使用,盲人用户仍可通过
/// 双击"展开整月"动作触发展开,避免动画引导对 VoiceOver 不可见导致的可达性回退。
struct WeekStripCard: View {
    let state: HomeCalendarState
    let onSelectDay: (Date) -> Void
    let onExpand: () -> Void
    /// 左右滑切周回调。+1 = 下一周, -1 = 上一周。
    /// 父容器(HomeView.monthHomeView)接通到 shiftWeek(by:),selectedDate 移 7 天,
    /// 跨月时同步 visibleMonthAnchor,保证下拉展开月网格看到新周所在月。
    /// 与月网格翻月手势语义/阈值对齐,复用同一套 SimultaneousDragGesture 基础设施。
    let onShiftWeek: (Int) -> Void

    /// 本周的 7 天(周一起始)。委托给 HomeCalendarState.weekDays 静态方法,单一来源。
    private var weekDays: [Date] {
        HomeCalendarState.weekDays(for: state.selectedDate, calendar: state.calendar)
    }

    /// 本周出现过的所有**未完成**分类(含昨天/前天等本周内任意一天的未完成项)。
    /// 委托给 HomeCalendarState.categoriesInWeek。与圆点行口径完全一致:
    /// 圆点行按天显示当天未完成类型的色,图例展示本周所有未完成类型,两者同步增减。
    private var weekCategories: [TodoCategory] {
        state.categoriesInWeek(of: state.selectedDate)
    }

    var body: some View {
        VStack(spacing: HomeLayoutMetrics.weekStripSectionSpacing) {
            // 7 天
            HStack(spacing: HomeLayoutMetrics.weekStripDaySpacing) {
                ForEach(weekDays, id: \.self) { day in
                    dayCell(day)
                }
            }

            // 图例:本周出现过的所有分类。点其他周/切 backlog 会跟着变。
            // FlowLayout 换行 + 居中:5+ 项时自动换到第二行,每行在容器宽度内水平居中。
            // 字体用 `.system` 而非 WarmFont.caption:后者底层是 Avenir Next(纯拉丁),
            // 中文回落到 PingFang SC 后视觉偏小;.system 在中英混排下 cap-height 对齐、视觉一致。
            if !weekCategories.isEmpty {
                FlowLayout(
                    horizontalSpacing: HomeLayoutMetrics.legendRowSpacing,
                    verticalSpacing: HomeLayoutMetrics.legendRowVerticalSpacing,
                    alignment: .center
                ) {
                    ForEach(weekCategories, id: \.self) { cat in
                        HStack(spacing: HomeLayoutMetrics.legendItemSpacing) {
                            Circle()
                                .fill(WarmTheme.color(for: cat))
                                .frame(width: HomeLayoutMetrics.legendDotDiameter,
                                       height: HomeLayoutMetrics.legendDotDiameter)
                            Text(cat.displayName)
                                .font(.system(size: HomeLayoutMetrics.legendFontSize, weight: .regular))
                                .foregroundColor(WarmTheme.textMuted)
                        }
                        .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // "展开整月"按钮已删除:可见入口由下拉手势承担,首次由 ExpandMonthHintView 引导。
            // onExpand 保留作为 VoiceOver 兜底入口(accessibilityAction)——盲人用户无法看到引导动画,
            // 仍需一个语义化动作触发展开。
        }
        .padding(.top, HomeLayoutMetrics.weekStripPaddingTop)
        .padding(.bottom, HomeLayoutMetrics.weekStripPaddingBottom)
        .accessibilityAction(named: String(localized: "a11y.action.expand_month")) {
            onExpand()
        }
        .accessibilityHint(String(localized: "a11y.week_strip.hint"))
        // 这里刻意不加 .accessibilityElement(children: .contain)(首页其余容器的做法,见 VoiceTodoApp
        // HomeRootView 处)。周条一旦自成 a11y 容器,MonthHomeView 下发的「上一周/下一周」就会截在
        // 这个无 label 的容器上(VoiceOver 聚焦不到),日期按钮与图例随之丢掉切周动作。周条自己的
        // 「展开整月」和提示写在 .contain 之前,照旧下发给子元素,不受影响。代价是 WeekStripCard 这个
        // identifier 仍落在 7 个日期按钮和图例文字上(它们没有自己的 identifier,没有东西被盖)。
        // 实测记录见 docs/home-a11y-identifier-results.md。
        .accessibilityIdentifier("WeekStripCard")
        // 测量周条实际高度上报父容器。放在所有修饰符最外层,
        // 测的是经过上下 padding 后的最终渲染高度(周条已无卡片底/描边),
        // 与父容器 .frame(height:).clipped() 看到的尺寸一致。
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: WeekStripHeightKey.self, value: proxy.size.height)
            }
        )
        // 左右滑切周:仅在折叠态(WeekStripCard 可见)时此卡片接收命中,
        // 展开态下网格 allowsHitTesting(true) 独占交互,本手势不参与。
        // 水平主导 + 阈值门控,与月网格翻月手势(HomeMonthHeaderView 顶层)同款实现。
        // 垂直方向交给 monthHomeView 外层折叠手势(direction=.vertical,方向互斥不会同时激活)。
        // 阈值复用 periodDragThreshold/periodSwipeThreshold:与翻月一致的跟手阈值与触发距离,
        // 让用户在月历展开态和折叠态下做"水平滑动切换时间区间"的体验连贯。
        .gesture(
            SimultaneousDragGesture(minimumDistance: HomeLayoutMetrics.periodDragThreshold) { drag in
                let vertical = abs(drag.translation.height)
                let horizontal = abs(drag.translation.width)
                guard horizontal > vertical,
                      horizontal > HomeLayoutMetrics.periodSwipeThreshold else { return }
                onShiftWeek(drag.translation.width < 0 ? 1 : -1)
            }
        )
    }

    private func dayCell(_ day: Date) -> some View {
        let dayState = state.dayState(for: day)
        let dayKey = TodoOccurrenceData.dayKey(for: day, calendar: state.calendar)
        let occurrences = state.occurrencesByDay[dayKey] ?? []
        return Button {
            onSelectDay(day)
        } label: {
            VStack(spacing: HomeLayoutMetrics.weekStripCellSpacing) {
                Text(state.weekdayTitle(for: day))
                    .font(WarmFont.caption(9))
                    .foregroundColor(dayState.isToday ? WarmTheme.primary : WarmTheme.textMuted)
                    .fixedSize()

                ZStack {
                    if dayState.isSelected {
                        Circle().fill(WarmTheme.primary)
                    } else if dayState.isToday {
                        Circle().fill(WarmTheme.primary.opacity(0.18))
                    }
                    Text(verbatim: "\(dayState.dayNumber)")
                        .font(WarmFont.mono(15))
                        .foregroundColor(
                            dayState.isSelected ? .white :
                            (dayState.isToday ? WarmTheme.primaryDark : WarmTheme.textPrimary)
                        )
                        .fixedSize()
                }
                .frame(width: HomeLayoutMetrics.weekStripCircleDiameter,
                       height: HomeLayoutMetrics.weekStripCircleDiameter)

                // 圆点:按"类型"去重,不是按每条待办。当天有哪几种未完成类型,就画哪几个对应颜色的点。
                // 同类型多条未完成只画一个点(丢失"同类型任务密度"信息,换取与图例口径一致)。
                // 顺序按 TodoCategory.allCases 固定排序,与图例一致——避免不同天同色点位置跳动。
                // FlowLayout 自适应换行:7 种类型全有时自动排成两行(一行约容 6 个点)。
                // 固定两行高度(weekStripDotsAreaHeight)锁死,即使当天只有 1 个点也留两行空间,
                // 避免完成/取消时 cell 高度抖动导致 HStack 内 7 天垂直对齐错位。
                let uncompletedCategories: [TodoCategory] = TodoCategory.allCases.filter { cat in
                    occurrences.contains { $0.todo.category == cat && !$0.isCompleted }
                }
                FlowLayout(
                    horizontalSpacing: HomeLayoutMetrics.weekStripDotSpacing,
                    verticalSpacing: HomeLayoutMetrics.weekStripDotSpacing,
                    alignment: .center
                ) {
                    ForEach(uncompletedCategories, id: \.self) { cat in
                        Circle()
                            .fill(WarmTheme.color(for: cat)
                                .opacity(WarmTheme.activeEventOpacity))
                            .frame(width: HomeLayoutMetrics.weekStripDotDiameter,
                                   height: HomeLayoutMetrics.weekStripDotDiameter)
                    }
                }
                // 双层防御竖排回归 —— FlowLayout 内部已对 < 1pt / nil 宽度 proposal 做兜底
                // (sizeThatFits 把 < 1pt 视为 .infinity;placeSubviews 检测 cache 与 bounds
                // 不一致时重算),不需要外层撑宽。此处 .frame(maxWidth: .infinity) 仍保留
                // 作为冗余:SwiftUI Layout 协议在不同 iOS 版本下 cache 复用行为不稳定,
                // 任何一层失效时另一层兜底,避免再次回归(commit 6a3564b 单层修法已回归过)。
                .frame(height: HomeLayoutMetrics.weekStripDotsAreaHeight)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

/// VoiceOver 文案构造：把日历单元格的状态翻译成完整一句话。
/// 月视图单元格视觉信息（数字、点、底色）对低视力/盲人用户没用，必须用文字补全。
/// 顺序遵循可达性惯例：身份（日期）在前，状态（非当月/今天/待办数）在后。
/// 使用 app 当前本地化语言 + gregorian 日历格式化日期，避免系统区域语言与 app 文案混读。
