import SwiftUI

/// 月历网格单格:数字 + N 条纯色 Capsule 事件概览 + `+N`。
/// N 由 `HomeMonthHeaderView` 的注水法分配器决定,上限跟着每行物理高度动态反推
/// (4 周的月每行 ~150pt → cap ~8,6 周的月每行 ~100pt → cap ~5),硬上限 15 防极端。
/// 默认 3 仅供预览/测试使用。
/// 分配器按「未完成 / 全部」两层需求分高度:未完成的先显示,已完成的吃剩余空间(2026-11)。
/// `+N`(N = 未显示的未完成数)单独放在日数字那一行的右侧,不挂在事件条尾部——
/// 原先拼在最后一条标题后面,标题一长就被省略号吞掉(用户 2026-11-23 反馈)。
/// 契约:
/// - 整格都是点击热区(点击 → `onSelect(date)`)
/// - 拖拽 drop:从 Unscheduled 拖任务到格子 → `onDropTodo(id)`
/// - accessibilityLabel 朗读完整状态(视觉信息翻译成文字,含可见事件 title,数量由分配器决定)
///
/// 数据来源:`dayState.occurrences` 已按天分组,`todo.category` 给配色。
///
/// 事件条快捷操作(2026-12,用户反馈「月历上想把没做完的任务挪到今天,只能点进详情改日期」):
/// - 长按事件条弹菜单:移到今天 / 移到明天 / 选日期… / 标记完成 / 不做了(已完成的只给「取消完成」)
/// - 按住事件条拖到另一天:落点格子走既有的 `onDropTodo`
/// 两者都由 `barActions` 开启;nil 时事件条只能点开详情(与改动前一致)。
struct HomeMonthGridButton: View {
    /// 提取为静态:避免 body 内每格每条事件都重建 Calendar.current(月视图 42 格 × N 事件/帧)。
    /// 用 .current 而非 gregorian 是为了尊重用户时区(小时标签应匹配本地时间)。
    private static let calendar = Calendar.current

    let dayState: HomeCalendarDayState
    let onSelect: (Date) -> Void
    var onDropTodo: ((UUID) -> Void)? = nil
    var rowHeight: CGFloat = WarmSpacing.xxxl
    /// 由注水法分配器决定:动态 cap 跟着每行物理高度反推(4 周的月 cap 大,6 周的月 cap 小)。
    /// 默认 3 用于预览。调用方(HomeMonthHeaderView)传入的值由 `HomeLayoutMetrics.allocateRowHeights`
    /// 保证不超过 `gridMaxBarsPerCellHardLimit`(=15,防极端)。调用方在传入前必须自行夹紧——
    /// SwiftUI View struct 的 init 不触发 didSet,Swift memberwise init 也不夹紧,
    /// 因此 clamping 责任在调用方(单一来源:HomeMonthHeaderView.dayCell)。
    /// 分配器按两层需求分高度(未完成先、已完成后),所以前 maxVisibleEvents 条里
    /// 已完成的可能还没轮到——这正是预期行为:空间不够时先缩已完成的。
    /// 为 0 时事件条全不显示,但 `+N` 仍显示(2026-11)。
    var maxVisibleEvents: Int = 3

    /// 点击单条事件条 → 打开该 todo 详情。nil = 事件条不可点,整格点击仍走 onSelect。
    /// 与 WarmTodoCard.contextMenu 同策略(WarmTodoCard.swift:334-336):
    /// 调用方不注入 callback 时不挂 Button,避免空 action 的 Button 吞掉整格 tap。
    var onOpenTodo: ((TodoItemData) -> Void)? = nil

    /// 事件条长按菜单与拖动的回调。nil = 不挂菜单、事件条不可拖(仅当 onOpenTodo 也非 nil 时生效,
    /// 因为菜单与拖动挂在事件条的 Button 上)。
    var barActions: MonthGridBarActions? = nil

    @State private var isDropTargeted = false

