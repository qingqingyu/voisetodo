import XCTest
import SwiftData
@testable import VoiceTodo

/// 「稍后大任务一次只拿一步」的数据库部分:拿一步、撤销、勾选联动、收尾。
/// 纯规则在 `LaterStepsTests`。
@MainActor
final class LaterStepStoreTests: XCTestCase {
    private struct ForcedFailure: Error {}

    private var modelContainer: ModelContainer!
    private var modelContext: ModelContext!
    private var sut: TodoStore!
    private var saveShouldFail = false
    private let today = Calendar.current.startOfDay(for: Date())

    override func setUp() async throws {
        try await super.setUp()
        saveShouldFail = false
        modelContainer = try ModelContainer(
            for: VoiceTodoSchema.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        modelContext = modelContainer.mainContext
        sut = TodoStore(
            modelContext: modelContext,
            saveAction: { [unowned self] context in
                if self.saveShouldFail { throw ForcedFailure() }
                try context.save()
            },
            forceMigration: true
        )
    }

    override func tearDown() {
        sut = nil
        modelContext = nil
        modelContainer = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func seedParent(steps: [String] = ["一", "二", "三"]) throws -> UUID {
        let parent = TodoItem(title: "大任务", priority: .high, category: .work, localeIdentifier: "zh-Hans")
        modelContext.insert(parent)
        try modelContext.save()
        try sut.saveStepPlan(LaterStepPlan(steps: steps.map { LaterStep(title: $0) }), for: parent.id)
        return parent.id
    }

    private func item(_ id: UUID) throws -> TodoItem? {
        try modelContext.fetch(FetchDescriptor<TodoItem>(predicate: #Predicate { $0.id == id })).first
    }

    private func plan(_ id: UUID) throws -> LaterStepPlan {
        try XCTUnwrap(LaterStepPlan(raw: item(id)?.stepPlanRaw))
    }

    private func update(_ id: UUID, dueDate: Date?) throws {
        let todo = try XCTUnwrap(sut.findTodo(by: id))
        try sut.updateFull(id, update: TodoDetailUpdate(
            title: todo.title, detail: todo.detail, category: nil, priority: nil,
            dueDate: dueDate, hasDueTime: false, timeBucket: nil, dueHint: nil, recurrenceRule: nil
        ))
    }

    // MARK: - 拿一步 / 撤销

    func testTakeStepCreatesTodayTaskAndKeepsParentAlive() throws {
        let parentID = try seedParent()
        let taken = try sut.takeStep(at: 1, of: parentID, on: today)

        let task = try XCTUnwrap(item(taken.taskID))
        XCTAssertTrue(taken.isNewTask)
        XCTAssertEqual(task.title, "二")
        XCTAssertEqual(task.dueDate, today)
        XCTAssertFalse(task.hasDueTime)
        XCTAssertEqual(task.category, .work)
        XCTAssertEqual(task.priority, .high)
        XCTAssertEqual(task.localeIdentifier, "zh-Hans")
        XCTAssertEqual(task.parentTodoId, parentID)

        XCTAssertNil(try item(parentID)?.abandonedAt)
        XCTAssertNotNil(try item(parentID)?.laterSince)
        XCTAssertEqual(try plan(parentID).steps.map(\.title), ["二", "一", "三"])
        XCTAssertEqual(LaterSteps.hiddenIDs(in: sut.todos, today: today), [parentID])
    }

    func testUndoRemovesNewTaskAndRestoresPlan() throws {
        let parentID = try seedParent()
        let before = try item(parentID)?.stepPlanRaw
        let taken = try sut.takeStep(at: 2, of: parentID, on: today)
        try sut.undoTakeStep(taken)

        XCTAssertNil(try item(taken.taskID))
        XCTAssertEqual(try item(parentID)?.stepPlanRaw, before)
        XCTAssertNil(try item(parentID)?.laterSince)
        XCTAssertEqual(LaterSteps.hiddenIDs(in: sut.todos, today: today), [])
    }

    func testUndoAfterStepIsDoneKeepsProgress() throws {
        let parentID = try seedParent()
        let taken = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.toggleComplete(taken.taskID)
        try sut.undoTakeStep(taken)
        XCTAssertNotNil(try item(taken.taskID))
        XCTAssertEqual(try plan(parentID).doneCount, 1)
    }

    func testTakingSameStepAgainReusesItsTask() throws {
        let parentID = try seedParent()
        let first = try sut.takeStep(at: 0, of: parentID, on: today)
        try update(first.taskID, dueDate: nil)
        XCTAssertEqual(LaterSteps.hiddenIDs(in: sut.todos, today: today), [first.taskID])

        try update(first.taskID, dueDate: today)
        let second = try sut.takeStep(at: 0, of: parentID, on: today)
        XCTAssertFalse(second.isNewTask)
        XCTAssertEqual(second.taskID, first.taskID)
        try sut.undoTakeStep(second)
        XCTAssertNotNil(try item(first.taskID), "撤销不能删掉原来就有的任务")
    }

    func testDeletedStepCanBeTakenAgain() throws {
        let parentID = try seedParent()
        let first = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.delete(first.taskID)
        let second = try sut.takeStep(at: 0, of: parentID, on: today)
        XCTAssertTrue(second.isNewTask)
        XCTAssertNotEqual(second.taskID, first.taskID)
    }

    func testTakeRejectsMissingDoneOrBrokenPlan() throws {
        let parentID = try seedParent(steps: ["一"])
        XCTAssertThrowsError(try sut.takeStep(at: 3, of: parentID, on: today))
        let taken = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.toggleComplete(taken.taskID)
        XCTAssertThrowsError(try sut.takeStep(at: 0, of: parentID, on: today))
        try item(parentID)?.stepPlanRaw = "{坏的"
        XCTAssertThrowsError(try sut.takeStep(at: 0, of: parentID, on: today))
    }

    func testFailedSaveLeavesNothingBehind() throws {
        let parentID = try seedParent()
        let before = try item(parentID)?.stepPlanRaw
        saveShouldFail = true
        XCTAssertThrowsError(try sut.takeStep(at: 0, of: parentID, on: today))
        XCTAssertEqual(try item(parentID)?.stepPlanRaw, before)
        XCTAssertEqual(try modelContext.fetchCount(FetchDescriptor<TodoItem>()), 1)
    }

    // MARK: - 勾选联动

    func testFinishingEveryStepCompletesParentAndUncheckReopensIt() throws {
        let parentID = try seedParent(steps: ["一", "二"])
        let first = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.toggleComplete(first.taskID)
        XCTAssertEqual(try item(parentID)?.isCompleted, false)

        let second = try sut.takeStep(at: 1, of: parentID, on: today)
        try sut.toggleComplete(second.taskID)
        XCTAssertEqual(try item(parentID)?.isCompleted, true)
        XCTAssertNotNil(try item(parentID)?.completedAt)
        XCTAssertEqual(sut.todos.first { $0.id == parentID }?.isCompleted, true, "列表里的原任务要一起刷新")

        try sut.toggleComplete(second.taskID)
        XCTAssertEqual(try item(parentID)?.isCompleted, false)
        XCTAssertNil(try item(parentID)?.completedAt)
    }

    /// 自己勾掉原任务后,再取消勾选其中一步:原任务和那一步都不能动。
    func testUncheckingStepOfManuallyCompletedParentDeletesNothing() throws {
        let parentID = try seedParent()
        let taken = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.toggleComplete(taken.taskID)
        try sut.toggleComplete(parentID)
        try sut.toggleComplete(taken.taskID)
        XCTAssertNotNil(try item(taken.taskID))
        XCTAssertEqual(try item(parentID)?.isCompleted, true)
    }

    func testWidgetToggleFollowsSameRule() throws {
        let parentID = try seedParent(steps: ["一"])
        let taken = try sut.takeStep(at: 0, of: parentID, on: today)
        _ = try ToggleTodoMutation.apply(todoID: taken.taskID, context: modelContext, today: today, completedAt: Date())
        XCTAssertEqual(try item(parentID)?.isCompleted, true)
    }

    // MARK: - 原任务收尾

    func testClosingParentRemovesItsOpenStep() throws {
        let closings: [(name: String, close: (UUID) throws -> Void)] = [
            ("完成", { try self.sut.toggleComplete($0) }),
            ("划掉", { try self.sut.abandon($0) }),
            ("删除", { try self.sut.delete($0) }),
            ("复盘拆小", { try self.sut.splitTodo($0, children: [TodoItemData(title: "子任务")]) })
        ]
        for closing in closings {
            let parentID = try seedParent()
            let taken = try sut.takeStep(at: 0, of: parentID, on: today)
            try closing.close(parentID)
            XCTAssertNil(try item(taken.taskID), closing.name)
            XCTAssertFalse(sut.todos.contains { $0.id == taken.taskID }, closing.name)
        }
    }

    func testClosingParentKeepsDoneStepsAndStepsWithCalendarEvent() throws {
        let parentID = try seedParent()
        let done = try sut.takeStep(at: 0, of: parentID, on: today)
        try sut.toggleComplete(done.taskID)
        let mirrored = try sut.takeStep(at: 1, of: parentID, on: today)
        try item(mirrored.taskID)?.systemCalendarEventIdentifier = "event-1"
        try modelContext.save()

        try sut.toggleComplete(parentID)
        XCTAssertNotNil(try item(done.taskID))
        XCTAssertNotNil(try item(mirrored.taskID))
        XCTAssertEqual(LaterSteps.hiddenIDs(in: sut.todos, today: today), [])
    }

    // MARK: - laterSince

    func testClearingDueDateStampsLaterSince() throws {
        let todo = TodoItem(title: "普通", dueDate: today)
        modelContext.insert(todo)
        try modelContext.save()
        try update(todo.id, dueDate: today.addingTimeInterval(86_400))
        XCTAssertNil(try item(todo.id)?.laterSince)
        try update(todo.id, dueDate: nil)
        XCTAssertNotNil(try item(todo.id)?.laterSince)
    }
}
