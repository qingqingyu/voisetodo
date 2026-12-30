import AppIntents
import SwiftData

/// Siri App Intent:把指定待办标记为完成。
///
/// 与 Widget 用的 `ToggleTodoIntent` 区别:
/// - Widget 版本接收 `todoId: String`(Widget cell 直接构造),不返回对话,二态翻转。
/// - 此版本接收 `TodoEntity`(让 Siri 能用自然语言解析"完成 [买菜]"),
///   幂等置完成(已完成的任务不重复 save,不覆盖 `completedAt`),返回语音对话,
///   并把更新后的实体作为输出值(快捷指令可接着用)。
struct CompleteTodoIntent: AppIntent {
    static var title: LocalizedStringResource = "siri.complete.title"
    static var description = IntentDescription("intent.complete.description")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "siri.complete.param.todo")
    var todo: TodoEntity

    static var parameterSummary: some ParameterSummary {
        Summary("siri.complete.summary \(\.$todo)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        await TodoCompletionIntentRunner.perform(todo: todo, direction: .complete)
    }
}

/// Siri App Intent:把指定待办恢复为未完成(「其实还没做完」)。
/// 重复任务只恢复今天这一次。不注册 Siri 短语,面向快捷指令 / Apple Intelligence。
struct ReopenTodoIntent: AppIntent {
    static var title: LocalizedStringResource = "siri.reopen.title"
    static var description = IntentDescription("intent.reopen.description")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "siri.reopen.param.todo")
    var todo: TodoEntity

    static var parameterSummary: some ParameterSummary {
        Summary("siri.reopen.summary \(\.$todo)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        await TodoCompletionIntentRunner.perform(todo: todo, direction: .uncomplete)
    }
}

/// 完成 / 恢复两个 intent 的共用执行体。写库走 `ToggleTodoMutation`(与 Widget 打勾同一份逻辑)。
///
/// 失败时仍返回实体(取能读到的最新状态,读不到就原样返回入参),由口播说明失败——
/// 调用方可以从实体的 `isCompleted` 判断这一步有没有生效。
enum TodoCompletionIntentRunner {
    static func perform(
        todo: TodoEntity,
        direction: ToggleTodoMutation.Direction
    ) async -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let operation = direction == .uncomplete ? "reopen" : "complete"
        let intentID = VoiceTodoLog.makeID("\(operation)-intent")
        let startedAt = Date()
        VoiceTodoLog.intent.info("intent.\(operation, privacy: .public).start id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public)")

        let context: ModelContext
        do {
            context = ModelContext(try AppGroupModelContainerProvider.writable())
        } catch {
            VoiceTodoLog.intent.error("intent.\(operation, privacy: .public).container_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            Telemetry.record(.intentFailed(operation: operation, stage: "container"))
            return .result(value: todo, dialog: dialog(.failed, direction: direction, title: todo.title))
        }

        let result: ToggleTodoMutationResult
        do {
            result = try ToggleTodoMutation.apply(
                todoID: todo.id,
                context: context,
                direction: direction
            )
        } catch let error as ToggleTodoMutationError {
            VoiceTodoLog.intent.error("intent.\(operation, privacy: .public).\(error.stage.rawValue, privacy: .public)_failed id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt)) error=\(VoiceTodoLog.errorSummary(error.underlying), privacy: .public)")
            Telemetry.record(.intentFailed(operation: operation, stage: error.stage.rawValue))
            return .result(value: todo, dialog: dialog(.failed, direction: direction, title: todo.title))
        } catch {
            VoiceTodoLog.intent.error("intent.\(operation, privacy: .public).unknown_failed id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt)) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            Telemetry.record(.intentFailed(operation: operation, stage: "unknown"))
            return .result(value: todo, dialog: dialog(.failed, direction: direction, title: todo.title))
        }

        switch result {
        case let .toggled(recurrence, isCompleted):
            VoiceTodoLog.intent.info("intent.\(operation, privacy: .public).success id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public) recurrence=\(recurrence) isCompleted=\(isCompleted) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")
            await IntentTodoWriter.didWrite(changedTodoIDs: [todo.id], context: context)
            // Siri 跑在 App 进程,但写库走独立 ModelContext,不走活着的 TodoStore
            // → $todos 不发布 → 通知不对账(与 widget 同一类洞),这里就地局部对账:
            // 完成 → 撤销已排提醒;恢复 → 按最新状态补排。
            // App 进程直接读 standard 的总开关本体,无需镜像。
            await IntentNotificationReconciler.reconcile(
                todoID: todo.id,
                context: context,
                enabled: AppGroupConfig.notificationsEnabledInStandard(),
                port: UNNotificationPort()
            )
            let updated = refreshedEntity(todoID: todo.id, context: context) ?? todo
            return .result(value: updated, dialog: dialog(.success, direction: direction, title: updated.title))
        case .notFound:
            VoiceTodoLog.intent.warning("intent.\(operation, privacy: .public).not_found id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public)")
            return .result(value: todo, dialog: "siri.complete.not_found")
        case .nonOccurringToday:
            VoiceTodoLog.intent.info("intent.\(operation, privacy: .public).non_occurring id=\(intentID, privacy: .public) todoID=\(todo.id.uuidString, privacy: .public)")
            return .result(value: todo, dialog: "siri.complete.non_occurring")
        }
    }

    private enum Outcome {
        case success
        case failed
    }

    private static func dialog(_ outcome: Outcome, direction: ToggleTodoMutation.Direction, title: String) -> IntentDialog {
        switch (outcome, direction) {
        case (.success, .uncomplete): return "siri.reopen.success \(title)"
        case (.failed, .uncomplete): return "siri.reopen.failed"
        case (.success, _): return "siri.complete.success \(title)"
        case (.failed, _): return "siri.complete.failed"
        }
    }

    /// 写库后重读,让输出值反映最新完成态(重复任务的今日完成态由工厂补算)。
    private static func refreshedEntity(todoID: UUID, context: ModelContext) -> TodoEntity? {
        do {
            guard let item = try IntentTodoWriter.fetch(todoID: todoID, context: context) else { return nil }
            return TodoEntityFactory.entities(from: [item], context: context).first
        } catch {
            VoiceTodoLog.intent.error("intent.completion.refetch_failed todoID=\(todoID.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return nil
        }
    }
}