    private var dayNumberColor: Color {
        // v2 配色稿:「今天」橙胶囊(primary.opacity(0.15) + primaryDark 字)完全舍弃,
        // 与「选中」视觉合并——两者都是实色品牌橙底 + 白字(对齐 HTML/spec 56 行)。
        // 这是 Apple Calendar 风格:今日默认被选中,两个状态视觉一致。
        // 如未来需要「今天非选中」用圆环等额外标记区分,需要新一次设计决策。
        isHighlighted ? .white :
        (dayState.isCurrentMonth ? WarmTheme.textPrimary : WarmTheme.textMuted)
    }

    /// 今日或选中态都需要实色品牌橙底 + 白字高亮(v2 配色稿:今日胶囊舍弃,与选中合并)。
    private var isHighlighted: Bool {
        dayState.isSelected || dayState.isToday
    }

    var body: some View {
        let (visible, overflow) = Self.slice(dayState.occurrences, maxVisibleEvents: maxVisibleEvents)
        let voiceOverText = gridAccessibilityLabel(from: visible, overflow: overflow)
        return Button {
            onSelect(dayState.date)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                dayNumberView(overflow: overflow)
                ForEach(Array(visible.enumerated()), id: \.element.id) { idx, occurrence in
                    eventBarRow(occurrence, idx: idx)
                }
                Spacer(minLength: 0)
            }
            .padding(2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: rowHeight, alignment: .top)
            .opacity(dayState.isCurrentMonth ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverText)
        .accessibilityHint(String(localized: "a11y.day.hint"))
        // 事件条是嵌套 Button,被 accessibilityElement(children: .ignore) 从 AX 树里吞掉,
        // VoiceOver / Switch Control 无法直达。用 custom action 补一条等价路径:
        // 每条可见事件一个「打开 <标题>」动作(与视觉可见条一一对应;
        // overflow 的 N 条视觉上也点不到,a11y 保持同口径,不额外暴露)。
        .accessibilityActions {
            if let onOpenTodo {
                ForEach(visible, id: \.id) { occurrence in
                    Button(String(format: String(localized: "a11y.day.open_todo"), occurrence.todo.title)) {
                        onOpenTodo(occurrence.todo)
                    }
                }
            }
            // 长按菜单挂在事件条上,被 children: .ignore 吞掉;「移到今天」是这次要解决的主操作,
            // 给 VoiceOver 补一条等价动作(其余菜单项在详情页里都能做)。
            if let barActions, !dayState.isToday {
                ForEach(visible.filter(Self.canMove), id: \.id) { occurrence in
                    Button(String(format: String(localized: "a11y.day.move_to_today"), occurrence.todo.title)) {
                        barActions.moveToToday(occurrence.todo.id)
                    }
                }
            }
        }
        .accessibilityAddTraits(dayState.isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("MonthGridCell_\(dayState.date.formatted(.dateTime.year().month().day()))")
        .dropDestination(for: String.self) { items, _ in
            // 跨月补齐日(isCurrentMonth=false)视觉上被 opacity 0.5 弱化,
            // 用户不会预期它可接收拖放;同时任务被排到"可见但非当月"的格子会误导。
            // 这里直接拒绝 drop,让系统把拖拽事件回退给下层视图。
            guard dayState.isCurrentMonth,
                  let callback = onDropTodo,
                  let idString = items.first,
                  let id = UUID(uuidString: idString) else { return false }
            callback(id)
            return true
        } isTargeted: { targeted in
            // 跨月格不显示 drop 高亮:与 dropDestination 的 accept 逻辑一致,
            // 避免视觉暗示"可放"但实际被拒绝。
            isDropTargeted = targeted && dayState.isCurrentMonth
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(WarmTheme.primary, lineWidth: 2)
            }
        }
        .animation(WarmAnimation.springFast, value: isDropTargeted)
    }

    // MARK: - Subviews

