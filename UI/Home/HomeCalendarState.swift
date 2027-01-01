import Foundation
import SwiftUI

struct HomeCalendarDayState {
    let date: Date
    /// 格子上显示的日数字。由 HomeCalendarState 用注入的 calendar 计算，
    /// 避免视图层用 Calendar.current 与状态层日历不一致的隐患。
    let dayNumber: Int
    let occurrences: [TodoOccurrenceData]
    let isSelected: Bool
    let isToday: Bool
    let isCurrentMonth: Bool
}

struct HomeCalendarState {
    let selectedDate: Date
    let visibleMonthAnchor: Date
    /// 当前模式下要渲染的日期：整月网格（42 天）。
    let visibleDays: [Date]
    let weekHeaderDays: [Date]
    let occurrencesByDay: [String: [TodoOccurrenceData]]
    /// 「未定时间」组:`.parsed` outcome + `dueDate==nil` + `recurrenceRule==nil`
    /// + 没有任何时间信号(timeBucket==nil && dueHint 为空)。
    /// 完全无时间信息的待排期货到这里——卡片不显示任何时间 chip,也没有「选日期」按钮。
    let unscheduledTodos: [TodoItemData]
    /// 「待定日期」组:`.parsed` outcome + `dueDate==nil` + `recurrenceRule==nil`
    /// + 有时间信号(timeBucket 或 dueHint 非空)。
    /// 卡片右侧带描边「选日期」按钮,chip 显示时段 / dueHint(如「下午」「这周末」)。
    let pendingDateTodos: [TodoItemData]
    /// 「没能识别」组:outcome != .parsed(.rawFallback 或 .unparsed) +
    /// `dueDate==nil` + `recurrenceRule==nil`。
    /// 卡片显示原文片段 + 「重新解析 / 删除」按钮(HTML line 442-458)。
    let unparsedTodos: [TodoItemData]
    /// 已完成的无安排任务(`dueDate==nil && recurrenceRule==nil && isCompleted`,
    /// 不分 outcome / 是否有时间信号)。按 completedAt 倒序——最近完成在上。
    /// 用于在底部「已完成」分区里和 occurrence 一起显示。
    /// 与三个未完成组不对称:已完成的不再细分原状态,统一进「已完成」。
    let completedUnscheduledTodos: [TodoItemData]
    let selectedOccurrences: [TodoOccurrenceData]
    let uncompletedOccurrences: [TodoOccurrenceData]
    let completedOccurrences: [TodoOccurrenceData]
    let hasTodos: Bool

    /// 状态层使用的 calendar 实例（注入时传入）。暴露给视图层
    /// 是为了确保 hour/minute 计算与 `occurrencesByDay` 的 dayKey 聚合口径一致——
    /// 若视图层自己用 `Calendar.current` 在非 gregorian locale 下会产生错位。
    let calendar: Calendar

    /// 页头大标题下方的小字说明：显示年份（大标题已有月份名）。
    static func periodCaption(anchor: Date, calendar: Calendar) -> String {
        anchor.formatted(.dateTime.year())
    }

    var selectedDateTitle: String {
        if calendar.isDateInToday(selectedDate) {
            return String(localized: "home.week.today")
        }
        if calendar.isDateInTomorrow(selectedDate) {
            return String(localized: "home.week.tomorrow")
        }
        return selectedDate.formatted(.dateTime.month().day().weekday(.wide))
    }

    /// 去掉该藏的条目(`LaterSteps.hiddenIDs`:原任务和拿出来的那一步只露一个)。
    static func removing(_ hiddenIDs: Set<UUID>, from todos: [TodoItemData]) -> [TodoItemData] {
        hiddenIDs.isEmpty ? todos : todos.filter { !hiddenIDs.contains($0.id) }
    }

    /// 有日期的行来自月历缓存而不是 `store.todos`,要一起去掉。
    static func removing(
        _ hiddenIDs: Set<UUID>,
        from occurrencesByDay: [String: [TodoOccurrenceData]]
    ) -> [String: [TodoOccurrenceData]] {
        guard !hiddenIDs.isEmpty else { return occurrencesByDay }
        return occurrencesByDay.mapValues { $0.filter { !hiddenIDs.contains($0.todo.id) } }
    }

