import AppIntents
import Foundation
import SwiftData

/// 快捷指令 / Apple Intelligence:按结构化字段新建一条待办(**不经过 AI**)。
///
/// 与 `AddTodoIntent` 的分工:
/// - `AddTodoIntent` 收一句自然语言,经 AI 拆成多条(消耗 AI 额度、需要 AI 处理同意);
/// - 本 intent 收已经结构化好的标题/日期/优先级——调用方(快捷指令里用户自己填、
///   或 Apple Intelligence 这类 Agent 已经理解完语义)不需要我们再解析,所以不调 AI、
///   不占额度、不需要 AI 同意。和用户在 App 里手动改字段同性质。
///
/// 没有注册 Siri 短语:String 参数不能进短语,而「用 VoiceTodo 记录…」已经是 AddTodoIntent,
/// 两个都注册会让 Siri 分不清。本 intent 面向快捷指令 App 与 Agent 调用。
struct CreateTodoIntent: AppIntent {
    static var title: LocalizedStringResource = "siri.create.title"
    static var description = IntentDescription("intent.create.description")
    static var openAppWhenRun: Bool = false

    // 不叫 `title`:避免与 AppIntent 的 `static var title` 同名造成阅读混淆。
    @Parameter(title: "siri.create.param.title")
    var todoTitle: String

    /// 只选日期时(快捷指令传来当天 00:00)按全天待办处理,见 `CreateTodoDraft.hasExplicitTime`。
    @Parameter(title: "siri.create.param.due_date")
    var dueDate: Date?

    @Parameter(title: "siri.create.param.priority", default: Priority.normal)
    var priority: Priority

    @Parameter(title: "siri.create.param.category", default: TodoCategory.other)
    var category: TodoCategory

    @Parameter(title: "siri.create.param.notes")
    var notes: String?

    static var parameterSummary: some ParameterSummary {
        Summary("siri.create.summary \(\.$todoTitle)") {
            \.$dueDate
            \.$priority
            \.$category
            \.$notes
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let intentID = VoiceTodoLog.makeID("create-intent")
        let startedAt = Date()

        guard let draft = CreateTodoDraft.make(
            title: todoTitle,
            notes: notes,
            dueDate: dueDate,
            priority: priority,
            category: category,
            defaultReminderOffset: ReminderOffsetConfig.effectiveDefaultOffset(),
            localeIdentifier: Locale.current.identifier
        ) else {
            VoiceTodoLog.intent.info("intent.create.empty_title id=\(intentID, privacy: .public)")
            throw $todoTitle.needsValueError("siri.create.ask_title")
        }
        VoiceTodoLog.intent.info("intent.create.start id=\(intentID, privacy: .public) hasDueDate=\(draft.dueDate != nil) hasDueTime=\(draft.hasDueTime) \(VoiceTodoLog.textSummary(draft.title), privacy: .public)")

        let context: ModelContext
        do {
            context = ModelContext(try AppGroupModelContainerProvider.writable())
        } catch {
            VoiceTodoLog.intent.error("intent.create.container_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            Telemetry.record(.intentFailed(operation: "create", stage: "container"))
            throw TodoIntentError.storageUnavailable
        }

        let item = TodoItem.from(draft)
        do {
            item.sortOrder = try IntentTodoWriter.topSortOrder(context: context)
            context.insert(item)
            try context.save()
        } catch {
            VoiceTodoLog.intent.error("intent.create.save_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            Telemetry.record(.intentFailed(operation: "create", stage: "save"))
            throw TodoIntentError.saveFailed
        }

        await IntentTodoWriter.didWrite(changedTodoIDs: [item.id], context: context)
        // 有钟点的待办就地排提醒(同 AddTodoIntent:不开 App 也要按时响)。
        await IntentNotificationReconciler.reconcile(
            todoID: item.id,
            context: context,
            enabled: AppGroupConfig.notificationsEnabledInStandard(),
            port: UNNotificationPort()
        )
        Telemetry.record(.todoSaved(source: .intentCreate, count: 1))
        VoiceTodoLog.intent.info("intent.create.success id=\(intentID, privacy: .public) todoID=\(item.id.uuidString, privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")

        let entity = TodoEntity(from: item.toData())
        return .result(value: entity, dialog: "siri.create.success \(entity.title)")
    }
}

/// 结构化字段 → 待办 DTO(纯函数,单测覆盖)。
enum CreateTodoDraft {
    /// - Returns: 标题去空白后为空时返回 nil(调用方追问标题)。
    static func make(
        title: String,
        notes: String?,
        dueDate: Date?,
        priority: Priority,
        category: TodoCategory,
        defaultReminderOffset: Int?,
        localeIdentifier: String,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> TodoItemData? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTime = dueDate.map { hasExplicitTime($0, calendar: calendar) } ?? false
        let normalizedDueDate = dueDate.map { hasTime ? $0 : calendar.startOfDay(for: $0) }

        return TodoItemData(
            title: trimmedTitle,
            detail: (trimmedNotes?.isEmpty ?? true) ? nil : trimmedNotes,
            dueHint: nil,
            dueDate: normalizedDueDate,
            hasDueTime: hasTime,
            priority: priority,
            category: category,
            // 提前提醒只对有钟点的待办有意义(与 ExtractedTodo.backfilledDefaultReminderOffset 同口径)。
            reminderOffsetMinutes: hasTime ? defaultReminderOffset : nil,
            createdAt: now,
            localeIdentifier: localeIdentifier,
            extractionOutcome: .parsed,
            source: .voice
        )
    }

    /// 是否带明确钟点。快捷指令的日期参数在只选日期时传来当天 00:00,
    /// 所以 00:00 一律按「只给了日期」处理(代价:真想定在午夜 0 点的待办会变成全天,可接受)。
    static func hasExplicitTime(_ date: Date, calendar: Calendar = .current) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) != 0 || (components.minute ?? 0) != 0
    }
}