    /// 日数字行。`overflow` = 未显示的未完成数(nil / 0 = 不显示「+N」)。
    ///
    /// 三段式布局(2026-11-26,docs/month-grid-plus-n-gap-task.md):左占位 / 日数字 / 右段
    /// —— 左右两段等宽(`maxWidth: .infinity` 平分剩余宽度),日数字因此保持格子水平居中、
    /// 与上方星期标题对齐,不因有无「+N」而左右移动。「+N」只住在右段,靠格子右缘
    /// (与下方事件条右缘对齐),与胶囊之间保底 `gridOverflowMinGap`;位数多到右段放不下时
    /// **缩字号**(minimumScaleFactor 0.6)保证间隙、不截断 —— 「+N」的数字没有上限
    /// (当天所有未显示的未完成数,今天格还会注入「稍后」「待定日期」任务),三位数必须能显示。
    /// 旧实现(居中 Text + trailing overlay)里「+N」与胶囊只隔 ~0.3pt,扫一眼像「24+14」。
    /// 行高用 fixedSize(vertical) 锁在内容高度 —— 见函数末尾注释(2026-11-26)。
    /// RTL:HStack 自动镜像,「+N」翻到左段,行为对称。
    private func dayNumberView(overflow: Int?) -> some View {
        HStack(spacing: 0) {
            // 左半边占位:与右半边等宽,把日数字顶回格子正中。
            Color.clear
                .frame(maxWidth: .infinity)

            // 日数字(2026-11-26 起从「居中 Text + trailing overlay」改驻三段式中段)。
            // 选中/今日加胶囊背景:实色 primary + 白字(v2 配色稿:今日与选中合并)。
            // 不加背景时白字会消失在页面背景上(纯留白方案格子无独立白底)。
            Text(verbatim: "\(dayState.dayNumber)")
                .font(WarmFont.mono(11))
                .foregroundColor(dayNumberColor)
                .padding(.horizontal, isHighlighted ? 4 : 0)
                .background(
                    Capsule().fill(isHighlighted ? WarmTheme.primary : Color.clear)
                )
                .fixedSize()

            // 右半段:「+N」只能用这段的宽度(与左半段等宽),与胶囊保底最小间隙;
            // 放不下时缩字号,不截断。.trailing 对齐右缘 —— 与下方事件条右缘(格子
            // padding 2pt)对齐;RTL 下 HStack 镜像后自然翻到左侧,行为对称。
            // 注意:「+N」不能加 .fixedSize() —— 否则 minimumScaleFactor 不生效、
            // 会溢出压到胶囊。
            ZStack(alignment: .trailing) {
                Color.clear
                if let overflow, overflow > 0 {
                    Text(verbatim: "+\(overflow)")
                        .font(WarmFont.mono(8))
                        .foregroundColor(WarmTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.leading, HomeLayoutMetrics.gridOverflowMinGap)
                }
            }
            .frame(maxWidth: .infinity)
        }
        // 高度锁(2026-11-26):两段 Color.clear 只约束了宽度,高度仍是贪婪的 ——
        // 会把这一行撑到格内剩余的全部高度,再被 HStack 默认 .center 竖直居中,
        // 空格子(无事件条)里日数字会漂到格子中部、与同行其他格子错位(实测漂 ~103pt)。
        // fixedSize(vertical: true) 把行高锁回内容高度(≈ mono(11) 行高,gridCellChrome
        // 语义不变);horizontal: false 保持宽度照常接受建议值,三段平分不受影响。
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 事件条的交互包装。onOpenTodo == nil 时返回裸 eventBar——
    /// 空 action 的 Button 会吞掉 tap,让整格 onSelect 在事件条区域失效。
    /// 与 WarmTodoCard 的嵌套 Button 先例同构(WarmTodoCard.swift:330 注释记录了
    /// 「SwiftUI 把 tap 派发给最内层 Button」+「必须用 Button 不能用 onTapGesture,
    /// iOS 26 FB18199844:顶层 onTapGesture 吞 List swipeActions 删除按钮」两条结论)。
    ///
    /// 命中区:`.contentShape(Rectangle().inset(by: 2))` 把条间死区从 2pt 拓到 6pt,
    /// 减少误触相邻条(条间距 = gridBarSpacing = 2pt,手指接触面 ~40pt 易偏移到邻条)。
    /// 仍低于 Apple HIG 44pt 最小命中区(gridBarHeight=24pt),但展开态下「选中当天」
    /// 收益本就低(下方列表不渲染),事件条打开详情的收益高得多——划得来的取舍。
    @ViewBuilder
    private func eventBarRow(_ occurrence: TodoOccurrenceData, idx: Int) -> some View {
        if let onOpenTodo {
            Button {
                HapticFeedback.light()
                onOpenTodo(occurrence.todo)
            } label: {
                eventBar(occurrence)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle().inset(by: 2))
            .accessibilityIdentifier("MonthGridBar_\(TodoOccurrenceData.dayKey(for: dayState.date, calendar: Self.calendar))_\(idx)")
            .modifier(BarQuickActions(
                occurrence: occurrence,
                actions: barActions,
                preview: { eventBar(occurrence) }
            ))
        } else {
            eventBar(occurrence)
        }
    }

    /// 能否改日期(长按「移到…/选日期」、VoiceOver「移到今天」):未完成、非重复任务。
    /// - 重复任务:dueDate 是整个系列的锚点,挪它等于挪整串,不是用户想要的「这一次挪到今天」。
    /// - 已完成:挪日期没有意义,菜单只给「取消完成」。
    /// 跨天事件可以挪:整段平移、跨度不变(由 HomeView 的写库函数保证)。
    static func canMove(_ occurrence: TodoOccurrenceData) -> Bool {
        !occurrence.isCompleted && !occurrence.isRecurring
    }

    /// 能否拖动:在 `canMove` 基础上只允许从跨天事件的**第一天**拖起——
    /// 拖放落点表示「新的开始日」,从中间某天拖起时落点含义说不清。
    static func canDrag(_ occurrence: TodoOccurrenceData) -> Bool {
        canMove(occurrence) && occurrence.isSpanStart
    }

    /// 单条事件文字条:浅色分类背景 + 深色文字 + 可选时间前缀。
    /// 高度固定 24pt,允许标题显示两行。「+N」2026-11 起移到日数字行,不再嵌入最后一条尾部。
    /// 已完成态:**中性灰底 + 灰字 + 删除线**(v2 配色稿 calendar-color-spec.md 第 5 条)。
    /// 推翻了旧设计「失去填充 Color.clear + textMuted」——旧版依赖形态对比(实心 vs 空)
    /// 在小尺寸 9pt 下不够稳健;新版用「明确但低饱和」的灰底,让已完成成为整屏最不显眼一档。
    /// 中性灰脱钩分类色相,传达"已完成属于哪类在复盘场景下价值低"。
    /// 满足 WCAG 1.4.1「不能仅用颜色传达信息」:删除线对红绿色盲用户依然有效。
    ///
    /// 字体策略:hour / 标题两段都固定字号不响应 Dynamic Type——月历格事件条是"预览类 UI"(用户点开看详情),
    /// 不是主读内容;固定字号让字号缩放不再影响布局判定,与 Apple Calendar 日期数字一致。
    /// 取舍:违反 iOS HIG「内容应跟随 Dynamic Type」建议。
    /// - 标题段用 `.system(size: 9, weight: .regular)`(非 `WarmFont.captionFixed`):
    ///   `.custom("Avenir Next", size:)` 在中英混排下宽度测量偏大,导致提前 "…" 截断;
    ///   `.system` 用 CoreText 系统字体测量,中英混排宽度判定更准。详见函数内注释。
    /// - hour 段用 `WarmFont.mono(8)`(`.system(.monospaced)`),无测量问题。
    ///
    /// **布局**:可选的 hour 前缀 / 必有的标题通过 `Text` 插值合并,保留每段的字体。
    /// 月历单列只有约 52pt,单行省略号本身会再占近一个中文字的宽度;
    /// 两行布局能在不缩小 9pt 字号的前提下完整显示常见标题。
    /// 字段间间距由 hour 段尾随空格提供。
    private func eventBar(_ occurrence: TodoOccurrenceData) -> some View {
        // v2 配色:背景 + 文字色用独立 hex,不再由主色 opacity 派生。
        // 见 WarmTheme.monthGridBackground / monthGridText 注释。
        let categoryBg = WarmTheme.monthGridBackground(for: occurrence.todo.category)
        let categoryTx = WarmTheme.monthGridText(for: occurrence.todo.category)
        // 已完成:中性灰底 + 灰字 + 删除线(spec 第 5 条)。
        let bg = occurrence.isCompleted ? WarmTheme.monthGridDoneBackground : categoryBg
        let tx = occurrence.isCompleted ? WarmTheme.monthGridDoneText : categoryTx

        // hour 前缀:完整 "HH:mm" 钟点(9:45 → "09:45"),与 WarmTodoCard 列表卡片的
        // 内联钟点串(inlineTimeText,同为 HH:mm)同格式——同一待办在月格与列表里
        // 显示一致。原实现只显示两位小时("09"),用户 2026-09-19 反馈希望看到正式时间。
        // 字重 semibold:对齐 HTML 参考稿 chips 的时间 <b>(600)——时间比任务名
        // (9pt regular)重一档,8pt 等宽小字更耐读、可扫读;等宽字体各字重 advance
        // 宽度一致,不占任务名宽度。N/M 标记保持默认 medium 不加粗。
        // 颜色策略:
        // - 未完成:沿用 tx(分类深字)但 opacity 0.62(spec 第 42 行)——任务名是主信息,时间是次要信息。
        // - 已完成:不叠 opacity。已完成态 tx 已经是中性灰 #B4BCC7,再叠 0.62 会让 hour 几乎不可见
        //   (灰色文字+灰色背景+删除线 + 6 折透明度 = 对比度过低)。spec 第 42 行的 opacity 分级
        //   明确针对「分类色文字」场景,已完成态文字全部统一为 #B4BCC7 已经够弱,无需再分级。
        // Text+Text 拼接时段内 foregroundColor 优先,外层 combined.foregroundColor(tx) 不会覆盖。
        let hourOpacity: Double = occurrence.isCompleted ? 1.0 : WarmTheme.monthGridHourOpacity
        // 跨天事件:起始日保留钟点前缀;非起始日改用"N/M "纯数字标记
        // (避开 RTL 方向符号,M9 把"第 N/M 天"包装文案加进 Localizable.xcstrings)。
        let hourText: Text
        if occurrence.isSpanStart {
            if occurrence.todo.hasDueTime, let dueDate = occurrence.todo.dueDate {
                let hour = Self.calendar.component(.hour, from: dueDate)
                let minute = Self.calendar.component(.minute, from: dueDate)
                hourText = Text(verbatim: String(format: "%02d:%02d ", hour, minute))
                    .font(WarmFont.mono(8, weight: .semibold))
                    .foregroundColor(tx.opacity(hourOpacity))
            } else {
                hourText = Text("")
            }
        } else {
            hourText = Text(verbatim: "\(occurrence.spanIndex + 1)/\(occurrence.spanCount) ")
                .font(WarmFont.mono(8))
                .foregroundColor(tx.opacity(hourOpacity))
        }
        let titleText = Text(verbatim: occurrence.todo.title)
            // 用 .system 而非 WarmFont.captionFixed(.custom("Avenir Next", size:)):
            // SwiftUI 对 .custom 字体的宽度测量在中英混排下精度差。
            .font(.system(size: 9, weight: .regular))

        // 删除线 color 与已完成文字色同色系但略深一档(spec 第 49 行),避免"灰文字 + 异色线"。
        // Text + Text 拼接(不是 LocalizedStringKey 插值):各段分别带各自的字体/样式,
        // + 运算符返回 Text 同时保留分段样式;若用 Text("\(t1)\(t2)") 会走本地化系统,
        // 在伪本地化/多语言下产生破损输出(参见 Localizable.xcstrings 历史垃圾 key %@%@%@)。
        let combined = (hourText + titleText)
            .strikethrough(occurrence.isCompleted, color: WarmTheme.monthGridDoneStrikethrough)

        return combined
            .foregroundColor(tx)
            .lineLimit(2)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 1)
            .frame(height: HomeLayoutMetrics.gridBarHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 3).fill(bg))
    }

    // MARK: - Data slicing

    /// 切片 + 排序:4 级规则(对齐 HTML 参考稿 sortT)。
    /// 1. 未完成 → 已完成
    /// 2. 有钟点的按 dueDate 升序(09:00 在 14:00 前)
    /// 3. 无钟点的排所有有钟点的之后
    /// 4. 同组(都无钟点 / 同一钟点)按 sortOrder 保持用户手动顺序
    /// - overflow 只算"未完成且未渲染"的数量——避免把已完成历史任务计入 +N 误导用户
    ///   以为"还有 N 项待办"。已完成事件的信息通过 visible 补齐已传达"过去有任务完成"。
    /// 2026-11 抽成 static 纯函数(可测):输入 occurrences + maxVisibleEvents,输出 visible + overflow。
    /// body 直接调用,排序规则不变。
    /// - maxVisibleEvents <= 0:事件条全不显示,但未完成数照常作为 overflow 返回。
    ///   「+N」在日数字行、不依赖事件条,所以预算再紧也看得到"还有几件"
    ///   (原先这时 overflow 返回 nil,格子里什么都不显示)。
    /// - Returns: (visible 切片, overflow 数。overflow=nil 或 0 表示无未完成溢出)
    static func slice(
        _ occurrences: [TodoOccurrenceData],
        maxVisibleEvents: Int
    ) -> (visible: [TodoOccurrenceData], overflow: Int?) {
        // 单次 reduce 同时算 total 和 uncompletedCount,避免对 occurrences 两次全扫描。
        let (total, uncompletedCount) = occurrences.reduce(into: (0, 0)) { acc, occ in
            acc.0 += 1
            if !occ.isCompleted { acc.1 += 1 }
        }
        guard maxVisibleEvents > 0 else {
            return ([], uncompletedCount > 0 ? uncompletedCount : nil)
        }

        let pool = occurrences.sorted { (lhs: TodoOccurrenceData, rhs: TodoOccurrenceData) -> Bool in
            // Rule 1: 未完成排前
            if lhs.isCompleted != rhs.isCompleted {
                return !lhs.isCompleted
            }
            let lhsHasTime = lhs.todo.hasDueTime && lhs.todo.dueDate != nil
            let rhsHasTime = rhs.todo.hasDueTime && rhs.todo.dueDate != nil
            // Rule 2: 都有钟点 → 按时间升序
            if lhsHasTime && rhsHasTime, let l = lhs.todo.dueDate, let r = rhs.todo.dueDate {
                return l < r
            }
            // Rule 3: 有钟点排无钟点前
            if lhsHasTime != rhsHasTime {
                return lhsHasTime
            }
            // Rule 4: 同组按 sortOrder;再 tiebreak 用 id(TodoOccurrenceData.id 是 String)
            // 保证全序,避免 Swift sorted 不稳定导致同 sortOrder 任务在每次重算时顺序跳动。
            if lhs.todo.sortOrder != rhs.todo.sortOrder {
                return lhs.todo.sortOrder < rhs.todo.sortOrder
            }
            return lhs.id < rhs.id
        }

        if total <= maxVisibleEvents {
            return (pool, nil)
        }
        // 直接取前 maxVisibleEvents 条(格内排序未完成在前,所以先被截掉的必是已完成或靠后的未完成)。
        let visible = Array(pool.prefix(maxVisibleEvents))
        let uncompletedRendered = visible.filter { !$0.isCompleted }.count
        let overflow = uncompletedCount - uncompletedRendered
        return (visible, max(0, overflow))
    }

    private func gridAccessibilityLabel(from visible: [TodoOccurrenceData], overflow: Int?) -> String {
        let base = VoiceOverLabel.build(for: dayState)
        var result = base
        // VoiceOver 补读溢出数:视觉上 +N 在日数字行(2026-11 起不再嵌在事件条尾部),
        // 但 accessibilityElement(.ignore) 把子视图吞掉,VoiceOver 用户听不到 "+5"。
        // 这里把溢出数显式拼进 label,让盲人用户知道"除了念出的这几项,还有 N 项未完成"。
        // visible 为空(预算连一条事件条都放不下)时也要读:这时格子里唯一的信息就是 +N。
        let titles = visible.map { $0.todo.title }
        if !titles.isEmpty {
            result += String(localized: "a11y.day.separator") + titles.joined(separator: String(localized: "a11y.day.separator"))
        }
        if let overflow, overflow > 0 {
            result += String(localized: "a11y.day.separator") + String(format: String(localized: "a11y.day.overflow"), overflow)
        }
        return result
    }
}

