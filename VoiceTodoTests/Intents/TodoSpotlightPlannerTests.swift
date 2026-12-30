import XCTest
@testable import VoiceTodo

/// `TodoSpotlightPlanner` —— 聚焦索引的差量计划(只索引未完成且未划掉的待办)。
final class TodoSpotlightPlannerTests: XCTestCase {
    func testFirstSyncIndexesActiveTodosAndClearsStalePersistedIDs() {
        let open = TodoItemData(title: "买菜")
        let done = TodoItemData(title: "已完成", isCompleted: true, completedAt: Date())
        let abandoned = TodoItemData(title: "划掉的", abandonedAt: Date())
        let goneSinceLastLaunch = UUID()

        let plan = TodoSpotlightPlanner.plan(
            previous: nil,
            persistedIndexedIDs: [open.id, done.id, goneSinceLastLaunch],
            current: [open, done, abandoned]
        )

        XCTAssertEqual(plan.toIndex.map(\.id), [open.id])
        XCTAssertEqual(Set(plan.toRemove), [done.id, goneSinceLastLaunch])
        XCTAssertEqual(Set(plan.snapshot.keys), [open.id])
    }

    func testUnchangedTodosProduceEmptyPlan() {
        let open = TodoItemData(title: "买菜")
        let first = TodoSpotlightPlanner.plan(previous: nil, persistedIndexedIDs: [], current: [open])

        let second = TodoSpotlightPlanner.plan(previous: first.snapshot, persistedIndexedIDs: [], current: [open])

        XCTAssertTrue(second.isEmpty)
    }

    func testContentChangeReindexesOnlyThatTodo() {
        var edited = TodoItemData(title: "买菜")
        let untouched = TodoItemData(title: "健身")
        let first = TodoSpotlightPlanner.plan(previous: nil, persistedIndexedIDs: [], current: [edited, untouched])

        edited.title = "买菜和水果"
        let second = TodoSpotlightPlanner.plan(previous: first.snapshot, persistedIndexedIDs: [], current: [edited, untouched])

        XCTAssertEqual(second.toIndex.map(\.id), [edited.id])
        XCTAssertTrue(second.toRemove.isEmpty)
    }

    /// 拖动排序不改变索引内容,不应触发重建。
    func testReorderDoesNotReindex() {
        var todo = TodoItemData(title: "买菜", sortOrder: 0)
        let first = TodoSpotlightPlanner.plan(previous: nil, persistedIndexedIDs: [], current: [todo])

        todo.sortOrder = -5
        let second = TodoSpotlightPlanner.plan(previous: first.snapshot, persistedIndexedIDs: [], current: [todo])

        XCTAssertTrue(second.isEmpty)
    }

    func testCompletingOrDeletingRemovesFromIndex() {
        var completed = TodoItemData(title: "买菜")
        let deleted = TodoItemData(title: "健身")
        let first = TodoSpotlightPlanner.plan(previous: nil, persistedIndexedIDs: [], current: [completed, deleted])

        completed.isCompleted = true
        let second = TodoSpotlightPlanner.plan(previous: first.snapshot, persistedIndexedIDs: [], current: [completed])

        XCTAssertTrue(second.toIndex.isEmpty)
        XCTAssertEqual(Set(second.toRemove), [completed.id, deleted.id])
        XCTAssertTrue(second.snapshot.isEmpty)
    }

    /// 本次启动内已经同步过时,持久化集合不再参与(以内存快照为准)。
    func testPersistedIDsOnlyMatterOnFirstSync() {
        let open = TodoItemData(title: "买菜")
        let first = TodoSpotlightPlanner.plan(previous: nil, persistedIndexedIDs: [], current: [open])

        let second = TodoSpotlightPlanner.plan(previous: first.snapshot, persistedIndexedIDs: [UUID()], current: [open])

        XCTAssertTrue(second.isEmpty)
    }
}
