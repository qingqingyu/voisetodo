import AppIntents
import Foundation

/// 打开 App 并进入指定待办的详情页。
///
/// 遵循 `OpenIntent`,系统会在这些地方用它「打开」一个 `TodoEntity`:
/// - 聚焦搜索里点一条待办(`TodoEntity` 是 `IndexedEntity`);
/// - Siri「在 VoiceTodo 打开 [买菜]」;
/// - 快捷指令 / Apple Intelligence 拿到待办后要求打开它。
///
/// 导航经 `IntentNavigationSignal` 中转给 App(与 `StartRecordingIntent` 同理:
/// perform 在 App 进程里跑,但够不到 SwiftUI 的 @StateObject)。
struct OpenTodoIntent: OpenIntent {
    static var title: LocalizedStringResource = "siri.open.title"
    static var description = IntentDescription("intent.open.description")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "siri.open.param.todo")
    var target: TodoEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        VoiceTodoLog.intent.info("intent.open.perform todoID=\(target.id.uuidString, privacy: .public)")
        IntentNavigationSignal.shared.requestOpenTodo(target.id)
        return .result()
    }
}

/// intent → App 主界面的一次性导航信号(「打开待办」)。
///
/// 设计同 `ActionButtonLaunchSignal`:冷启动时 perform 与视图就绪的先后没有保证,
/// 所以用「请求计数 + 待消费 ID」:视图先就绪 → `onChange(of: requestToken)` 捕获;
/// perform 先跑 → App 的 `onAppear` 补消费一次。消费后清空,同一次请求只导航一次。
@MainActor
final class IntentNavigationSignal: ObservableObject {
    static let shared = IntentNavigationSignal()

    /// 累计收到的导航请求次数。视图侧 observe 这个值(连续两次打开同一条也能触发 onChange)。
    @Published private(set) var requestToken = 0

    private var pendingTodoID: UUID?

    init() {}

    func requestOpenTodo(_ todoID: UUID) {
        pendingTodoID = todoID
        requestToken += 1
        VoiceTodoLog.intent.info("intent.signal.open_requested token=\(self.requestToken) todoID=\(todoID.uuidString, privacy: .public)")
    }

    /// 取出并清空待处理的目标。没有待处理请求时返回 nil。
    func consumePendingTodoID() -> UUID? {
        guard let todoID = pendingTodoID else { return nil }
        pendingTodoID = nil
        VoiceTodoLog.intent.info("intent.signal.open_consumed todoID=\(todoID.uuidString, privacy: .public)")
        return todoID
    }
}
