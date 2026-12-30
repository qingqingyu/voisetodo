import AppIntents
import Foundation
import SwiftData

/// 让 Siri / 快捷指令能按 ID 或自然语言解析到具体某条 `TodoEntity`。
///
/// 三条路径:
/// - `entities(for:)`:按 ID 精确取(Shortcuts/Siri 内部传递已知引用、聚焦搜索结果回传)
/// - `suggestedEntities()`:候选列表(参数选择器、以及 App Shortcuts 短语里 `${todo}`
///   的取值来源——数据变化后由 `TodoSystemIndexSync` 调 `updateAppShortcutParameters()` 刷新)
/// - `entities(matching:)`:按标题匹配(用户说"完成 [买菜]"时定位"买菜"那条)
///
/// 遵循 `EntityStringQuery` 而不是只遵循 `EntityQuery`:`entities(matching:)` 是
/// `EntityStringQuery` 的协议要求,只遵循 `EntityQuery` 时这个方法只是个普通方法,
/// 系统不会调用它(此前的实现正是这样,按名字搜索从未生效)。
///
/// 三条路径都走 `AppGroupModelContainerProvider.readOnly()` + 临时 `ModelContext`。
/// 不走主 App 的 `TodoStore`,因为 AppIntent 可能运行在主 App 之外的进程上下文,
/// 并且主 App 的 `TodoStore` 是 `@MainActor`,无法在 EntityQuery 的 async 上下文里安全调用。
struct TodoEntityQuery: EntityStringQuery {
    /// Siri 候选 / 匹配结果的上限。过多会让 Siri 朗读冗长、snippet 渲染卡顿。
    static let resultLimit = 20
    /// 按名字匹配时扫描的候选上限:未完成的全量扫(待办清单通常远小于此),
    /// 已完成的只扫最近完成的一批(「恢复未完成」需要能搜到它们)。
    static let activeScanLimit = 500
    static let completedScanLimit = 200

    func entities(for identifiers: [UUID]) async throws -> [TodoEntity] {
        guard !identifiers.isEmpty else { return [] }
        let intentID = VoiceTodoLog.makeID("entity-fetch")
        VoiceTodoLog.intent.info("entity.fetch.start id=\(intentID, privacy: .public) count=\(identifiers.count)")

        guard let context = Self.makeReadOnlyContext(intentID: intentID, stage: "fetch") else { return [] }

        let targetIDs = Set(identifiers)
        let descriptor = FetchDescriptor<TodoItem>(
            predicate: #Predicate { targetIDs.contains($0.id) }
        )
        do {
            let items = try context.fetch(descriptor)
            VoiceTodoLog.intent.info("entity.fetch.success id=\(intentID, privacy: .public) matched=\(items.count)")
            return TodoEntityFactory.entities(from: items, context: context)
        } catch {
            VoiceTodoLog.intent.error("entity.fetch.failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return []
        }
    }

    func suggestedEntities() async throws -> [TodoEntity] {
        let intentID = VoiceTodoLog.makeID("entity-suggested")
        VoiceTodoLog.intent.info("entity.suggested.start id=\(intentID, privacy: .public)")

        guard let context = Self.makeReadOnlyContext(intentID: intentID, stage: "suggested") else { return [] }

        // 多拉一些再在内存里滤掉「没能识别」的原文条目:它们的标题是截断的整句转写,
        // 放进候选/短语里既读不顺也没人会这么叫它。(按名字匹配时仍然搜得到它们。)
        var descriptor = FetchDescriptor<TodoItem>(
            predicate: #Predicate { !$0.isCompleted && $0.abandonedAt == nil },
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        descriptor.fetchLimit = Self.resultLimit * 3
        do {
            let items = try context.fetch(descriptor)
                .filter { $0.extractionOutcome == .parsed }
                .prefix(Self.resultLimit)
            VoiceTodoLog.intent.info("entity.suggested.success id=\(intentID, privacy: .public) count=\(items.count)")
            return TodoEntityFactory.entities(from: Array(items), context: context)
        } catch {
            VoiceTodoLog.intent.error("entity.suggested.failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return []
        }
    }

    func entities(matching string: String) async throws -> [TodoEntity] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }
        let intentID = VoiceTodoLog.makeID("entity-match")
        VoiceTodoLog.intent.info("entity.match.start id=\(intentID, privacy: .public) queryLen=\(trimmed.count)")

        guard let context = Self.makeReadOnlyContext(intentID: intentID, stage: "match") else { return [] }

        // 标题匹配在内存里做:SwiftData #Predicate 的 contains 大小写敏感,
        // localizedStandardContains 在各存储后端行为不稳定;待办量级下全量拉未完成项没有压力。
        var activeDescriptor = FetchDescriptor<TodoItem>(
            predicate: #Predicate { !$0.isCompleted && $0.abandonedAt == nil },
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        activeDescriptor.fetchLimit = Self.activeScanLimit
        var completedDescriptor = FetchDescriptor<TodoItem>(
            predicate: #Predicate { $0.isCompleted && $0.abandonedAt == nil },
            sortBy: [SortDescriptor(\.completedAt, order: .reverse)]
        )
        completedDescriptor.fetchLimit = Self.completedScanLimit
        do {
            let items = try context.fetch(activeDescriptor) + context.fetch(completedDescriptor)
            let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let ranked = TodoEntityMatcher.rank(items.map { $0.toData() }, query: trimmed, limit: Self.resultLimit)
            let matched = ranked.compactMap { itemsByID[$0.id] }
            VoiceTodoLog.intent.info("entity.match.success id=\(intentID, privacy: .public) scanned=\(items.count) matched=\(matched.count)")
            return TodoEntityFactory.entities(from: matched, context: context)
        } catch {
            VoiceTodoLog.intent.error("entity.match.failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return []
        }
    }

    private static func makeReadOnlyContext(intentID: String, stage: String) -> ModelContext? {
        do {
            return ModelContext(try AppGroupModelContainerProvider.readOnly())
        } catch {
            VoiceTodoLog.intent.error("entity.\(stage, privacy: .public).container_failed id=\(intentID, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return nil
        }
    }
}