    /// - Parameter hiddenIDs: 不显示的条目,列表和月历格子都不出现。
    static func make<Store: HomeTodoStore>(
        store: Store,
        selectedDate: Date,
        visibleMonthAnchor: Date,
        occurrencesByDay: [String: [TodoOccurrenceData]],
        completedUnscheduledByDay: [String: [TodoItemData]],
        calendar: Calendar,
        now: Date = Date(),
        deferredCompletionIDs: Set<UUID> = [],
        hiddenIDs: Set<UUID> = []
    ) -> HomeCalendarState {
        let normalizedSelectedDate = calendar.startOfDay(for: selectedDate)
        let normalizedAnchor = calendar.startOfDay(for: visibleMonthAnchor)
        let visibleDays = monthDays(for: normalizedAnchor, calendar: calendar)

        return HomeCalendarState(
            todos: Self.removing(hiddenIDs, from: store.todos),
            selectedDate: normalizedSelectedDate,
            visibleMonthAnchor: normalizedAnchor,
            visibleDays: visibleDays,
            weekHeaderDays: weekHeaderDays(referenceDate: now, calendar: calendar),
            occurrencesByDay: Self.removing(hiddenIDs, from: occurrencesByDay),
            completedUnscheduledByDay: completedUnscheduledByDay,
            calendar: calendar,
            today: calendar.startOfDay(for: now),
            deferredCompletionIDs: deferredCompletionIDs
        )
    }

    /// 测试用工厂:绕开 `HomeTodoStore` 依赖,直接用 `[TodoItemData]` 构造状态。
    /// 生产代码用 `make(store:...)`,只有 `HomeCalendarStateGroupingTests` 等单测调用本方法。
    static func makeForTests(
        todos: [TodoItemData],
        selectedDate: Date,
        visibleMonthAnchor: Date? = nil,
        occurrencesByDay: [String: [TodoOccurrenceData]] = [:],
        completedUnscheduledByDay: [String: [TodoItemData]]? = nil,
        calendar: Calendar = Calendar(identifier: .gregorian),
        now: Date = Date(),
        deferredCompletionIDs: Set<UUID> = [],
        hiddenIDs: Set<UUID> = []
    ) -> HomeCalendarState {
        let normalizedSelectedDate = calendar.startOfDay(for: selectedDate)
        let anchor = visibleMonthAnchor ?? selectedDate
        let normalizedAnchor = calendar.startOfDay(for: anchor)
        let visibleDays = monthDays(for: normalizedAnchor, calendar: calendar)
        return HomeCalendarState(
            todos: Self.removing(hiddenIDs, from: todos),
            selectedDate: normalizedSelectedDate,
            visibleMonthAnchor: normalizedAnchor,
            visibleDays: visibleDays,
            weekHeaderDays: weekHeaderDays(referenceDate: now, calendar: calendar),
            occurrencesByDay: Self.removing(hiddenIDs, from: occurrencesByDay),
            completedUnscheduledByDay: completedUnscheduledByDay,
            calendar: calendar,
            today: calendar.startOfDay(for: now),
            deferredCompletionIDs: deferredCompletionIDs
        )
    }

    static func startOfMonth(for date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }

    /// 无安排任务(`dueDate == nil && recurrenceRule == nil`)是否「已完成且完成于给定用户日」。
    /// 单一口径来源:`completedUnscheduledTodos` 的 fallback filter 与
    /// `HomeView.selectedDayStats()` 的 `calendarCacheStale` 兜底共用,
    /// 防两处等价判断各自漂移(复发「列表-圆环口径分裂」,同 `isRecurring` 上移的动机)。
    /// 注意**不判 abandonedAt / deferredCompletionIDs**:调用方按各自语义另行叠加。
    static func isCompletedUnscheduled(
        _ todo: TodoItemData,
        onUserDay userDayStart: Date,
        calendar: Calendar
    ) -> Bool {
        guard todo.dueDate == nil, todo.recurrenceRule == nil, todo.isCompleted else { return false }
        guard let completedAt = todo.completedAt else { return false }
        return DayClock.isSameUserDay(completedAt, userDayStart, calendar: calendar)
    }

    /// 已完成无安排任务按「完成用户日」折算的 dayKey:completedAt → startOfUserDay → y-M-d。
    /// 单一口径来源:完成态月历注入的 fallback 分桶(init)与 HomeView `.task` 里
    /// `completedUnscheduledByDay` 的构建共用,防两处各自漂移(同 `isCompletedUnscheduled`
    /// / `hasTimeSignal` 上移的动机)。`completedAt == nil` 折算 distantPast——dayKey
    /// 不落任何可见自然日,等效跳过;调用方按各自语义另行过滤。
    static func completedUnscheduledDayKey(
        for todo: TodoItemData,
        calendar: Calendar
    ) -> String {
        let userDayStart = DayClock.startOfUserDay(
            for: todo.completedAt ?? .distantPast,
            calendar: calendar
        )
        return TodoOccurrenceData.dayKey(for: userDayStart, calendar: calendar)
    }