// MARK: - 事件条快捷操作(2026-12)

/// 月历事件条快捷操作的回调集合。由 HomeView 注入,经 HomeMonthHeaderView 透传到每个格子。
struct MonthGridBarActions {
    /// 语义今天的自然日 0 点(HomeView.semanticToday)。菜单据此隐藏「挪到原来那天」的无效项。
    let today: Date
    let moveToToday: (UUID) -> Void
    /// 移到**真实明天**(today + 1),不是「格子那天 + 1」:月历上没有「当前在看哪一天」的列表语境,
    /// 长按任务条挪到明天,用户想的是日历上的明天。
    let moveToTomorrow: (UUID) -> Void
    /// 打开选日期面板(HomeView 弹 sheet,选完走与拖动相同的写库函数)。
    let pickDate: (TodoItemData) -> Void
    let toggleComplete: (TodoOccurrenceData) -> Void
    /// 「不做了」:划掉(写 abandonedAt,数据保留、可撤销),与复盘卡片的「不做了」同一个写库口径。
    /// nil = 不显示(HomeView 没注入复盘 store 时)。
    let abandon: ((UUID) -> Void)?
}

/// 事件条的长按菜单 + 拖动。两者都按条件挂载,拆成 modifier 免得 eventBarRow 分支太深。
///
/// 长按菜单与 `.draggable` 挂在同一个视图上:按住不动 → 弹菜单;按住后移动 → 菜单收起、开始拖动。
/// 与 UnscheduledDrawer 卡片同一套(UnscheduledDrawer.swift:231-246 注释)。
/// 拖动开始后由系统的拖放会话接管触摸,不会再触发网格的上下收起 / 左右翻月手势(需真机确认手感)。
private struct BarQuickActions<Preview: View>: ViewModifier {
    let occurrence: TodoOccurrenceData
    let actions: MonthGridBarActions?
    @ViewBuilder let preview: () -> Preview

