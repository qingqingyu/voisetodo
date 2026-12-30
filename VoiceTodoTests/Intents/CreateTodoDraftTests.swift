import XCTest
@testable import VoiceTodo

/// `CreateTodoDraft` —— 快捷指令 / Apple Intelligence 结构化新建待办的字段归一化。
final class CreateTodoDraftTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func make(
        title: String,
        notes: String? = nil,
        dueDate: Date? = nil,
        priority: Priority = .normal,
        category: TodoCategory = .other,
        defaultReminderOffset: Int? = nil
    ) -> TodoItemData? {
        CreateTodoDraft.make(
            title: title,
            notes: notes,
            dueDate: dueDate,
            priority: priority,
            category: category,
            defaultReminderOffset: defaultReminderOffset,
            localeIdentifier: "ja_JP",
            calendar: calendar,
            now: now
        )
    }

    func testBlankTitleReturnsNil() {
        XCTAssertNil(make(title: "   \n"))
    }

    func testNoDueDateStaysUnscheduled() throws {
        let draft = try XCTUnwrap(make(title: "買い物"))

        XCTAssertNil(draft.dueDate)
        XCTAssertFalse(draft.hasDueTime)
        XCTAssertNil(draft.reminderOffsetMinutes)
    }

    /// 快捷指令只选日期时传来当天 00:00 → 全天待办,不排提前提醒。
    func testMidnightMeansDateOnly() throws {
        let draft = try XCTUnwrap(make(title: "交房租", dueDate: date(2027, 1, 25), defaultReminderOffset: 15))

        XCTAssertFalse(draft.hasDueTime)
        XCTAssertEqual(draft.dueDate, date(2027, 1, 25))
        XCTAssertNil(draft.reminderOffsetMinutes)
    }

    func testExplicitTimeKeepsTimeAndDefaultReminderOffset() throws {
        let due = date(2027, 1, 25, 9, 30)

        let draft = try XCTUnwrap(make(title: "Dentist", dueDate: due, defaultReminderOffset: 15))

        XCTAssertTrue(draft.hasDueTime)
        XCTAssertEqual(draft.dueDate, due)
        XCTAssertEqual(draft.reminderOffsetMinutes, 15)
    }

    func testHasExplicitTimeLooksAtHourAndMinute() {
        XCTAssertFalse(CreateTodoDraft.hasExplicitTime(date(2027, 1, 25), calendar: calendar))
        XCTAssertTrue(CreateTodoDraft.hasExplicitTime(date(2027, 1, 25, 0, 30), calendar: calendar))
        XCTAssertTrue(CreateTodoDraft.hasExplicitTime(date(2027, 1, 25, 18, 0), calendar: calendar))
    }

    func testTrimsTitleAndNotes() throws {
        let draft = try XCTUnwrap(make(title: "  Buy milk  ", notes: " 2 bottles "))

        XCTAssertEqual(draft.title, "Buy milk")
        XCTAssertEqual(draft.detail, "2 bottles")
    }

    func testBlankNotesBecomeNil() throws {
        let draft = try XCTUnwrap(make(title: "Buy milk", notes: "   "))

        XCTAssertNil(draft.detail)
    }

    func testCarriesStructuredFieldsAsParsedTodo() throws {
        let draft = try XCTUnwrap(make(title: "Run", priority: .high, category: .health))

        XCTAssertEqual(draft.priority, .high)
        XCTAssertEqual(draft.category, .health)
        XCTAssertEqual(draft.extractionOutcome, .parsed)
        XCTAssertEqual(draft.source, .voice)
        XCTAssertFalse(draft.isCompleted)
        XCTAssertFalse(draft.needsAIProcessing)
        XCTAssertNil(draft.dueHint)
        XCTAssertEqual(draft.localeIdentifier, "ja_JP")
        XCTAssertEqual(draft.createdAt, now)
    }
}