    /// 「时间信号」判定:`timeBucket != nil` 或 `dueHint` 非空。
    /// 单一口径来源:「待定日期」vs「稍后」两分组的拆分依据(init)与
    /// `HomeView.selectedDayStats()` 的进度条统计共用,防两处各自漂移。
    static func hasTimeSignal(_ todo: TodoItemData) -> Bool {
        if todo.timeBucket != nil { return true }
        let hint = todo.dueHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !hint.isEmpty
    }

    /// 条目是否属于未完成的「稍后 / 待定日期」母集(无日期安排 + parsed + 未放弃,
    /// 含 deferred 原地保留的已完成条目)。
    /// 单一口径来源:init 的 `parsedIncomplete` 过滤与
    /// `HomeView.selectedDayStats()` 的进度条统计共用。
    static func isLaterActiveTodo(
        _ todo: TodoItemData,
        deferredCompletionIDs: Set<UUID>
    ) -> Bool {
        guard todo.dueDate == nil, todo.recurrenceRule == nil else { return false }
        guard todo.abandonedAt == nil, todo.extractionOutcome == .parsed else { return false }
        return !todo.isCompleted || deferredCompletionIDs.contains(todo.id)
    }

    /// 长按菜单「移到稍后」是否可用(2026-11 新增)。菜单显示与写库前的防御共用这一处口径。
    ///
    /// 可以移:未完成、未放弃、非重复、已识别(parsed),且现在不在「稍后」里。
    /// - 已在「稍后」(无日期且无时间信号)的不显示——移了等于原地不动。
    /// - 「待定日期」(有 timeBucket / dueHint、没日期)**可以移**:移的时候把时段和提示一并清掉。
    /// - 重复任务本期不支持,以后另定语义。
    /// - 没识别成功(`extractionOutcome != .parsed`)的不允许:清日期后会进「没能识别」而不是「稍后」。
    static func canMoveToLater(_ todo: TodoItemData) -> Bool {
        guard !todo.isCompleted, todo.abandonedAt == nil, todo.recurrenceRule == nil else { return false }
        guard todo.extractionOutcome == .parsed else { return false }
        return !(todo.dueDate == nil && !hasTimeSignal(todo))
    }

    /// 今日页「之前还有 N 件没做完」汇总的回溯天数(2026-12 用户拍板:最近 7 天)。
    static let overdueLookbackDays = 7

    /// 过期任务分两组:最近 `overdueLookbackDays` 天的,和更早的。两组同一套口径(见 `overdueTodos`),只差日期。
    struct OverdueGroups: Equatable {
        var recent: [TodoItemData] = []
        var older: [TodoItemData] = []
    }