    private static var calendar: Calendar { Calendar.current }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let actions {
            if HomeMonthGridButton.canDrag(occurrence) {
                content
                    .contextMenu { menu(actions) }
                    .draggable(occurrence.todo.id.uuidString) {
                        // 拖动预览:事件条本身,宽度给到一列左右,避免按 maxWidth 撑开。
                        preview()
                            .frame(width: 72)
                    }
            } else {
                content
                    .contextMenu { menu(actions) }
            }
        } else {
            content
        }
    }

    /// 任务当前 dueDate 是否已在 `day` 那天。无日期(「稍后」「待定日期」注入到今天格的任务)= false,
    /// 这类任务挪到今天 / 明天都是有效操作(给它定下日期)。
    private func isDue(on day: Date) -> Bool {
        guard let due = occurrence.todo.dueDate else { return false }
        return Self.calendar.isDate(due, inSameDayAs: day)
    }

    @ViewBuilder
    private func menu(_ actions: MonthGridBarActions) -> some View {
        if occurrence.isCompleted {
            Button {
                actions.toggleComplete(occurrence)
            } label: {
                Label(String(localized: "card.menu.uncomplete"), systemImage: "arrow.uturn.backward.circle")
            }
        } else {
            if HomeMonthGridButton.canMove(occurrence) {
                let tomorrow = Self.calendar.date(byAdding: .day, value: 1, to: actions.today) ?? actions.today
                if !isDue(on: actions.today) {
                    Button {
                        actions.moveToToday(occurrence.todo.id)
                    } label: {
                        Label(String(localized: "card.menu.move_to_today"), systemImage: "sun.max")
                    }
                }
                if !isDue(on: tomorrow) {
                    Button {
                        actions.moveToTomorrow(occurrence.todo.id)
                    } label: {
                        Label(String(localized: "card.menu.move_to_tomorrow"), systemImage: "calendar.badge.plus")
                    }
                }
                Button {
                    actions.pickDate(occurrence.todo)
                } label: {
                    Label(String(localized: "card.menu.pick_date"), systemImage: "calendar")
                }
            }
            Button {
                actions.toggleComplete(occurrence)
            } label: {
                Label(String(localized: "card.menu.complete"), systemImage: "checkmark.circle")
            }
            // 「不做了」和「移到今天」一样一步可达(用户 2026-12 拍板):过期任务的出口
            // 不只是「再挪一次」,放下也是正当选择。重复任务不给:划掉会划掉整个系列。
            if let abandon = actions.abandon, !occurrence.isRecurring {
                Button(role: .destructive) {
                    abandon(occurrence.todo.id)
                } label: {
                    Label(String(localized: "review.flow.triage.action.drop"), systemImage: "xmark.circle")
                }
            }
        }
    }
}

