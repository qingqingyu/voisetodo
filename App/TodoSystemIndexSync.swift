import AppIntents
import Combine
import CoreSpotlight
import Foundation
import SwiftData

/// 聚焦索引的可注入端口。生产走 `SpotlightTodoIndexer`;UI 测试 / 单测注入 no-op 或 spy。
protocol TodoEntityIndexing {
    func index(_ entities: [TodoEntity]) async throws
    func remove(ids: [UUID]) async throws
}

/// 生产端口:系统聚焦索引(CoreSpotlight 的 App Entity 索引,iOS 18+)。
/// 写进去的待办可以在 Spotlight 里搜到,点开走 `OpenTodoIntent`;Apple Intelligence 也用这份索引按语义找实体。
/// 用户可在 设置 → Siri → VoiceTodo 里关掉「在搜索中显示内容」,系统层面生效,App 不需要自己的开关。
struct SpotlightTodoIndexer: TodoEntityIndexing {
    func index(_ entities: [TodoEntity]) async throws {
        guard !entities.isEmpty else { return }
        try await CSSearchableIndex.default().indexAppEntities(entities)
    }

    func remove(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await CSSearchableIndex.default().deleteAppEntities(identifiedBy: ids, ofType: TodoEntity.self)
    }
}

/// UI 测试用:不碰系统索引。
struct NoopTodoIndexer: TodoEntityIndexing {
    func index(_ entities: [TodoEntity]) async throws {}
    func remove(ids: [UUID]) async throws {}
}

/// 索引计划(纯函数,单测覆盖)。
///
/// 只索引**未完成且未划掉**的待办:已完成的留在索引里只会污染搜索结果。
/// 指纹只含会出现在索引内容里的字段,拖动排序之类的改动不触发重建。
enum TodoSpotlightPlanner {
    struct Fingerprint: Equatable {
        let title: String
        let detail: String?
        let dueDate: Date?
        let hasDueTime: Bool
        let timeBucket: TimeBucket?
        let recurrenceRule: RecurrenceRule?
        let dueHint: String?
        let priority: Priority
        let category: TodoCategory

        init(_ todo: TodoItemData) {
            title = todo.title
            detail = todo.detail
            dueDate = todo.dueDate
            hasDueTime = todo.hasDueTime
            timeBucket = todo.timeBucket
            recurrenceRule = todo.recurrenceRule
            dueHint = todo.dueHint
            priority = todo.priority
            category = todo.category
        }
    }

    struct Plan: Equatable {
        /// 需要(重新)写入索引的待办。
        let toIndex: [TodoItemData]
        /// 需要从索引移除的 ID。
        let toRemove: [UUID]
        /// 本次同步后「应当在索引里」的快照。
        let snapshot: [UUID: Fingerprint]

        var isEmpty: Bool { toIndex.isEmpty && toRemove.isEmpty }
    }

    static func isIndexable(_ todo: TodoItemData) -> Bool {
        !todo.isCompleted && todo.abandonedAt == nil
    }

    /// - Parameters:
    ///   - previous: 本次启动内上一次同步后的快照;nil = 本次启动还没同步过
    ///     (此时全量重写,并用 `persistedIndexedIDs` 清掉上次启动后变得不该在索引里的条目——
    ///     例如在 Widget 里完成、或 App 没运行时被删的待办)。
    ///   - persistedIndexedIDs: 上次启动持久化的「已在索引里」ID 集合,只在首次同步时使用。
    ///   - current: 当前全部待办(`TodoStore.todos`,含全部未完成项)。
    static func plan(
        previous: [UUID: Fingerprint]?,
        persistedIndexedIDs: Set<UUID>,
        current: [TodoItemData]
    ) -> Plan {
        var snapshot: [UUID: Fingerprint] = [:]
        var toIndex: [TodoItemData] = []
        for todo in current where isIndexable(todo) && snapshot[todo.id] == nil {
            let fingerprint = Fingerprint(todo)
            snapshot[todo.id] = fingerprint
            if previous?[todo.id] != fingerprint {
                toIndex.append(todo)
            }
        }
        let previouslyIndexed = previous.map { Set($0.keys) } ?? persistedIndexedIDs
        let toRemove = previouslyIndexed
            .subtracting(snapshot.keys)
            .sorted { $0.uuidString < $1.uuidString }
        return Plan(toIndex: toIndex, toRemove: toRemove, snapshot: snapshot)
    }
}

/// 聚焦索引与 Siri 短语参数的执行入口(App 内同步与 intent 写库共用)。
enum TodoSystemIndex {
    /// intent 路径用的端口(intent 在 App 进程里执行)。
    static var indexer: TodoEntityIndexing = SpotlightTodoIndexer()

