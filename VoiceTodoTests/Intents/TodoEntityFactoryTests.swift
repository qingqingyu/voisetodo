import AppIntents
import XCTest
@testable import VoiceTodo

/// `TodoEntityFactory` / `TodoEntity` —— 实体字段映射与重复任务的今日完成态。
final class TodoEntityFactoryTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private var now: Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: 13, hour: 12))!
    }

    private var seriesStart: Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
    }

    private var savedStartHour: Any?

    override func setUp() {
        super.setUp()
        // 「今天这一次」按 DayClock 的一天起点算;固定为 0 点,个别用例自己改,tearDown 还原。
        savedStartHour = DayClock.appGroupDefaults.object(forKey: DayClock.startHourKey)
        DayClock.setStartHour(0)
    }

    override func tearDown() {
        if let savedStartHour {
            DayClock.appGroupDefaults.set(savedStartHour, forKey: DayClock.startHourKey)
        } else {
            DayClock.appGroupDefaults.removeObject(forKey: DayClock.startHourKey)
        }
        super.tearDown()
    }

    /// 一天起点设在 3 点时,凌晨 1:30 的「今天这一次」是前一天(与 ToggleTodoMutation / Widget 同口径)。
    func testTodayOccurrenceKeyFollowsUserDayStartHour() {
        DayClock.setStartHour(3)
        let id = UUID()
        let lateNight = calendar.date(from: DateComponents(year: 2027, month: 1, day: 14, hour: 1, minute: 30))!
        let previousDay = calendar.date(from: DateComponents(year: 2027, month: 1, day: 13))!

        XCTAssertEqual(
            TodoEntityFactory.todayOccurrenceKey(for: id, now: lateNight, calendar: calendar),
            TodoOccurrenceCompletion.key(todoId: id, occurrenceDate: previousDay, calendar: calendar)
        )
    }

    func testRecurringTodoTakesTodaysOccurrenceState() {
        let done = TodoItemData(title: "吃药", dueDate: seriesStart, recurrenceRule: RecurrenceRule(frequency: .daily))
        let open = TodoItemData(title: "散步", dueDate: seriesStart, recurrenceRule: RecurrenceRule(frequency: .daily))
        let keys: Set<String> = [TodoEntityFactory.todayOccurrenceKey(for: done.id, now: now, calendar: calendar)]

        let entities = TodoEntityFactory.entities(from: [done, open], completedOccurrenceKeys: keys, now: now, calendar: calendar)

        XCTAssertEqual(entities.map(\.isCompleted), [true, false])
        XCTAssertEqual(entities.map(\.isRecurring), [true, true])
    }

    /// 非重复任务直接用自身的完成态,不受 occurrence 记录影响。
    func testSingleTodoUsesItsOwnCompletionState() {
        let done = TodoItemData(title: "报告", isCompleted: true, completedAt: now)
        let open = TodoItemData(title: "开会")
        let unrelatedKeys: Set<String> = [TodoEntityFactory.todayOccurrenceKey(for: open.id, now: now, calendar: calendar)]

        let entities = TodoEntityFactory.entities(from: [done, open], completedOccurrenceKeys: unrelatedKeys, now: now, calendar: calendar)

        XCTAssertEqual(entities.map(\.isCompleted), [true, false])
        XCTAssertEqual(entities.map(\.isRecurring), [false, false])
    }

    func testEntityMapsUserVisibleFields() {
        let due = calendar.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 9))!
        let data = TodoItemData(title: "体检", detail: "空腹", dueDate: due, hasDueTime: true, priority: .high, category: .health)

        let entity = TodoEntity(from: data, now: now)

        XCTAssertEqual(entity.id, data.id)
        XCTAssertEqual(entity.title, "体检")
        XCTAssertEqual(entity.notes, "空腹")
        XCTAssertEqual(entity.dueDate, due)
        XCTAssertEqual(entity.priority, .high)
        XCTAssertEqual(entity.category, .health)
        XCTAssertFalse(entity.isCompleted)
    }

    /// 没有结构化时间字段时,时间串退回 AI 原文(与 App 内卡片同口径)。
    func testDueTextFallsBackToDueHintWithoutStructuredFields() {
        let entity = TodoEntity(from: TodoItemData(title: "看牙", dueHint: "过几天"), now: now)

        XCTAssertEqual(entity.dueText, "过几天")
        XCTAssertEqual(entity.scheduleText, "过几天")
    }

    /// snippet 用相对日期(「明天」),索引用绝对日期——两者在有日期时不同源。
    func testDueTextIsRelativeWhileScheduleTextIsAbsolute() {
        let due = calendar.date(from: DateComponents(year: 2027, month: 2, day: 3))!
        let entity = TodoEntity(from: TodoItemData(title: "交房租", dueDate: due), now: now)

        XCTAssertEqual(entity.dueText, TodoRelativeDateFormatter.format(due, now: now))
        XCTAssertEqual(entity.scheduleText, due.formatted(date: .abbreviated, time: .omitted))
    }

    func testUndatedTodoHasNoTimeText() {
        let entity = TodoEntity(from: TodoItemData(title: "随便"), now: now)

        XCTAssertNil(entity.dueText)
        XCTAssertNil(entity.scheduleText)
    }
}