    /// 过期任务的过滤与排序口径就在这里;`overdueTodos`(今日页横幅)只是取 `recent` 的薄封装。
    /// 两组都按 dueDate 升序(最早过期的在上),同一时刻按 sortOrder、再按 id 保证稳定。
    /// `recent` 是 dueDate 落在 [today − lookbackDays, today) 的,`older` 是更早的。
    /// - Parameter today: 语义今天的自然日 0 点(HomeView.semanticToday);传了非 0 点也会先归到日界。
    static func overdueGroups(
        from todos: [TodoItemData],
        today: Date,
        lookbackDays: Int = overdueLookbackDays,
        calendar: Calendar
    ) -> OverdueGroups {
        let todayStart = calendar.startOfDay(for: today)
        guard let firstDay = calendar.date(byAdding: .day, value: -lookbackDays, to: todayStart) else {
            return OverdueGroups()
        }
        let windowStart = calendar.startOfDay(for: firstDay)
        // 直接和日界比大小,不逐条算 startOfDay:头部每次重绘都会走到这里。
        let overdue = todos
            .filter { todo in
                guard !todo.isCompleted, todo.abandonedAt == nil, todo.recurrenceRule == nil,
                      todo.extractionOutcome == .parsed,
                      let due = todo.dueDate, due < todayStart else { return false }
                if let end = todo.eventEndDate, end >= todayStart { return false }
                return true
            }
            .sorted { lhs, rhs in
                let l = lhs.dueDate ?? .distantPast
                let r = rhs.dueDate ?? .distantPast
                if l != r { return l < r }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let split = overdue.firstIndex { ($0.dueDate ?? .distantPast) >= windowStart } ?? overdue.endIndex
        return OverdueGroups(recent: Array(overdue[split...]), older: Array(overdue[..<split]))
    }

    /// 今日页过期汇总(2026-12 用户拍板):最近 `lookbackDays` 天里到期、还没做完的任务。
    ///
    /// 口径:
    /// - 未完成、未放弃、已识别(parsed)、**非重复**——重复任务今天还会再出现,漏掉的那次不算
    ///   (用户拍板「不算」)。
    /// - dueDate 的自然日落在 [today − lookbackDays, today) 内。更早的不算(数字会很吓人)。
    /// - 跨天事件的结束日还没过(≥ today)不算:它今天本来就在列表里。
    /// - 按 dueDate 升序(最早过期的在上);同一时刻按 sortOrder、再按 id 保证稳定。
    ///
    /// 只读 `store.todos` 工作集即可:窗口化只裁掉「完成于窗口外」的已完成项,未完成项全在。
    /// - Parameter today: 语义今天的自然日 0 点(HomeView.semanticToday)。
    static func overdueTodos(
        from todos: [TodoItemData],
        today: Date,
        lookbackDays: Int = overdueLookbackDays,
        calendar: Calendar
    ) -> [TodoItemData] {
        overdueGroups(from: todos, today: today, lookbackDays: lookbackDays, calendar: calendar).recent
    }

    /// 清单里的一天:当天的日期标题和这一天的任务。
    struct OverdueDaySection: Identifiable {
        let day: Date
        let todos: [TodoItemData]
        var id: Date { day }
    }

    /// 清单按天分组:新的日子在上;同一天里保持传入的先后。
    /// 传入的任务都应有 `dueDate`(即 `overdueGroups` 的结果);没有日期的直接跳过、不归到任何一节——
    /// 真出现说明上游口径错了,宁可少画一行也不把它画到「远古」那一节(用户 2027-01-01 拍板,原为 `?? .distantPast` 兜底)。
    static func overdueDaySections(_ todos: [TodoItemData], calendar: Calendar) -> [OverdueDaySection] {
        let dated = todos.compactMap { todo in
            todo.dueDate.map { (day: calendar.startOfDay(for: $0), todo: todo) }
        }
        return Dictionary(grouping: dated, by: \.day)
            .map { OverdueDaySection(day: $0.key, todos: $0.value.map(\.todo)) }
            .sorted { $0.day > $1.day }
    }

    /// 便利贴今天是不是已经收起。`hiddenDay` 是点过 × 或移动过的那一天("2026-12-31"),空串 = 没有。
    static func isOverdueNoteHidden(hiddenDay: String, today: Date, calendar: Calendar) -> Bool {
        hiddenDay == TodoOccurrenceData.dayKey(for: today, calendar: calendar)
    }

    /// 进度条口径的「稍后 / 待定日期」侧统计:这两组未完成条目计入顶部进度条的
    /// total / completed(2026-10-09 拍板:进度条 = 列表可见条目,任意选中日均计入;
    /// unparsed 不计入)。
    ///
    /// deferred 原地保留条目(isCompleted 且仍在 deferredCompletionIDs 集合内)
    /// **同时计入 total 与 completed**:勾选瞬间圆环前进;0.75s 归档后它离开本组、
    /// 由调用方把「当日完成的无日期任务」(须排除 deferred)接上,计数平滑交接不双计。
    static func laterActiveCounts(
        todos: [TodoItemData],
        deferredCompletionIDs: Set<UUID>
    ) -> (total: Int, completed: Int) {
        let laterActive = todos.filter {
            isLaterActiveTodo($0, deferredCompletionIDs: deferredCompletionIDs)
        }
        return (
            total: laterActive.count,
            completed: laterActive.filter { $0.isCompleted }.count
        )
    }

    func dayState(for day: Date) -> HomeCalendarDayState {
        let dayOccurrences = occurrences(on: day)
        return HomeCalendarDayState(
            date: day,
            dayNumber: calendar.component(.day, from: day),
            occurrences: dayOccurrences,
            isSelected: calendar.isDate(day, inSameDayAs: selectedDate),
            isToday: calendar.isDateInToday(day),
            isCurrentMonth: calendar.isDate(day, equalTo: visibleMonthAnchor, toGranularity: .month)
        )
    }

    func weekdayTitle(for date: Date) -> String {
        switch calendar.component(.weekday, from: date) {
        case 1: return String(localized: "home.week.sun")
        case 2: return String(localized: "home.week.mon")
        case 3: return String(localized: "home.week.tue")
        case 4: return String(localized: "home.week.wed")
        case 5: return String(localized: "home.week.thu")
        case 6: return String(localized: "home.week.fri")
        default: return String(localized: "home.week.sat")
        }
    }

    private init(
        todos: [TodoItemData],
        selectedDate: Date,
        visibleMonthAnchor: Date,
        visibleDays: [Date],
        weekHeaderDays: [Date],
        occurrencesByDay: [String: [TodoOccurrenceData]],
        completedUnscheduledByDay: [String: [TodoItemData]]? = nil,
        calendar: Calendar,
        today: Date,
        deferredCompletionIDs: Set<UUID> = []
    ) {
        self.selectedDate = selectedDate
        self.visibleMonthAnchor = visibleMonthAnchor
        self.visibleDays = visibleDays
        self.weekHeaderDays = weekHeaderDays
        // 无安排任务(dueDate==nil + recurrenceRule==nil)按"时间信号 + outcome + 完成态"拆四路:
        //   未完成 + outcome != .parsed         → 「没能识别」(unparsedTodos)
        //   未完成 + .parsed + 有时间信号        → 「待定日期」(pendingDateTodos)
        //   未完成 + .parsed + 无时间信号        → 「未定时间」(unscheduledTodos)
        //   已完成(不分 outcome / 时间信号)    → 「已完成」(completedUnscheduledTodos)
        //
        // 「时间信号」= timeBucket != nil 或 dueHint 非空。
        // 之前版本只看 dueDate==nil 就归「未安排」,导致"下午/等会儿"标签的条目也撒谎成"未安排"。
        // deferredCompletionIDs(「原地保留」修订):集合内的已完成条目**仍留在原分区**
        // (当日 tier / 稍后 / 待定日期),到点 HomeView 移出集合后行才动画进「已完成」——
        // 勾号描画 + 爆花在原位播完之前,分组不把行送走。空集合 = 旧行为,零影响。
        let noSchedule = todos.filter { $0.dueDate == nil && $0.recurrenceRule == nil }
        // 未完成分组补 abandonedAt == nil:已划掉的任务对首页是不可见工作
        // (防御性过滤:生产路径 store.todos 谓词已排除,测试工厂可喂原始数组)。
        self.unparsedTodos = noSchedule
            .filter { !$0.isCompleted && $0.abandonedAt == nil && $0.extractionOutcome != .parsed }
        // 谓词上移至静态方法(isLaterActiveTodo / hasTimeSignal):init 分组与
        // HomeView.selectedDayStats() 进度条统计共用同一口径,防两处各自漂移。
        let parsedIncomplete = noSchedule.filter {
            Self.isLaterActiveTodo($0, deferredCompletionIDs: deferredCompletionIDs)
        }
        self.pendingDateTodos = parsedIncomplete.filter { Self.hasTimeSignal($0) }
        self.unscheduledTodos = parsedIncomplete.filter { !Self.hasTimeSignal($0) }
        // 无日期任务按「完成日」归档(对照:有日期任务按计划日)。`completedAt == nil`
        // 的历史数据不显示在任何一天。详见 docs/completed-unscheduled-todo-placement.md。
        //
        // 口径:completedAt 是时刻,必须用 userDay 折算到"哪一天";selectedDate 是
        // 自然日 0 点(月网格坐标系),用 userDayStart(onNaturalDay:) 抬到同一用户日
        // 坐标系再比较。这样 startHour>0 时首页"已完成"分区与 ReviewAggregator 同源
        // ——凌晨完成的任务归到前一用户日(缺陷 3 修复)。startHour=0 时 userDayStart
        // 等价于 startOfDay,isSameUserDay 退化为自然日比较,零回归。
        // 已完成的无安排任务:生产路径从 completedUnscheduledByDay 查表(HomeView 在 .task 里
        // 按用户日分桶预加载),nil 走 fallback(测试场景用旧 filter+sort)。
        // 见 docs/completed-todos-performance.md Step 3c-d。
        // deferred 集合内的条目尚未归档(还留在上面三路分区),这里排除防双行。
        let completedDayStart = DayClock.userDayStart(onNaturalDay: selectedDate, calendar: calendar)
        if let completedUnscheduledByDay {
            let completedDayKey = TodoOccurrenceData.dayKey(for: completedDayStart, calendar: calendar)
            self.completedUnscheduledTodos = (completedUnscheduledByDay[completedDayKey] ?? [])
                .filter { !deferredCompletionIDs.contains($0.id) }
        } else {
            // Fallback:nil 时走旧 filter+sort(测试 / 未升级的调用方)。
            self.completedUnscheduledTodos = noSchedule
                .filter { todo in
                    Self.isCompletedUnscheduled(todo, onUserDay: completedDayStart, calendar: calendar)
                        && !deferredCompletionIDs.contains(todo.id)
                }
                .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        }
        self.hasTodos = !todos.isEmpty
        self.calendar = calendar

        // selectedOccurrences 从**原始** occurrencesByDay 取(不含下面的注入):
        // Today 列表「当日 tier」只消费有日期任务的展开管线,「稍后」「待定日期」
        // 由列表独立分区渲染——注入条目若再进这里会双行。
        let selectedOccurrences = Self.occurrences(on: selectedDate, in: occurrencesByDay, calendar: calendar)
        self.selectedOccurrences = selectedOccurrences
        // 当日 occurrence 同样按 deferred 拆:集合内的已完成条目留在「当日 tier」
        // (tieredUncompletedOccurrences 据此把行留在原位,勾号描画在原行上播),
        // 「已完成」分区到点前不含它。
        self.uncompletedOccurrences = selectedOccurrences.filter {
            !$0.isCompleted || deferredCompletionIDs.contains($0.todo.id)
        }
        self.completedOccurrences = selectedOccurrences.filter {
            $0.isCompleted && !deferredCompletionIDs.contains($0.todo.id)
        }

        // 「稍后」+「待定日期」注入今天的月历格子(2026-10-13 拍板):这两组无日期
        // 任务此前在月历零可见入口(格子只渲染 occurrencesByDay 有日期任务,抽屉形态
        // 已被用户否决)。注入后下游自动生效:dayState 格子事件条(按分类配色、无钟点
        // 无 hour 前缀)、HomeMonthHeaderView 注水法行高分配(读 occurrencesByDay 计数)、
        // HomeMonthGridButton.slice 排序(hasDueTime=false 自然排有钟点条目后)、WeekStripCard 圆点
        // 与图例、VoiceOver 朗读。
        // 挂"今天"格(与 Today tab 同屏可见一致);翻到其他月(今天不在 42 天窗口)
        // 不注入,翻回本月恢复。isCompleted 跟随 todo——deferred 原地保留期灰显;
        // state 每次 body 从 store.todos 现算,勾选即时反映,不等月历缓存重查。
        var monthGridOccurrencesByDay = occurrencesByDay
        let injectable = unscheduledTodos + pendingDateTodos
        if !injectable.isEmpty,
           let firstVisibleDay = visibleDays.first, let lastVisibleDay = visibleDays.last,
           today >= firstVisibleDay, today <= lastVisibleDay {
            let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
            monthGridOccurrencesByDay[todayKey] = (monthGridOccurrencesByDay[todayKey] ?? [])
                + injectable.map { todo in
                    TodoOccurrenceData(
                        todo: todo,
                        occurrenceDate: today,
                        isCompleted: todo.isCompleted
                    )
                }
        }

        // 已完成的无安排任务按「完成日」注入对应格子(2026-10-16 修复):此前注入源
        // 只有未完成的「稍后/待定日期」两组,条目完成后 0.75s 归档离开分组,格子事件条
        // 直接消失——用户看到的表现是"完成即删除",而非有日期任务那样留在原计划日格子
        // 灰显。现在已完成条目按 completedAt 用户日挂到对应格子(isCompleted=true,走
        // 格子既有完成态渲染:中性灰底 + 灰字 + 删除线),与底部「已完成」分区同口径
        // (completedUnscheduledTodos 同源数据、不分 outcome;completedAt==nil 的历史
        // 数据不挂任何天)。deferred 原地保留期条目仍由上面的未完成注入挂今天(灰显),
        // 此处排除防双条;0.75s 归档瞬间改由这里按完成日接管,同格无缝衔接不闪没。
        // 完成日在 42 天窗口外(翻到其他月)不注入,翻回含完成日的月恢复。
        let completedInjectableByDay: [String: [TodoItemData]]
        if let completedUnscheduledByDay {
            completedInjectableByDay = completedUnscheduledByDay
        } else {
            // Fallback:nil 时从 noSchedule 现算(测试 / 未升级的调用方),
            // 分桶与桶内排序(completedAt 倒序)均与 HomeView completedUnscheduledByDay
            // 的构建完全一致——dayKey 折算共用 completedUnscheduledDayKey,
            // 预排序对齐 store.completedUnscheduled 查询的排序,同日多条时
            // 两条路径桶内顺序一致。
            completedInjectableByDay = Dictionary(
                grouping: noSchedule
                    .filter { $0.isCompleted && $0.completedAt != nil }
                    .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
            ) { todo in
                Self.completedUnscheduledDayKey(for: todo, calendar: calendar)
            }
        }
        if !completedInjectableByDay.isEmpty {
            let visibleDayByKey = Dictionary(
                visibleDays.map { (TodoOccurrenceData.dayKey(for: $0, calendar: calendar), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for (dayKey, completedTodos) in completedInjectableByDay {
                guard let day = visibleDayByKey[dayKey] else { continue }
                let nonDeferred = completedTodos.filter { !deferredCompletionIDs.contains($0.id) }
                guard !nonDeferred.isEmpty else { continue }
                monthGridOccurrencesByDay[dayKey] = (monthGridOccurrencesByDay[dayKey] ?? [])
                    + nonDeferred.map { todo in
                        TodoOccurrenceData(todo: todo, occurrenceDate: day, isCompleted: true)
                    }
            }
        }
        self.occurrencesByDay = monthGridOccurrencesByDay
    }

    private func occurrences(on day: Date) -> [TodoOccurrenceData] {
        Self.occurrences(on: day, in: occurrencesByDay, calendar: calendar)
    }

    private static func occurrences(
        on day: Date,
        in occurrencesByDay: [String: [TodoOccurrenceData]],
        calendar: Calendar
    ) -> [TodoOccurrenceData] {
        occurrencesByDay[TodoOccurrenceData.dayKey(for: day, calendar: calendar)] ?? []
    }

    /// WeekStripCard 图例数据源:当前周 7 天内**未完成** occurrence 涉及的所有分类,
    /// 去重后按 TodoCategory.allCases 固定顺序返回。
    ///
    /// 与 WeekStripCard.dayCell 圆点行口径完全一致:都看"未完成 occurrence 的类型"。
    /// 圆点行出现的颜色,图例必然有对应项;本周某分类全完成,图例项随之消失,
    /// 传达"这周这类已全部搞定"的语义。
    /// 整周未完成分类合集可能 5+ 个,FlowLayout 会自动换行 + 居中。
    func categoriesInWeek(of anchor: Date) -> [TodoCategory] {
        let weekDays = Self.weekDays(for: anchor, calendar: calendar)
        let weekUsed = Set(weekDays.flatMap { day in
            Self.occurrences(on: day, in: occurrencesByDay, calendar: calendar)
                .filter { !$0.isCompleted }
                .map { $0.todo.category }
        })
        return TodoCategory.allCases.filter { weekUsed.contains($0) }
    }

    /// 今天内未完成 occurrence 的三层分组,按时间确定度递增排序:
    ///   1. **整天**:`hasDueTime == false && timeBucket == nil`(无钟点无时段)
    ///   2. **时段**:`hasDueTime == false && timeBucket != nil`,按 morning → afternoon → evening 聚合
    ///   3. **按时间**:`hasDueTime == true`,按 `dueDate` 升序
    ///
    /// 设计意图:时间标签本身是入口——整天的卡片完全不动(无 chip 无按钮),
    /// 时段用 `.soft` chip(灰底),精确时刻用 `.solid` chip(彩色底)。
    /// 三层之间用分组卡片内的浅灰小标题条(`GroupedCardSubheadRow`)区分,
    /// 不抢外层「今天 / 待定日期 / 没能识别」的层级。
    var tieredUncompletedOccurrences: [(tier: TodayTier, items: [TodoOccurrenceData])] {
        var allDay: [TodoOccurrenceData] = []
        var byBucket: [TimeBucket: [TodoOccurrenceData]] = [:]
        var timed: [TodoOccurrenceData] = []

        for occurrence in uncompletedOccurrences {
            let todo = occurrence.todo
            if todo.hasDueTime {
                timed.append(occurrence)
            } else {
                let bucket = TimeBucketResolver.effective(
                    explicitBucket: todo.timeBucket,
                    dueDate: todo.dueDate,
                    hasDueTime: todo.hasDueTime,
                    calendar: calendar
                )
                if bucket == .anytime {
                    allDay.append(occurrence)
                } else {
                    byBucket[bucket, default: []].append(occurrence)
                }
            }
        }

        // 时段内保持原 sortOrder 稳定;时段间按 chronologicalOrder 固定。
        timed.sort { lhs, rhs in
            let lhsDate = lhs.todo.dueDate ?? .distantFuture
            let rhsDate = rhs.todo.dueDate ?? .distantFuture
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhs.todo.sortOrder < rhs.todo.sortOrder
        }

        var result: [(tier: TodayTier, items: [TodoOccurrenceData])] = []
        if !allDay.isEmpty {
            result.append((.allDay, allDay))
        }
        for bucket in TimeBucket.chronologicalOrder where bucket != .anytime {
            if let items = byBucket[bucket], !items.isEmpty {
                result.append((.period(bucket), items))
            }
        }
        if !timed.isEmpty {
            result.append((.timed, timed))
        }
        return result
    }

    static func monthDays(for visibleMonthAnchor: Date, calendar: Calendar) -> [Date] {
        let monthStart = startOfMonth(for: visibleMonthAnchor, calendar: calendar)
        let weekday = calendar.component(.weekday, from: monthStart)
        let leadingDays = (weekday + 5) % 7
        let gridStart = calendar.date(byAdding: .day, value: -leadingDays, to: monthStart) ?? monthStart
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: gridStart) }
    }

    /// 锚点所在周的 7 天(周一起始)。
    /// 单一来源:WeekStripCard.weekDays 共用,保证"本周是哪 7 天"的算法不分散在多处。
    /// 若未来支持 RTL 周日起始或 Calendar.firstWeekday 配置,只改这里。
    static func weekDays(for anchor: Date, calendar: Calendar) -> [Date] {
        let start = startOfWeek(for: anchor, calendar: calendar)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private static func weekHeaderDays(referenceDate: Date, calendar: Calendar) -> [Date] {
        let monday = startOfWeek(for: referenceDate, calendar: calendar)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
    }

    static func startOfWeek(for date: Date, calendar: Calendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay)
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
    }

    /// 标题区是否停在「当前时段」——true 渲染纯月份标题，false 渲染「回到今天」箭头按钮。
    ///
    /// 粒度随日历形态切换：
    /// - 折叠成周条（`isWeekStrip == true`）：比较 `selectedDate` 所在周 与 `today` 所在周。
    ///   周条里 `selectedDate` 才是「正在浏览的周」的唯一来源（`shiftWeek` 移的是它），
    ///   而 `visibleMonthAnchor` 同月内翻周时不动，用它判断会永远认为「还在当前时段」。
    /// - 展开成月网格（`isWeekStrip == false`）：比较 `visibleMonthAnchor` 与 `today` 的月。
    ///   刻意不看 `selectedDate`——月网格里点选本月某一天不算「离开了当前时段」。
    ///
    /// 同周判断必须走 `startOfWeek`（周一起始，硬编码）而不是
    /// `toGranularity: .weekOfYear`：后者读 `calendar.firstWeekday`，
    /// 在周日起始的 locale（zh_CN / en_US 默认）下与周条实际显示的 7 天不一致。
    ///
    /// `today` 必须传「语义今天」（`DayClock.startOfUserDay` 折算后的自然日 0 点），
    /// 与 `HomeView.jumpToToday` 同源；否则 `startHour > 0` 的凌晨场景下
    /// 点了按钮谓词也不翻转，箭头永远挂着。
    static func isViewingCurrentPeriod(
        selectedDate: Date,
        visibleMonthAnchor: Date,
        isWeekStrip: Bool,
        today: Date,
        calendar: Calendar
    ) -> Bool {
        if isWeekStrip {
            return startOfWeek(for: selectedDate, calendar: calendar)
                == startOfWeek(for: today, calendar: calendar)
        }
        return calendar.isDate(visibleMonthAnchor, equalTo: today, toGranularity: .month)
    }
}

/// 今天内未完成 occurrence 的三档时间分层,对应 HTML 设计稿 line 326-367
/// 的细分隔线 + 小标签 tier 行。
enum TodayTier: Equatable, Sendable {
    /// 有日期,无钟点无时段(留空就是「不挑时间」,不写「未定时间」那种暗示缺信息的词)。
    case allDay
    /// 有日期,有时段(morning/afternoon/evening)但无钟点。`.soft` chip 样式。
    case period(TimeBucket)
    /// 有日期有钟点,按 dueDate 升序排列。`.solid` chip 样式。
    case timed

    /// tier-label 小标签的本地化文案(「整天」/「上午」/「下午」/「晚上」/「按时间」)。
    var localizedLabel: String {
        switch self {
        case .allDay:
            return String(localized: "home.tier.all_day")
        case .period(let bucket):
            switch bucket {
            case .morning: return String(localized: "home.tier.period.morning")
            case .afternoon: return String(localized: "home.tier.period.afternoon")
            case .evening: return String(localized: "home.tier.period.evening")
            case .anytime: return String(localized: "home.tier.all_day")
            }
        case .timed:
            return String(localized: "home.tier.timed")
        }
    }
}

enum HomeCalendarLoadState {
    case loading
    case empty
    case error
    case success
}

struct CalendarRefreshKey: Hashable {
    let anchor: Date
    let todosRevision: Int
    let revision: Int
}