    /// intent 写库后调用:按最新落库状态逐条决定写入还是移除,并刷新 Siri 短语参数。
    /// 主 App 回前台后 `TodoSystemIndexSync` 会再做一次全量对账,这里只为让改动立刻生效。
    static func todosDidChange(ids: [UUID], deletedIDs: [UUID], context: ModelContext) async {
        var toIndex: [TodoEntity] = []
        var toRemove = deletedIDs
        if !ids.isEmpty {
            // 谓词里用数组(与 TodoQueryActor 同写法),去重后再查。
            let targetIDs = Array(Set(ids))
            let descriptor = FetchDescriptor<TodoItem>(
                predicate: #Predicate { targetIDs.contains($0.id) }
            )
            do {
                let items = try context.fetch(descriptor)
                for item in items {
                    let data = item.toData()
                    if TodoSpotlightPlanner.isIndexable(data) {
                        toIndex.append(TodoEntity(from: data))
                    } else {
                        toRemove.append(item.id)
                    }
                }
                // 查不到的(已被删)也从索引移除。
                let foundIDs = Set(items.map(\.id))
                toRemove.append(contentsOf: targetIDs.filter { !foundIDs.contains($0) })
            } catch {
                VoiceTodoLog.intent.error("index.intent.fetch_failed count=\(ids.count) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        await apply(index: toIndex, remove: toRemove, indexer: indexer)
        refreshShortcutParameters()
    }

    /// 执行一次索引变更。失败只记日志(索引是锦上添花,不能让写库路径失败)。
    /// - Returns: 移除失败的 ID(调用方留着下次重试)。
    @discardableResult
    static func apply(index entities: [TodoEntity], remove ids: [UUID], indexer: TodoEntityIndexing) async -> Set<UUID> {
        var failedRemovals: Set<UUID> = []
        if !ids.isEmpty {
            do {
                try await indexer.remove(ids: ids)
            } catch {
                failedRemovals = Set(ids)
                VoiceTodoLog.app.error("index.remove_failed count=\(ids.count) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        if !entities.isEmpty {
            do {
                try await indexer.index(entities)
            } catch {
                VoiceTodoLog.app.error("index.index_failed count=\(entities.count) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        if !ids.isEmpty || !entities.isEmpty {
            VoiceTodoLog.app.info("index.applied indexed=\(entities.count) removed=\(ids.count) failedRemovals=\(failedRemovals.count)")
        }
        return failedRemovals
    }

    /// 让系统重新拉取 `TodoEntityQuery.suggestedEntities()`,更新带 `${todo}` 的 Siri 短语
    /// (「在 VoiceTodo 完成 买菜」)。不调用的话,短语里的待办名停留在系统上次拉取时的状态。
    static func refreshShortcutParameters() {
        VoiceTodoShortcuts.updateAppShortcutParameters()
    }
}

/// 监听待办变化,对账式维护聚焦索引与 Siri 短语参数(与 `TodoNotificationSync` 同模式)。
///
/// 订阅 `TodoStore.todos`:App 内增删改、Widget / intent 写回后回前台的刷新,都汇聚于此。
/// 首次同步(冷启动)全量重写一遍,之后只按指纹差量更新。
@MainActor
final class TodoSystemIndexSync: ObservableObject {
    /// 「已在索引里」的 ID 集合(跨启动),用于冷启动时清理 App 不在时变得不该在索引里的条目。
    static let persistedIDsKey = "spotlightIndexedTodoIDs"

    private let indexer: TodoEntityIndexing
    private let defaults: UserDefaults
    private var snapshot: [UUID: TodoSpotlightPlanner.Fingerprint]?
    /// 串行化各次 apply,保证索引最终状态与最后一次计划一致。
    private var applyChain: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init(store: TodoStore, indexer: TodoEntityIndexing, defaults: UserDefaults = .standard) {
        self.indexer = indexer
        self.defaults = defaults
        // 去抖:批量增删只触发一次对账;订阅即带出当前值做首次同步。
        store.$todos
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] todos in
                self?.sync(todos)
            }
            .store(in: &cancellables)
    }

    func sync(_ todos: [TodoItemData]) {
        let plan = TodoSpotlightPlanner.plan(
            previous: snapshot,
            persistedIndexedIDs: persistedIDs(),
            current: todos
        )
        snapshot = plan.snapshot
        guard !plan.isEmpty else { return }

        let indexer = self.indexer
        let previous = applyChain
        applyChain = Task { [weak self] in
            await previous?.value
            let failedRemovals = await TodoSystemIndex.apply(
                index: plan.toIndex.map { TodoEntity(from: $0) },
                remove: plan.toRemove,
                indexer: indexer
            )
            self?.savePersistedIDs(Set(plan.snapshot.keys).union(failedRemovals))
            TodoSystemIndex.refreshShortcutParameters()
        }
    }

    private func persistedIDs() -> Set<UUID> {
        let raw = defaults.stringArray(forKey: Self.persistedIDsKey) ?? []
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    private func savePersistedIDs(_ ids: Set<UUID>) {
        defaults.set(ids.map(\.uuidString), forKey: Self.persistedIDsKey)
    }
}
