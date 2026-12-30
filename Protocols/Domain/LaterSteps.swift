import Foundation

/// 「稍后」大任务的一步。
struct LaterStep: Codable, Hashable, Sendable {
    var title: String
    /// 拿进今天时建的那条待办。nil = 还没拿出来过。
    var taskID: UUID?
    var isDone: Bool

    init(title: String, taskID: UUID? = nil, isDone: Bool = false) {
        self.title = title
        self.taskID = taskID
        self.isDone = isDone
    }

    private enum CodingKeys: String, CodingKey {
        case title = "t"
        case taskID = "id"
        case isDone = "done"
    }
}

/// 原任务上的步骤清单,存在 `TodoItem.stepPlanRaw`(JSON)。
///
/// 拿进今天的那一步是一条普通待办,`parentTodoId` 指向原任务,并登记在这里的 `taskID` 上。
/// **只有登记过的才算步骤任务**:复盘「拆小」(`splitTodo`)建出来的子任务同样带
/// `parentTodoId`,但不在清单里,不受本文件任何规则影响。
struct LaterStepPlan: Codable, Hashable, Sendable {
    /// 原任务的完成状态该怎么跟着变。
    enum ParentChange: Equatable, Sendable {
        case none
        /// 所有步骤都做完了。
        case complete
        /// 之前全做完、现在有一步被取消勾选。
        case reopen
    }

    private var version = 1
    /// AI 判断这件事已经够小、不用拆。此时 `steps` 为空。
    var isSmall: Bool
    var steps: [LaterStep]

    init(steps: [LaterStep], isSmall: Bool = false) {
        self.steps = steps
        self.isSmall = isSmall
    }

    private enum CodingKeys: String, CodingKey {
        case version = "v"
        case isSmall = "small"
        case steps
    }

    // MARK: 存取

    /// 解不开的内容当作没有步骤:步骤任务会露出来当普通待办,不丢数据。
    init?(raw: String?) {
        guard let raw, let plan = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)) else { return nil }
        self = plan
    }

    /// 存库用的 JSON。
    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    // MARK: 查询

    var doneCount: Int { steps.count { $0.isDone } }
    /// 下一步(第一个没做完的)在 `steps` 里的位置。
    var nextIndex: Int? { steps.firstIndex { !$0.isDone } }
    var nextStep: LaterStep? { nextIndex.map { steps[$0] } }
    var isAllDone: Bool { !steps.isEmpty && steps.allSatisfy(\.isDone) }

    func index(ofTask id: UUID) -> Int? {
        steps.firstIndex { $0.taskID == id }
    }

    // MARK: 变更

    /// 把选中的步骤提到没做完的最前面,并登记它对应的待办。
    /// - Returns: 该步骤的新位置;选的步骤不存在或已做完时返回 nil,清单不变。
    @discardableResult
    mutating func take(stepAt index: Int, as taskID: UUID) -> Int? {
        guard steps.indices.contains(index), !steps[index].isDone else { return nil }
        var step = steps.remove(at: index)
        step.taskID = taskID
        let position = nextIndex ?? steps.count
        steps.insert(step, at: position)
        return position
    }

    /// 步骤任务勾选或取消勾选后同步清单。
    /// - Parameter parentIsCompleted: 原任务当前是否已完成。
    /// - Returns: 原任务该怎么跟着变。用户自己勾掉的原任务不会被改回未完成。
    mutating func setDone(_ isDone: Bool, task id: UUID, parentIsCompleted: Bool) -> ParentChange {
        guard let index = index(ofTask: id) else { return .none }
        let wasAllDone = isAllDone
        steps[index].isDone = isDone
        if isAllDone, !parentIsCompleted { return .complete }
        if wasAllDone, !isAllDone, parentIsCompleted { return .reopen }
        return .none
    }
}

/// 步骤任务卡片第二行「原任务 · 1/3」的内容。
struct LaterStepBadge: Hashable, Sendable {
    let parentTitle: String
    let position: Int
    let total: Int
}

/// 「稍后大任务一次只拿一步」的显示规则。见 docs/later-one-step-task.md §1。
enum LaterSteps {
    /// 原任务和拿出来的那一步,同一时间只露一个。返回该藏的 id。
    ///
    /// 看每一条没做完的步骤任务:
    /// - 日期是今天或以后:藏原任务,露步骤。
    /// - 日期已过,或没有日期:藏步骤,露原任务。
    ///
    /// 「第二天自动收回」「把步骤移到稍后 / 明天」都由这一条推出来,没有定时任务。
    ///
    /// - Parameters:
    ///   - today: 语义今天(`DayClock.startOfUserDay` 折算后的那一天)。
    ///   - stillInPlace: 刚勾掉、还留在原位播动画的 id。期间原任务先别冒出来。
    static func hiddenIDs(
        in todos: [TodoItemData],
        today: Date,
        stillInPlace: Set<UUID> = [],
        calendar: Calendar = .current
    ) -> Set<UUID> {
        let candidates = todos.filter {
            $0.parentTodoId != nil
                && (!$0.isCompleted || stillInPlace.contains($0.id))
                && $0.abandonedAt == nil
                && $0.recurrenceRule == nil
        }
        guard !candidates.isEmpty else { return [] }

        let plans = activePlans(in: todos, for: Set(candidates.compactMap(\.parentTodoId)))
        let todayStart = calendar.startOfDay(for: today)
        var hidden = Set<UUID>()
        for task in candidates {
            guard let parentID = task.parentTodoId,
                  let plan = plans[parentID],
                  plan.index(ofTask: task.id) != nil else { continue }
            if let due = task.dueDate, calendar.startOfDay(for: due) >= todayStart {
                hidden.insert(parentID)
            } else {
                hidden.insert(task.id)
            }
        }
        return hidden
    }

    /// 每条步骤任务对应的「原任务 · 1/3」。已完成的步骤也给。
    static func badges(in todos: [TodoItemData]) -> [UUID: LaterStepBadge] {
        let parentIDs = Set(todos.compactMap(\.parentTodoId))
        guard !parentIDs.isEmpty else { return [:] }
        var badges: [UUID: LaterStepBadge] = [:]
        for parent in todos where parentIDs.contains(parent.id) {
            guard let plan = LaterStepPlan(raw: parent.stepPlanRaw) else { continue }
            for (index, step) in plan.steps.enumerated() {
                guard let taskID = step.taskID else { continue }
                badges[taskID] = LaterStepBadge(
                    parentTitle: parent.title,
                    position: index + 1,
                    total: plan.steps.count
                )
            }
        }
        return badges
    }

    /// 还在进行中的原任务的步骤清单。已完成、已划掉、改成重复任务的不算。
    private static func activePlans(in todos: [TodoItemData], for ids: Set<UUID>) -> [UUID: LaterStepPlan] {
        var plans: [UUID: LaterStepPlan] = [:]
        for todo in todos where ids.contains(todo.id) {
            guard !todo.isCompleted, todo.abandonedAt == nil, todo.recurrenceRule == nil else { continue }
            plans[todo.id] = LaterStepPlan(raw: todo.stepPlanRaw)
        }
        return plans
    }
}
