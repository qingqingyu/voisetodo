import AppIntents
import Foundation
import SwiftData

/// Siri 查询的时间范围维度。
///
/// - `.anytime`:不按时间过滤(原有行为,默认值)
/// - `.today`:今天要做的——今天到期 / 今天发生的重复任务 / 覆盖今天的跨天事件,
///   **加上已逾期还没做的**(与系统「提醒事项」的「今天」口径一致:逾期的事今天仍然要处理)
/// - `.overdue`:已过期且未完成(重复任务不算逾期)
enum TodoDueScope: String, AppEnum {
    case anytime
    case today
    case overdue

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "siri.query.scope.title"
    static var caseDisplayRepresentations: [TodoDueScope: DisplayRepresentation] = [
        .anytime: DisplayRepresentation("siri.query.scope.anytime"),
        .today: DisplayRepresentation("siri.query.scope.today"),
        .overdue: DisplayRepresentation("siri.query.scope.overdue")
    ]
}

/// 时间范围判定(纯函数,单测覆盖)。
///
/// 「今天」按用户设置的一天起点(`DayClock`)算,与 Widget / App 的今日视图同口径;
/// 日期比较一律落到自然日,与 `TodoSpan.covers` / `RecurrenceRule.occurs` 的内部口径一致。
enum TodoDueScopeFilter {
    static func matches(
        _ data: TodoItemData,
        isCompleted: Bool,
        scope: TodoDueScope,
        now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        switch scope {
        case .anytime:
            return true
        case .today:
            return isDueToday(data, now: now, calendar: calendar)
                || (!isCompleted && isOverdue(data, now: now, calendar: calendar))
        case .overdue:
            return !isCompleted && isOverdue(data, now: now, calendar: calendar)
        }
    }

    /// 今天是否「排着」这件事:重复任务今天发生 / 单次任务到期日或跨天区间覆盖今天。
    static func isDueToday(_ data: TodoItemData, now: Date, calendar: Calendar = .current) -> Bool {
        let today = DayClock.startOfUserDay(for: now, calendar: calendar)
        if let rule = data.recurrenceRule {
            return rule.occurs(on: today, startDate: data.dueDate ?? data.createdAt, calendar: calendar)
        }
        guard let dueDate = data.dueDate else { return false }
        return TodoSpan.covers(day: today, dueDate: dueDate, eventEndDate: data.eventEndDate, calendar: calendar)
    }

    /// 是否已逾期(不看完成态,由调用方组合)。
    /// - 有明确钟点:截止时刻(跨天事件取结束时刻)早于现在;
    /// - 全天:最后一天早于今天。
    /// 重复任务、无日期任务永远不算逾期。
    static func isOverdue(_ data: TodoItemData, now: Date, calendar: Calendar = .current) -> Bool {
        guard data.recurrenceRule == nil, let dueDate = data.dueDate else { return false }
        let lastMoment = data.eventEndDate ?? dueDate
        if data.hasDueTime {
            return lastMoment < now
        }
        let today = calendar.startOfDay(for: DayClock.startOfUserDay(for: now, calendar: calendar))
        return calendar.startOfDay(for: lastMoment) < today
    }
}

/// 待办列表查询:Siri「查询待办」「今天有什么」共用。
enum TodoListQuery {
    /// 一行结果:DTO + 有效完成态(重复任务取今天这一次)。
    struct Row: Equatable {
        let data: TodoItemData
        let isCompleted: Bool
    }

    /// 未完成项全量扫的上限(待办清单通常远小于此)。
    static let activeScanLimit = 500
    /// 已完成项只看最近完成的一批。
    static let completedScanLimit = 200
    /// 作为快捷指令输出值返回的上限。
    static let valueLimit = 50

