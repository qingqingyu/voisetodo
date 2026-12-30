import XCTest
@testable import VoiceTodo

/// Siri「查询待办」「今天有什么」的筛选口径:`TodoDueScopeFilter` + `TodoListQuery.select`。
final class TodoListQueryTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    /// 2027-01-13(周三)12:00。
    private var now: Date { date(2027, 1, 13, 12) }

    private var savedStartHour: Any?

    override func setUp() {
        super.setUp()
        // 「今天」按 DayClock 的一天起点算(存在 App Group defaults 里)。固定为 0 点,
        // 不受模拟器上手动改过的设置影响;个别用例自己改,tearDown 还原。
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

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: - isDueToday

    func testSingleTodoDueTodayIsDueToday() {
        let todo = TodoItemData(title: "报告", dueDate: date(2027, 1, 13))
        XCTAssertTrue(TodoDueScopeFilter.isDueToday(todo, now: now, calendar: calendar))
    }

    func testTodoDueTomorrowIsNotDueToday() {
        let todo = TodoItemData(title: "报告", dueDate: date(2027, 1, 14))
        XCTAssertFalse(TodoDueScopeFilter.isDueToday(todo, now: now, calendar: calendar))
    }

    func testMultiDaySpanCoveringTodayIsDueToday() {
        let todo = TodoItemData(title: "出差", dueDate: date(2027, 1, 12), eventEndDate: date(2027, 1, 14))
        XCTAssertTrue(TodoDueScopeFilter.isDueToday(todo, now: now, calendar: calendar))
    }

    func testRecurringTodoFollowsItsRule() {
        let daily = TodoItemData(title: "吃药", dueDate: date(2027, 1, 1), recurrenceRule: RecurrenceRule(frequency: .daily))
        // Calendar weekday:1 = 周日 … 4 = 周三,5 = 周四。
        let wednesdays = TodoItemData(title: "倒垃圾", dueDate: date(2027, 1, 1), recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [4]))
        let thursdays = TodoItemData(title: "健身", dueDate: date(2027, 1, 1), recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [5]))

        XCTAssertTrue(TodoDueScopeFilter.isDueToday(daily, now: now, calendar: calendar))
        XCTAssertTrue(TodoDueScopeFilter.isDueToday(wednesdays, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.isDueToday(thursdays, now: now, calendar: calendar))
    }

    /// 一天起点设在凌晨 3 点时,1:30 仍算前一天(与 Widget / 今日视图同口径)。
    func testTodayFollowsUserDayStartHour() {
        DayClock.setStartHour(3)
        let lateNight = date(2027, 1, 14, 1, 30)
        let dueOn13th = TodoItemData(title: "报告", dueDate: date(2027, 1, 13))

        XCTAssertTrue(TodoDueScopeFilter.isDueToday(dueOn13th, now: lateNight, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(dueOn13th, now: lateNight, calendar: calendar))
    }

    func testUndatedTodoIsNeverDueToday() {
        XCTAssertFalse(TodoDueScopeFilter.isDueToday(TodoItemData(title: "随便"), now: now, calendar: calendar))
    }

    // MARK: - isOverdue

    func testAllDayTodoIsOverdueFromTheNextDay() {
        let yesterday = TodoItemData(title: "昨天的", dueDate: date(2027, 1, 12))
        let today = TodoItemData(title: "今天的", dueDate: date(2027, 1, 13))

        XCTAssertTrue(TodoDueScopeFilter.isOverdue(yesterday, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(today, now: now, calendar: calendar))
    }

    func testTimedTodoIsOverdueOnceItsTimePasses() {
        let morning = TodoItemData(title: "早会", dueDate: date(2027, 1, 13, 9), hasDueTime: true)
        let afternoon = TodoItemData(title: "下午会", dueDate: date(2027, 1, 13, 15), hasDueTime: true)

        XCTAssertTrue(TodoDueScopeFilter.isOverdue(morning, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(afternoon, now: now, calendar: calendar))
    }

    func testSpanIsOverdueOnlyAfterItsLastDay() {
        let ongoing = TodoItemData(title: "出差", dueDate: date(2027, 1, 12), eventEndDate: date(2027, 1, 14))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(ongoing, now: now, calendar: calendar))
    }

    func testRecurringAndUndatedTodosAreNeverOverdue() {
        let daily = TodoItemData(title: "吃药", dueDate: date(2027, 1, 1), recurrenceRule: RecurrenceRule(frequency: .daily))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(daily, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.isOverdue(TodoItemData(title: "随便"), now: now, calendar: calendar))
    }

    // MARK: - matches

    /// 「今天」口径与系统提醒事项一致:今天到期的 + 逾期未完成的;逾期但已完成的不算。
    func testTodayScopeIncludesOverdueOnlyWhenIncomplete() {
        let overdue = TodoItemData(title: "逾期", dueDate: date(2027, 1, 10))

        XCTAssertTrue(TodoDueScopeFilter.matches(overdue, isCompleted: false, scope: .today, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.matches(overdue, isCompleted: true, scope: .today, now: now, calendar: calendar))
    }

    func testOverdueScopeExcludesCompletedTodos() {
        let overdue = TodoItemData(title: "逾期", dueDate: date(2027, 1, 10))

        XCTAssertTrue(TodoDueScopeFilter.matches(overdue, isCompleted: false, scope: .overdue, now: now, calendar: calendar))
        XCTAssertFalse(TodoDueScopeFilter.matches(overdue, isCompleted: true, scope: .overdue, now: now, calendar: calendar))
    }

    func testAnytimeScopeMatchesEverything() {
        XCTAssertTrue(TodoDueScopeFilter.matches(TodoItemData(title: "随便"), isCompleted: true, scope: .anytime, now: now, calendar: calendar))
    }

    // MARK: - select

    private struct Fixture {
        let recurringDone: TodoItemData
        let recurringOpen: TodoItemData
        let single: TodoItemData
        let overdue: TodoItemData
        let completedSingle: TodoItemData
        let keys: Set<String>
    }

    private func fixture() -> Fixture {
        let recurringDone = TodoItemData(title: "吃药", dueDate: date(2027, 1, 1, 8), hasDueTime: true, recurrenceRule: RecurrenceRule(frequency: .daily))
        let recurringOpen = TodoItemData(title: "散步", dueDate: date(2027, 1, 1), recurrenceRule: RecurrenceRule(frequency: .daily))
        let single = TodoItemData(title: "报告", dueDate: date(2027, 1, 20))
        let overdue = TodoItemData(title: "交表", dueDate: date(2027, 1, 12))
        let completedSingle = TodoItemData(title: "旧任务", dueDate: date(2027, 1, 10), isCompleted: true, completedAt: date(2027, 1, 12))
        let keys: Set<String> = [TodoEntityFactory.todayOccurrenceKey(for: recurringDone.id, now: now, calendar: calendar)]
        return Fixture(recurringDone: recurringDone, recurringOpen: recurringOpen, single: single, overdue: overdue, completedSingle: completedSingle, keys: keys)
    }

    private func select(_ f: Fixture, status: TodoStatusFilter, scope: TodoDueScope = .anytime) -> [TodoListQuery.Row] {
        TodoListQuery.select(
            active: [f.recurringDone, f.recurringOpen, f.single, f.overdue],
            completed: [f.completedSingle],
            completedOccurrenceKeys: f.keys,
            status: status,
            scope: scope,
            now: now,
            calendar: calendar
        )
    }

    /// 今天已完成的重复任务不算「还没做」(此前 Siri 会把它报成未完成)。
    func testIncompleteExcludesRecurringTodoCompletedToday() {
        let f = fixture()

        let rows = select(f, status: .incomplete)

        XCTAssertEqual(rows.map(\.data.id), [f.recurringOpen.id, f.single.id, f.overdue.id])
        XCTAssertTrue(rows.allSatisfy { !$0.isCompleted })
    }

    func testCompletedListsRecurringDoneTodayThenCompletedTodos() {
        let f = fixture()

        let rows = select(f, status: .completed)

        XCTAssertEqual(rows.map(\.data.id), [f.recurringDone.id, f.completedSingle.id])
        XCTAssertTrue(rows.allSatisfy(\.isCompleted))
    }

    func testAllListsActiveThenCompletedWithEffectiveState() {
        let f = fixture()

        let rows = select(f, status: .all)

        XCTAssertEqual(rows.map(\.data.id), [f.recurringDone.id, f.recurringOpen.id, f.single.id, f.overdue.id, f.completedSingle.id])
        XCTAssertEqual(rows.map(\.isCompleted), [true, false, false, false, true])
    }

    func testTodayScopeOnIncompleteTodos() {
        let f = fixture()

        let rows = select(f, status: .incomplete, scope: .today)

        // 散步(今天发生的重复任务)+ 交表(逾期);报告在下周,吃药今天已完成。
        XCTAssertEqual(rows.map(\.data.id), [f.recurringOpen.id, f.overdue.id])
    }

    func testOverdueScopeOnIncompleteTodos() {
        let f = fixture()

        XCTAssertEqual(select(f, status: .incomplete, scope: .overdue).map(\.data.id), [f.overdue.id])
    }

    func testEntitiesCarryEffectiveCompletionState() {
        let f = fixture()
        let rows = select(f, status: .all)

        let entities = TodoListQuery.entities(from: rows, now: now)

        XCTAssertEqual(entities.map(\.id), rows.map(\.data.id))
        XCTAssertEqual(entities.map(\.isCompleted), rows.map(\.isCompleted))
    }
}
