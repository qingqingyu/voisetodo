import AppIntents
import Foundation

/// Siri 查询过滤维度。
///
/// 用 AppEnum 而非 Boolean,是为了让 Siri 能用自然语言区分:
/// - "我的待办" → `.incomplete`
/// - "我完成了哪些" → `.completed`
/// - "我所有的待办" → `.all`
enum TodoStatusFilter: String, AppEnum {
    case incomplete
    case completed
    case all

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "siri.query.status.title"
    static var caseDisplayRepresentations: [TodoStatusFilter: DisplayRepresentation] = [
        .incomplete: DisplayRepresentation("siri.query.status.incomplete"),
        .completed: DisplayRepresentation("siri.query.status.completed"),
        .all: DisplayRepresentation("siri.query.status.all")
    ]
}

/// Siri App Intent:查询待办列表,显示 snippet,并把结果作为 `[TodoEntity]` 输出
/// (快捷指令可以接着「对每一项重复」、Apple Intelligence 可以读结构化字段)。
///
/// 设计取舍:不直接复用 `WidgetTodoFilter.visibleTodos` —— 那个是"今天 Widget 显示哪些"
/// 的专用过滤(含无日期项、完成 cut-off 等),语义偏窄。查库与筛选在 `TodoListQuery`,
/// 与「今天有什么」(`GetTodayTodosIntent`)共用。
///
/// 两个参数都有默认值:Siri 说「VoiceTodo 有什么待办」时按 未完成 + 不限时间 调用。
struct QueryTodosIntent: AppIntent {
    static var title: LocalizedStringResource = "siri.query.title"
    static var description = IntentDescription("intent.query.description")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "siri.query.param.status", default: TodoStatusFilter.incomplete)
    var status: TodoStatusFilter

    @Parameter(title: "siri.query.param.scope", default: TodoDueScope.anytime)
    var scope: TodoDueScope

    static var parameterSummary: some ParameterSummary {
        Summary("siri.query.summary \(\.$status)") {
            \.$scope
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[TodoEntity]> & ProvidesDialog & ShowsSnippetView {
        TodoListIntentRunner.perform(status: status, scope: scope, operation: "query")
    }
}

/// Siri App Intent:今天要做的事(今天到期 / 今天发生的重复任务 / 已逾期未完成)。
///
/// 等价于 `QueryTodosIntent(status: .incomplete, scope: .today)`,单独成一个 intent 是因为
/// App Shortcuts 短语不能预设 AppEnum 以外的参数值,而「今天有什么」是最常见的一句问法,
/// 需要它自己的零参数短语。
struct GetTodayTodosIntent: AppIntent {
    static var title: LocalizedStringResource = "siri.today.title"
    static var description = IntentDescription("intent.today.description")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<[TodoEntity]> & ProvidesDialog & ShowsSnippetView {
        TodoListIntentRunner.perform(status: .incomplete, scope: .today, operation: "today")
    }
}