    /// 查库并筛选。
    /// - Returns: 筛选后的全部行(已按展示顺序排好;调用方自行截断)。
    static func fetchRows(
        status: TodoStatusFilter,
        scope: TodoDueScope,
        context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> [Row] {
        var activeDescriptor = FetchDescriptor<TodoItem>(
            // 已划掉(abandonedAt != nil)不算可见工作,任何查询都排除。
            predicate: #Predicate { !$0.isCompleted && $0.abandonedAt == nil },
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        activeDescriptor.fetchLimit = activeScanLimit
        let active = try context.fetch(activeDescriptor).map { $0.toData() }

        var completed: [TodoItemData] = []
        if status != .incomplete {
            var completedDescriptor = FetchDescriptor<TodoItem>(
                predicate: #Predicate { $0.isCompleted && $0.abandonedAt == nil },
                sortBy: [SortDescriptor(\.completedAt, order: .reverse)]
            )
            completedDescriptor.fetchLimit = completedScanLimit
            completed = try context.fetch(completedDescriptor).map { $0.toData() }
        }

        let keys = TodoEntityFactory.completedOccurrenceKeys(for: active, context: context, now: now, calendar: calendar)
        return select(
            active: active,
            completed: completed,
            completedOccurrenceKeys: keys,
            status: status,
            scope: scope,
            now: now,
            calendar: calendar
        )
    }

    /// 纯函数部分(单测覆盖)。
    /// - Parameters:
    ///   - active: 未完成且未划掉的项,按 App 列表顺序(含全部重复任务)。
    ///   - completed: 已完成且未划掉的单次任务,最近完成的在前。
    ///   - completedOccurrenceKeys: 重复任务今天已完成的记录 key。
    /// - Returns: 顺序:
    ///   - `.incomplete`:App 列表顺序;
    ///   - `.completed`:今天完成的重复任务在前,其后按完成时间倒序;
    ///   - `.all`:未完成(列表顺序)在前,已完成在后。
    static func select(
        active: [TodoItemData],
        completed: [TodoItemData],
        completedOccurrenceKeys: Set<String>,
        status: TodoStatusFilter,
        scope: TodoDueScope,
        now: Date,
        calendar: Calendar = .current
    ) -> [Row] {
        let activeRows = active.map { item -> Row in
            guard item.recurrenceRule != nil else { return Row(data: item, isCompleted: false) }
            let key = TodoEntityFactory.todayOccurrenceKey(for: item.id, now: now, calendar: calendar)
            return Row(data: item, isCompleted: completedOccurrenceKeys.contains(key))
        }
        let completedRows = completed.map { Row(data: $0, isCompleted: true) }

        let rows: [Row]
        switch status {
        case .incomplete:
            rows = activeRows.filter { !$0.isCompleted }
        case .completed:
            rows = activeRows.filter(\.isCompleted) + completedRows
        case .all:
            // 今天已完成的重复任务仍按列表顺序留在前半段(它们本来就在 active 里)。
            rows = activeRows + completedRows
        }
        return rows.filter {
            TodoDueScopeFilter.matches($0.data, isCompleted: $0.isCompleted, scope: scope, now: now, calendar: calendar)
        }
    }

    static func entities(from rows: [Row], now: Date = Date()) -> [TodoEntity] {
        rows.map { TodoEntity(from: $0.data, completedToday: $0.isCompleted, now: now) }
    }
}

/// 「查询待办」与「今天有什么」两个 intent 的共用执行体:查库 → 口播 → snippet → 输出值。
enum TodoListIntentRunner {
    /// snippet 里最多展示几条,其余用「还有 N 条…」兜底。
    static let displayLimit = 5

    static func perform(
        status: TodoStatusFilter,
        scope: TodoDueScope,
        operation: String
    ) -> some IntentResult & ReturnsValue<[TodoEntity]> & ProvidesDialog & ShowsSnippetView {
        let intentID = VoiceTodoLog.makeID("\(operation)-intent")
        let startedAt = Date()
        VoiceTodoLog.intent.info("intent.\(operation, privacy: .public).start id=\(intentID, privacy: .public) status=\(status.rawValue, privacy: .public) scope=\(scope.rawValue, privacy: .public)")

        let rows: [TodoListQuery.Row]
        do {
            let context: ModelContext
            do {
                context = ModelContext(try AppGroupModelContainerProvider.readOnly())
            } catch {
                VoiceTodoLog.intent.error("intent.\(operation, privacy: .public).container_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                Telemetry.record(.intentFailed(operation: operation, stage: "container"))
                throw error
            }
            do {
                rows = try TodoListQuery.fetchRows(status: status, scope: scope, context: context)
            } catch {
                VoiceTodoLog.intent.error("intent.\(operation, privacy: .public).fetch_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                Telemetry.record(.intentFailed(operation: operation, stage: "fetch"))
                throw error
            }
        } catch {
            return .result(
                value: [TodoEntity](),
                dialog: "siri.query.failed",
                view: QueryTodosIntentView(todos: [], moreCount: 0, scope: scope)
            )
        }

        let now = Date()
        let values = TodoListQuery.entities(from: Array(rows.prefix(TodoListQuery.valueLimit)), now: now)
        let shown = Array(values.prefix(displayLimit))
        let total = rows.count
        VoiceTodoLog.intent.info("intent.\(operation, privacy: .public).success id=\(intentID, privacy: .public) status=\(status.rawValue, privacy: .public) scope=\(scope.rawValue, privacy: .public) count=\(total) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")

        return .result(
            value: values,
            dialog: dialog(count: total, scope: scope),
            view: QueryTodosIntentView(todos: shown, moreCount: max(0, total - shown.count), scope: scope)
        )
    }

    /// 口播:数量用筛选后的**总数**(此前用的是截断后的条数,超过 10 条时报数不对)。
    static func dialog(count: Int, scope: TodoDueScope) -> IntentDialog {
        switch (scope, count) {
        case (.anytime, 0): return "siri.query.empty"
        case (.today, 0): return "siri.query.empty.today"
        case (.overdue, 0): return "siri.query.empty.overdue"
        case (.anytime, _): return "siri.query.result \(count)"
        case (.today, _): return "siri.query.result.today \(count)"
        case (.overdue, _): return "siri.query.result.overdue \(count)"
        }
    }
}
