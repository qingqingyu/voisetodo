import XCTest
import Foundation
#if canImport(VoiceTodoProtocols)
@testable import VoiceTodoProtocols
#else
@testable import VoiceTodo
#endif

/// 「稍后大任务一次只拿一步」的规则测试(docs/later-one-step-task.md §1.2–1.4)。
final class LaterStepsTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let today = Date(timeIntervalSince1970: 1_793_318_400) // 2026-10-30 00:00 UTC

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: today)!
    }

    private func pair(
        stepDue: Date?,
        configure: (inout TodoItemData, inout TodoItemData) -> Void = { _, _ in }
    ) throws -> (parent: TodoItemData, step: TodoItemData) {
        var step = TodoItemData(title: "导到电脑", dueDate: stepDue)
        let plan = LaterStepPlan(steps: [
            LaterStep(title: "导到电脑", taskID: step.id),
            LaterStep(title: "筛掉废片")
        ])
        var parent = TodoItemData(title: "整理旧照片", stepPlanRaw: try plan.encoded())
        step.parentTodoId = parent.id
        configure(&parent, &step)
        return (parent, step)
    }

    private func hidden(_ todos: [TodoItemData], stillInPlace: Set<UUID> = []) -> Set<UUID> {
        LaterSteps.hiddenIDs(in: todos, today: today, stillInPlace: stillInPlace, calendar: calendar)
    }

    // MARK: - 藏谁露谁

    func testStepDueTodayOrLaterHidesParent() throws {
        for offset in [0, 1, 30] {
            let (parent, step) = try pair(stepDue: day(offset))
            XCTAssertEqual(hidden([parent, step]), [parent.id], "offset=\(offset)")
        }
    }

    func testStepWithTimeTodayHidesParent() throws {
        let (parent, step) = try pair(stepDue: today.addingTimeInterval(3_600))
        XCTAssertEqual(hidden([parent, step]), [parent.id])
    }

    func testOverdueOrUndatedStepIsHiddenAndParentComesBack() throws {
        for due in [day(-1), nil] {
            let (parent, step) = try pair(stepDue: due)
            XCTAssertEqual(hidden([parent, step]), [step.id])
        }
    }

    func testCompletedStepHidesNothingExceptWhileStillInPlace() throws {
        let (parent, step) = try pair(stepDue: today) { $1.isCompleted = true }
        XCTAssertEqual(hidden([parent, step]), [])
        XCTAssertEqual(hidden([parent, step], stillInPlace: [step.id]), [parent.id])
    }

    func testInactiveParentNeverHidesItsStep() throws {
        let changes: [(inout TodoItemData, inout TodoItemData) -> Void] = [
            { parent, _ in parent.isCompleted = true },
            { parent, _ in parent.abandonedAt = Date() },
            { parent, _ in parent.recurrenceRule = RecurrenceRule(frequency: .daily) },
            { parent, _ in parent.stepPlanRaw = nil },
            { parent, _ in parent.stepPlanRaw = "{坏的" }
        ]
        for (index, change) in changes.enumerated() {
            let (parent, step) = try pair(stepDue: day(-1), configure: change)
            XCTAssertEqual(hidden([parent, step]), [], "case \(index)")
        }
    }

    func testRecurringOrAbandonedStepIsLeftAlone() throws {
        let recurring = try pair(stepDue: today) { $1.recurrenceRule = RecurrenceRule(frequency: .daily) }
        XCTAssertEqual(hidden([recurring.parent, recurring.step]), [])
        let abandoned = try pair(stepDue: today) { $1.abandonedAt = Date() }
        XCTAssertEqual(hidden([abandoned.parent, abandoned.step]), [])
    }

    /// 复盘「拆小」建的子任务也带 parentTodoId。原任务被撤销恢复后,它们不能被当成步骤藏掉。
    func testChildNotListedInPlanIsNotAStep() throws {
        let (parent, step) = try pair(stepDue: day(1))
        let reviewChild = TodoItemData(title: "复盘拆出来的", parentTodoId: parent.id)
        XCTAssertEqual(hidden([parent, step, reviewChild]), [parent.id])
        XCTAssertEqual(hidden([parent, reviewChild]), [])
    }

    // MARK: - 步骤清单

    func testPlanRoundTripsAndRejectsBrokenJSON() throws {
        let plan = LaterStepPlan(steps: [LaterStep(title: "一", taskID: UUID(), isDone: true), LaterStep(title: "二")])
        XCTAssertEqual(LaterStepPlan(raw: try plan.encoded()), plan)
        let small = LaterStepPlan(steps: [], isSmall: true)
        XCTAssertEqual(LaterStepPlan(raw: try small.encoded()), small)
        XCTAssertNil(LaterStepPlan(raw: nil))
        XCTAssertNil(LaterStepPlan(raw: ""))
        XCTAssertNil(LaterStepPlan(raw: "[1]"))
    }

    func testTakeMovesChosenStepBeforeOtherOpenSteps() {
        var plan = LaterStepPlan(steps: [
            LaterStep(title: "一", isDone: true), LaterStep(title: "二"), LaterStep(title: "三")
        ])
        let id = UUID()
        XCTAssertEqual(plan.take(stepAt: 2, as: id), 1)
        XCTAssertEqual(plan.steps.map(\.title), ["一", "三", "二"])
        XCTAssertEqual(plan.nextStep?.taskID, id)
        XCTAssertNil(plan.take(stepAt: 0, as: UUID()), "做完的步骤不能再拿")
        XCTAssertNil(plan.take(stepAt: 9, as: UUID()))
    }

    func testBadgesUseParentTitleAndPosition() throws {
        let (parent, step) = try pair(stepDue: today)
        XCTAssertEqual(
            LaterSteps.badges(in: [parent, step]),
            [step.id: LaterStepBadge(parentTitle: "整理旧照片", position: 1, total: 2)]
        )
        XCTAssertEqual(LaterSteps.badges(in: [TodoItemData(title: "普通")]), [:])
    }

    func testParentFollowsLastStepButNotUsersOwnCheck() {
        let first = UUID(), second = UUID()
        var plan = LaterStepPlan(steps: [LaterStep(title: "一", taskID: first), LaterStep(title: "二", taskID: second)])
        XCTAssertEqual(plan.setDone(true, task: first, parentIsCompleted: false), .none)
        XCTAssertEqual(plan.setDone(true, task: second, parentIsCompleted: false), .complete)
        XCTAssertEqual(plan.setDone(false, task: second, parentIsCompleted: true), .reopen)
        // 用户自己勾掉了原任务(步骤没全做完):取消勾选其中一步,原任务不动。
        XCTAssertEqual(plan.setDone(false, task: first, parentIsCompleted: true), .none)
        XCTAssertEqual(plan.setDone(true, task: UUID(), parentIsCompleted: false), .none)
    }

    // MARK: - 随机操作

    /// 固定种子跑 6 万次随机操作,每一步都检查:原任务和步骤不会都看不见、不会同时出现、
    /// 过期的步骤不露在外面、步骤的完成状态和任务一致。
    func testRandomOperationsKeepExactlyOneVisible() throws {
        var random = SeededGenerator(state: 20_261_225)
        for _ in 0..<2_000 {
            var world = try World(stepCount: Int.random(in: 1...4, using: &random), today: today, calendar: calendar)
            var log: [String] = []
            for _ in 0..<30 {
                log.append(try world.randomOperation(using: &random))
                if let problem = world.problem() {
                    return XCTFail("\(problem):\(log.suffix(8).joined(separator: " → "))")
                }
            }
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 内存里的小世界。收尾动作与 `LaterStepLinkage` 一一对应,数据库版本由 LaterStepStoreTests 覆盖。
private struct World {
    let parentID: UUID
    var todos: [UUID: TodoItemData]
    var today: Date
    let calendar: Calendar

    init(stepCount: Int, today: Date, calendar: Calendar) throws {
        let plan = LaterStepPlan(steps: (0..<stepCount).map { LaterStep(title: "\($0)") })
        let parent = TodoItemData(title: "大任务", stepPlanRaw: try plan.encoded())
        let other = TodoItemData(title: "普通任务")
        parentID = parent.id
        todos = [parent.id: parent, other.id: other]
        self.today = today
        self.calendar = calendar
    }

    var parent: TodoItemData? { todos[parentID] }
    var plan: LaterStepPlan? { LaterStepPlan(raw: parent?.stepPlanRaw) }
    var isActive: Bool { parent.map { !$0.isCompleted && $0.abandonedAt == nil } ?? false }
    var hidden: Set<UUID> { LaterSteps.hiddenIDs(in: Array(todos.values), today: today, calendar: calendar) }
    var openSteps: [TodoItemData] {
        todos.values.filter { $0.parentTodoId == parentID && !$0.isCompleted && $0.abandonedAt == nil }
    }

    mutating func randomOperation(using random: inout SeededGenerator) throws -> String {
        let hidden = hidden
        let visible = todos.values
            .filter { !hidden.contains($0.id) && $0.abandonedAt == nil }
            .map(\.id)
            .sorted { $0.uuidString < $1.uuidString }
        let target = visible.randomElement(using: &random)
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<34:
            guard isActive, !hidden.contains(parentID), let plan,
                  let index = plan.steps.indices.filter({ !plan.steps[$0].isDone }).randomElement(using: &random)
            else { return "-" }
            try take(index)
            return "拿第 \(index) 步"
        case 34..<64:
            guard let target else { return "-" }
            try toggle(target)
            return "勾 \(todos[target]?.title ?? "?")"
        case 64..<76:
            today = calendar.date(byAdding: .day, value: 1, to: today)!
            return "过一天"
        case 76..<90:
            guard let target, todos[target]?.isCompleted == false else { return "-" }
            let due = Bool.random(using: &random) ? nil : calendar.date(byAdding: .day, value: 1, to: today)
            todos[target]?.dueDate = due
            return due == nil ? "移到稍后" : "移到明天"
        case 90..<95:
            guard let target, target != parentID else { return "-" }
            todos[target] = nil
            return "删除"
        case 95..<98:
            guard isActive, !hidden.contains(parentID), plan?.doneCount == 0 else { return "-" }
            closeOpenSteps()
            todos[parentID]?.stepPlanRaw = try LaterStepPlan(steps: [LaterStep(title: "新一"), LaterStep(title: "新二")]).encoded()
            return "换一批"
        default:
            guard parent != nil else { return "-" }
            todos[parentID]?.abandonedAt = today
            closeOpenSteps()
            return "不做了"
        }
    }

    private mutating func take(_ index: Int) throws {
        guard var plan else { return }
        let taskID: UUID
        if let old = plan.steps[index].taskID, openSteps.contains(where: { $0.id == old }) {
            taskID = old
            todos[old]?.dueDate = today
        } else {
            let task = TodoItemData(title: plan.steps[index].title, dueDate: today, parentTodoId: parentID)
            taskID = task.id
            todos[task.id] = task
        }
        plan.take(stepAt: index, as: taskID)
        todos[parentID]?.stepPlanRaw = try plan.encoded()
    }

    private mutating func toggle(_ id: UUID) throws {
        todos[id]?.isCompleted.toggle()
        guard let item = todos[id] else { return }
        if item.parentTodoId == parentID, var plan, let parent {
            let change = plan.setDone(item.isCompleted, task: id, parentIsCompleted: parent.isCompleted)
            todos[parentID]?.stepPlanRaw = try plan.encoded()
            if parent.abandonedAt == nil, change != .none {
                todos[parentID]?.isCompleted = change == .complete
                if change == .complete { closeOpenSteps() }
            }
        } else if id == parentID, item.isCompleted {
            closeOpenSteps()
        }
    }

    private mutating func closeOpenSteps() {
        guard let plan else { return }
        for step in openSteps where plan.index(ofTask: step.id) != nil { todos[step.id] = nil }
    }

    func problem() -> String? {
        let hidden = hidden
        if isActive, let plan {
            let shown = openSteps.filter { plan.index(ofTask: $0.id) != nil && !hidden.contains($0.id) }
            if hidden.contains(parentID), shown.isEmpty { return "原任务和步骤都看不见" }
            if !hidden.contains(parentID), !shown.isEmpty { return "原任务和步骤同时出现" }
            if shown.contains(where: { ($0.dueDate ?? .distantPast) < today }) { return "过期的步骤露在外面" }
        }
        for step in plan?.steps ?? [] {
            if let id = step.taskID, let task = todos[id], task.isCompleted != step.isDone { return "步骤和任务的完成状态对不上" }
        }
        if todos.values.contains(where: { $0.parentTodoId == nil && $0.id != parentID && hidden.contains($0.id) }) {
            return "普通任务被藏"
        }
        return nil
    }
}