// MARK: - 选日期面板(2026-12)

/// 月历事件条长按「选日期…」弹出的面板。只选日期,钟点由调用方保留原值。
/// 版式沿用 PendingDateTodoRow 的选日期 popover(标题 + graphical DatePicker + 完成),
/// 改成 sheet 是因为月历格子太窄,popover 箭头会指向一条 24pt 的小条、在 iPhone 上也会退化成 sheet。
/// 「完成」按钮不用品牌色:品牌色只留给今日圆和麦克风。
/// 内容包在 ScrollView 里:大字号下超出 520pt 也能滚动看全,不截断。
struct MonthGridDatePickerSheet: View {
    let onPick: (Date) -> Void
    @State private var pickedDate: Date

    init(initialDate: Date, onPick: @escaping (Date) -> Void) {
        self.onPick = onPick
        _pickedDate = State(initialValue: initialDate)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: WarmSpacing.sm) {
                Text(String(localized: "home.popover.date_title"))
                    .font(WarmFont.headline(14))
                    .foregroundColor(WarmTheme.textPrimary)
                DatePicker(
                    String(localized: "home.popover.date_picker"),
                    selection: $pickedDate,
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .accessibilityIdentifier("MonthGridDatePicker")

                Button {
                    onPick(Calendar.current.startOfDay(for: pickedDate))
                } label: {
                    Text(String(localized: "home.popover.done"))
                        .font(WarmFont.headline(14))
                        .foregroundColor(WarmTheme.background)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, WarmSpacing.xs)
                        .background(
                            RoundedRectangle(cornerRadius: WarmRadius.chip)
                                .fill(WarmTheme.textPrimary)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("MonthGridDatePickerDone")
            }
            .padding(WarmSpacing.md)
        }
    }
}
