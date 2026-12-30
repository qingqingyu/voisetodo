import XCTest
import Foundation
#if canImport(VoiceTodoProtocols)
@testable import VoiceTodoProtocols
#else
@testable import VoiceTodo
#endif

final class DomainModuleTests: XCTestCase {
    func testRecurrenceRuleNormalizesInputsAndChecksOccurrences() throws {
        let calendar = Calendar(identifier: .gregorian)
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let friday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 8)))
        let saturday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 9)))

        let rule = RecurrenceRule(
            frequency: .weekly,
            weekdays: [6, 2, 2, 0, 8],
            endDate: friday
        )

        XCTAssertEqual(rule.weekdays, [2, 6])
        XCTAssertTrue(rule.occurs(on: monday, startDate: monday, calendar: calendar))
        XCTAssertTrue(rule.occurs(on: friday, startDate: monday, calendar: calendar))
        XCTAssertFalse(rule.occurs(on: saturday, startDate: monday, calendar: calendar))
    }

    func testTodoDueDateResolverParsesRelativeDaysAndExplicitWeekdays() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let tomorrow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 5)))
        let nextFriday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 15)))

        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(TodoDueDateResolver.resolve(dueHint: "tomorrow", referenceDate: reference, calendar: calendar)),
            inSameDayAs: tomorrow
        ))
        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(TodoDueDateResolver.resolve(dueHint: "by next Friday", referenceDate: reference, calendar: calendar)),
            inSameDayAs: nextFriday
        ))
    }

    /// sun / mon / wed / sat 也是普通单词:只有出现在 AI 摘出的时间短语里才当星期。
    func testTodoDueDateResolverOnlyTrustsLookalikeWeekdaysInHint() throws {
        let calendar = Calendar(identifier: .gregorian)
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        func day(_ hint: String?, _ title: String) -> Int? {
            TodoDueDateResolver.resolve(dueHint: hint, title: title, detail: title, referenceDate: monday, calendar: calendar)
                .map { calendar.component(.day, from: $0) }
        }

        for title in ["Buy sun cream", "Study for the SAT", "Buy Pokémon cards", "Prendre mon manteau"] {
            XCTAssertNil(day(nil, title), "没说日期:\(title)")
        }
        XCTAssertNil(day("asap", "Buy sun cream"))

        XCTAssertEqual(day("Sat", "Dinner with Ana"), 9)
        XCTAssertEqual(day("by Sun", "Buy sun cream"), 10)
        XCTAssertEqual(day(nil, "Gym on Sunday"), 10)
        XCTAssertEqual(day(nil, "Call Sam fri"), 8)
        XCTAssertEqual(day(nil, "周日去健身"), 10)
    }

    func testTodoDueTimeResolverCombinesClockTimeWithDate() throws {
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4, hour: 9)))

        // 有日期 + 合法钟点 → 带时分、hasTime = true
        let combined = TodoDueTimeResolver.combine(date: day, dueTime: "15:30", referenceDate: reference, calendar: calendar)
        XCTAssertTrue(combined.hasTime)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: try XCTUnwrap(combined.date))
        XCTAssertEqual(comps.day, 4)
        XCTAssertEqual(comps.hour, 15)
        XCTAssertEqual(comps.minute, 30)

        // 无日期 + 合法钟点 → 落到今天该时刻、hasTime = true
        let noDate = TodoDueTimeResolver.combine(date: nil, dueTime: "08:00", referenceDate: reference, calendar: calendar)
        XCTAssertTrue(noDate.hasTime)
        let noDateComps = calendar.dateComponents([.day, .hour, .minute], from: try XCTUnwrap(noDate.date))
        XCTAssertEqual(noDateComps.day, 4)
        XCTAssertEqual(noDateComps.hour, 8)

        // 无时间 / 非法 / 越界 → 原样返回日期、hasTime = false
        XCTAssertFalse(TodoDueTimeResolver.combine(date: day, dueTime: nil, calendar: calendar).hasTime)
        XCTAssertFalse(TodoDueTimeResolver.combine(date: day, dueTime: "下午三点", calendar: calendar).hasTime)
        XCTAssertFalse(TodoDueTimeResolver.combine(date: day, dueTime: "25:70", calendar: calendar).hasTime)
        XCTAssertNil(TodoDueTimeResolver.combine(date: nil, dueTime: nil, calendar: calendar).date)
    }

    func testNotificationPlannerOneShotFiltersSortsAndCaps() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let inHour = now.addingTimeInterval(3600)
        let inTwoHours = now.addingTimeInterval(7200)
        let past = now.addingTimeInterval(-3600)

        let timedSoon = TodoItemData(title: "会议", detail: "3楼", dueDate: inTwoHours, hasDueTime: true)
        let timedSooner = TodoItemData(title: "电话", dueDate: inHour, hasDueTime: true)
        let allDay = TodoItemData(title: "买菜", dueDate: inHour, hasDueTime: false)          // 无钟点
        let completed = TodoItemData(title: "已完成", dueDate: inHour, hasDueTime: true, isCompleted: true)
        let pastTimed = TodoItemData(title: "过期", dueDate: past, hasDueTime: true)           // 已过期

        let result = NotificationPlanner.plannedNotifications(
            from: [timedSoon, allDay, completed, pastTimed, timedSooner],
            now: now
        )

        // 只保留带钟点/未完成/未过期，按触发时间升序；一次性 repeats=false
        XCTAssertEqual(result.map(\.todoID), [timedSooner.id, timedSoon.id])
        XCTAssertEqual(result.first?.title, "电话")
        XCTAssertFalse(result.first?.repeats ?? true)
        XCTAssertNil(result.first?.body)              // 无 detail → body nil
        XCTAssertEqual(result.last?.body, "3楼")       // 有 detail → 带上

        // limit 截断
        let many = (0..<10).map { i in
            TodoItemData(title: "T\(i)", dueDate: now.addingTimeInterval(Double(i + 1) * 60), hasDueTime: true)
        }
        XCTAssertEqual(NotificationPlanner.plannedNotifications(from: many, now: now, limit: 3).count, 3)

        // 总开关关闭 → 空集合；打开 → 恢复
        XCTAssertTrue(NotificationPlanner.plannedNotifications(from: [timedSoon, timedSooner], now: now, enabled: false).isEmpty)
        XCTAssertEqual(NotificationPlanner.plannedNotifications(from: [timedSoon, timedSooner], now: now, enabled: true).count, 2)
    }

    func testNotificationPlannerRecurring() throws {
        let calendar = Calendar.current
        let now = Date(timeIntervalSince1970: 1_000_000)
        // 构造一个带 20:xx 时刻的 dueDate（重复触发只取时分）
        let due = calendar.date(bySettingHour: 20, minute: 15, second: 0, of: now)!

        func todo(_ rule: RecurrenceRule, hasTime: Bool = true) -> TodoItemData {
            TodoItemData(title: "R", dueDate: due, hasDueTime: hasTime, recurrenceRule: rule)
        }

        // daily 无界 → 1 条重复，仅 {hour,minute}
        let daily = NotificationPlanner.plannedNotifications(from: [todo(RecurrenceRule(frequency: .daily))], now: now)
        XCTAssertEqual(daily.count, 1)
        XCTAssertTrue(daily[0].repeats)
        XCTAssertEqual(daily[0].dateComponents.hour, 20)
        XCTAssertEqual(daily[0].dateComponents.minute, 15)
        XCTAssertNil(daily[0].dateComponents.day)
        XCTAssertNil(daily[0].dateComponents.weekday)
        XCTAssertNil(daily[0].dateComponents.year)

        // weekly [2,4,6] → 每 weekday 一条
        let weekly = NotificationPlanner.plannedNotifications(from: [todo(RecurrenceRule(frequency: .weekly, weekdays: [2, 4, 6]))], now: now)
        XCTAssertEqual(weekly.count, 3)
        XCTAssertTrue(weekly.allSatisfy { $0.repeats })
        XCTAssertEqual(Set(weekly.compactMap { $0.dateComponents.weekday }), [2, 4, 6])

        // monthly day=1 → 1 条含 {day:1}
        let monthly = NotificationPlanner.plannedNotifications(from: [todo(RecurrenceRule(frequency: .monthly, dayOfMonth: 1))], now: now)
        XCTAssertEqual(monthly.count, 1)
        XCTAssertTrue(monthly[0].repeats)
        XCTAssertEqual(monthly[0].dateComponents.day, 1)

        // 有界 daily（endDate=+2天）→ 展开为一次性（repeats=false），不超上限
        let end = calendar.date(byAdding: .day, value: 2, to: now)!
        let bounded = NotificationPlanner.plannedNotifications(
            from: [todo(RecurrenceRule(frequency: .daily, endDate: end))], now: now
        )
        XCTAssertFalse(bounded.isEmpty)
        XCTAssertTrue(bounded.allSatisfy { !$0.repeats })
        XCTAssertTrue(bounded.allSatisfy { $0.dateComponents.year != nil }) // 一次性含完整日期
        XCTAssertLessThanOrEqual(bounded.count, NotificationPlanner.boundedExpansionCap)

        // 规律但无具体时间 → 不产出
        XCTAssertTrue(NotificationPlanner.plannedNotifications(from: [todo(RecurrenceRule(frequency: .daily), hasTime: false)], now: now).isEmpty)

        // 已结束（endDate 在过去）→ 不产出
        let pastEnd = calendar.date(byAdding: .day, value: -5, to: now)!
        XCTAssertTrue(NotificationPlanner.plannedNotifications(
            from: [todo(RecurrenceRule(frequency: .daily, endDate: pastEnd))], now: now
        ).isEmpty)
    }

    /// 提前提醒偏移:一次性/无界重复/有界展开三类触发器的偏移修正。
    /// ⚠️ 用 Calendar.current 构造与传参,与 `RecurrenceRule.init` 归一化 endDate 的日历一致
    /// (RecurrenceRule.swift:38 用 Calendar.current.startOfDay;测试若用 UTC 会把 endDate
    /// 在 +0800 下回拨 8 小时,有界展开少一天)。
    func testNotificationPlannerAdvanceOffset() throws {
        let cal = Calendar.current
        // 2026-08-15 是周六。锚定一个稳定的 now。
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 8, day: 15, hour: 12)))

        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) throws -> Date {
            try XCTUnwrap(cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)))
        }
        func plan(_ todo: TodoItemData) -> [PlannedNotification] {
            NotificationPlanner.plannedNotifications(from: [todo], now: now, calendar: cal)
        }
        /// 与实现同构的 body 前缀期望值:SPM 测试 bundle 无 xcstrings 时回落 key,两边口径一致。
        func advancePrefix(_ minutes: Int) -> String {
            if minutes >= 1440 { return String(localized: "notification.advance.day") }
            if minutes == 60 { return String(localized: "notification.advance.hour") }
            return String.localizedStringWithFormat(String(localized: "notification.advance.minutes"), minutes)
        }

        // MARK: 一次性:触发时刻 = due - offset

        // 1. 明天 15:00 开会,提前 30 分钟 → 触发 14:30,sortKey = 触发时刻
        let meeting = TodoItemData(
            title: "开会", detail: "3楼会议室", dueDate: try date(2026, 8, 16, 15, 0),
            hasDueTime: true, reminderOffsetMinutes: 30
        )
        let shifted = try XCTUnwrap(plan(meeting).first)
        let fireComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: shifted.sortKey)
        XCTAssertEqual([fireComps.year, fireComps.month, fireComps.day, fireComps.hour, fireComps.minute],
                       [2026, 8, 16, 14, 30])
        XCTAssertEqual(shifted.body, "\(advancePrefix(30)) · 3楼会议室")

        // 2. 偏移后已过期 → 跳过(due 本身在未来也不补发)
        let imminent = TodoItemData(
            title: "马上", dueDate: now.addingTimeInterval(10 * 60),
            hasDueTime: true, reminderOffsetMinutes: 30
        )
        XCTAssertTrue(plan(imminent).isEmpty)

        // 3. 无备注 → body 只有前缀;准时 → body 保持 nil
        let noDetail = TodoItemData(
            title: "吃药", dueDate: try date(2026, 8, 16, 8, 0), hasDueTime: true, reminderOffsetMinutes: 60
        )
        XCTAssertEqual(try XCTUnwrap(plan(noDetail).first).body, advancePrefix(60))
        let onTime = TodoItemData(title: "准时", dueDate: try date(2026, 8, 16, 8, 0), hasDueTime: true)
        XCTAssertNil(try XCTUnwrap(plan(onTime).first).body)

        // MARK: 无界 daily:00:15 提前 30 → 每天 23:45

        let dailyPastMidnight = TodoItemData(
            title: "日报", dueDate: try date(2026, 8, 16, 0, 15),
            hasDueTime: true,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            reminderOffsetMinutes: 30
        )
        let daily = try XCTUnwrap(plan(dailyPastMidnight).first)
        XCTAssertTrue(daily.repeats)
        XCTAssertEqual(daily.dateComponents.hour, 23)
        XCTAssertEqual(daily.dateComponents.minute, 45)

        // MARK: 无界 weekly:周一 00:15 提前 30 → 周日 23:45(weekday 2 → 1)

        let weeklyTodo = TodoItemData(
            title: "周会", dueDate: try date(2026, 8, 17, 0, 15),
            hasDueTime: true,
            recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [2]),
            reminderOffsetMinutes: 30
        )
        let weekly = try XCTUnwrap(plan(weeklyTodo).first)
        XCTAssertEqual(weekly.dateComponents.weekday, 1)  // 周日
        XCTAssertEqual(weekly.dateComponents.hour, 23)
        XCTAssertEqual(weekly.dateComponents.minute, 45)

        // MARK: 无界 monthly

        // 5 号 10:00 提前 1 天 → 4 号 10:00(同月回退,day 确定性)
        let monthlyTodo = TodoItemData(
            title: "月报", dueDate: try date(2026, 8, 5, 10, 0),
            hasDueTime: true,
            recurrenceRule: RecurrenceRule(frequency: .monthly, dayOfMonth: 5),
            reminderOffsetMinutes: 1440
        )
        let monthly = try XCTUnwrap(plan(monthlyTodo).first)
        XCTAssertEqual(monthly.dateComponents.day, 4)
        XCTAssertEqual(monthly.dateComponents.hour, 10)

        // 1 号 00:15 提前 30 → 钳制为 1 号 00:00(上月末天数不定,重复触发器表达不了)
        let firstDayTodo = TodoItemData(
            title: "交房租", dueDate: try date(2026, 9, 1, 0, 15),
            hasDueTime: true,
            recurrenceRule: RecurrenceRule(frequency: .monthly, dayOfMonth: 1),
            reminderOffsetMinutes: 30
        )
        let clamped = try XCTUnwrap(plan(firstDayTodo).first)
        XCTAssertEqual(clamped.dateComponents.day, 1)
        XCTAssertEqual(clamped.dateComponents.hour, 0)
        XCTAssertEqual(clamped.dateComponents.minute, 0)

        // MARK: 有界展开:逐 occurrence 减偏移,跨日偏移落到前一天

        let end = try date(2026, 8, 18, 0, 0)
        let boundedTodo = TodoItemData(
            title: "接孩子", dueDate: try date(2026, 8, 16, 0, 15),
            hasDueTime: true,
            recurrenceRule: RecurrenceRule(frequency: .daily, endDate: end),
            reminderOffsetMinutes: 30
        )
        let bounded = plan(boundedTodo)
        // 发生日 16/17/18 各 00:15 → 触发前一晚 23:45
        XCTAssertEqual(bounded.count, 3)
        for (i, notification) in bounded.enumerated() {
            XCTAssertFalse(notification.repeats)
            let comps = cal.dateComponents([.month, .day, .hour, .minute], from: notification.sortKey)
            XCTAssertEqual([comps.month, comps.day, comps.hour, comps.minute],
                           [8, 15 + i, 23, 45], "第 \(i) 个 occurrence 应在前一晚 23:45 触发")
        }
    }

    func testRecurrenceEndResolverComputesExactDates() throws {
        let cal = Calendar(identifier: .gregorian)
        func d(_ y: Int, _ m: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(cal.date(from: DateComponents(year: y, month: m, day: day)))
        }
        let monday = try d(2026, 7, 6) // 周一

        // after_count：天 / 周 / 月
        XCTAssertEqual(RecurrenceEndResolver.resolve(.afterCount(count: 7, unit: .day), start: monday, today: monday, calendar: cal), try d(2026, 7, 12))
        XCTAssertEqual(RecurrenceEndResolver.resolve(.afterCount(count: 2, unit: .week), start: monday, today: monday, calendar: cal), try d(2026, 7, 19))
        XCTAssertEqual(RecurrenceEndResolver.resolve(.afterCount(count: 1, unit: .month), start: monday, today: monday, calendar: cal), try d(2026, 8, 6))

        // weekday：本周五(6) / 下周五
        XCTAssertEqual(RecurrenceEndResolver.resolve(.weekday(weekday: 6, scope: .this), start: monday, today: monday, calendar: cal), try d(2026, 7, 10))
        XCTAssertEqual(RecurrenceEndResolver.resolve(.weekday(weekday: 6, scope: .next), start: monday, today: monday, calendar: cal), try d(2026, 7, 17))

        // month_end：本月 / 下月
        XCTAssertEqual(RecurrenceEndResolver.resolve(.monthEnd(scope: .this), start: monday, today: monday, calendar: cal), try d(2026, 7, 31))
        XCTAssertEqual(RecurrenceEndResolver.resolve(.monthEnd(scope: .next), start: monday, today: monday, calendar: cal), try d(2026, 8, 31))

        // day_of_month：下月15号
        XCTAssertEqual(RecurrenceEndResolver.resolve(.dayOfMonth(day: 15, scope: .next), start: monday, today: monday, calendar: cal), try d(2026, 8, 15))

        // 绝对日期
        XCTAssertEqual(RecurrenceEndResolver.resolve(.date("2026-07-20"), start: monday, today: monday, calendar: cal), try d(2026, 7, 20))

        // nil / 截止早于起始 → nil
        XCTAssertNil(RecurrenceEndResolver.resolve(nil, start: monday, today: monday, calendar: cal))
        XCTAssertNil(RecurrenceEndResolver.resolve(.date("2026-07-01"), start: monday, today: monday, calendar: cal))
    }

    func testRecurrenceEndResolverClampsAndRollsOver() throws {
        let cal = Calendar(identifier: .gregorian)
        func d(_ y: Int, _ m: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(cal.date(from: DateComponents(year: y, month: m, day: day)))
        }
        // day_of_month 31 落在 2026-02（28 天）→ clamp 到 02-28
        let feb = try d(2026, 2, 10)
        XCTAssertEqual(RecurrenceEndResolver.resolve(.dayOfMonth(day: 31, scope: .this), start: feb, today: feb, calendar: cal), try d(2026, 2, 28))
        // 周六求"本周五"（已过）→ 顺延到下周五
        let sat = try d(2026, 7, 11) // 周六
        XCTAssertEqual(RecurrenceEndResolver.resolve(.weekday(weekday: 6, scope: .this), start: sat, today: sat, calendar: cal), try d(2026, 7, 17))
    }

    func testRecurrenceRuleResolverParsesRulesAndInferredEndDate() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))

        XCTAssertEqual(
            RecurrenceRuleResolver.resolve(dueHint: "每周五", title: "复盘", calendar: calendar),
            RecurrenceRule(frequency: .weekly, weekdays: [6])
        )
        XCTAssertEqual(
            RecurrenceRuleResolver.resolve(dueHint: "每月1号", title: "交房租", calendar: calendar),
            RecurrenceRule(frequency: .monthly, dayOfMonth: 1)
        )

        let boundedDaily = RecurrenceRuleResolver.resolve(
            dueHint: "未来的 7 天",
            title: "小单元测试",
            detail: "未来的 7 天，每天都要做一个小单元测试",
            referenceDate: reference,
            calendar: calendar
        )
        XCTAssertEqual(boundedDaily?.frequency, .daily)
        XCTAssertEqual(boundedDaily?.endDate, expectedEnd)
    }

    func testWidgetTodoFilterKeepsTodayAndUnscheduledItemsOnly() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))

        let todayRecurring = TodoItemData(
            title: "今天规律任务",
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -3
        )
        let todayNormal = TodoItemData(
            title: "今天普通任务",
            dueDate: today,
            createdAt: today,
            sortOrder: -2
        )
        let tomorrowNormal = TodoItemData(
            title: "明天任务",
            dueDate: tomorrow,
            createdAt: today,
            sortOrder: -1
        )
        let unscheduled = TodoItemData(
            title: "无日期任务",
            createdAt: today,
            sortOrder: 0
        )

        let result = WidgetTodoFilter.visibleTodos(
            from: [todayRecurring, todayNormal, tomorrowNormal, unscheduled],
            completionKeys: [],
            today: today,
            limit: 10,
            calendar: calendar
        )

        XCTAssertEqual(result.map(\.title), ["今天规律任务", "今天普通任务", "无日期任务"])
    }

    // MARK: - TodoTimeDisplayComposer

    func testTimeDisplayComposerReturnsNilWhenAllInputsNil() {
        XCTAssertNil(TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: nil, timeText: nil, dueHint: nil))
    }

    func testTimeDisplayComposerReturnsNilWhenAllInputsEmptyOrWhitespace() {
        XCTAssertNil(TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: nil, timeText: "   ", dueHint: ""))
    }

    func testTimeDisplayComposerFallsBackToDueHintWhenStructuredFieldsAbsent() {
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: nil, timeText: nil, dueHint: "明天下午3点"),
            "明天下午3点"
        )
    }

    func testTimeDisplayComposerUsesRelativeDateOverDueHint() {
        // Bug 2 核心修复：有 dueDate 时用相对日期，不再透传 LLM 的 dueHint 原文
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: "明天", timeText: nil, dueHint: "next Wednesday"),
            "明天"
        )
    }

    func testTimeDisplayComposerJoinsRelativeDateAndTime() {
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: "明天", timeText: "15:00", dueHint: nil),
            "明天 · 15:00"
        )
    }

    func testTimeDisplayComposerSkipsRelativeDateWhenRecurrencePresent() {
        // recurrenceRule 自带日期范围，relativeDateText 不重复展示
        let rule = RecurrenceRule(frequency: .daily)
        let result = TodoTimeDisplayComposer.compose(recurrenceRule: rule, relativeDateText: "明天", timeText: "15:00", dueHint: nil)
        XCTAssertNotNil(result)
        XCTAssertFalse(result?.contains("明天") ?? true, "should not duplicate relative date when recurrence present")
    }

    func testTimeDisplayComposerUsesOnlyTimeTextWhenNoRecurrence() {
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: nil, timeText: "15:00", dueHint: "下午三点"),
            "15:00"
        )
    }

    func testTimeDisplayComposerJoinsRecurrenceAndTimeText() throws {
        let rule = RecurrenceRule(frequency: .daily)
        let result = try XCTUnwrap(
            TodoTimeDisplayComposer.compose(recurrenceRule: rule, relativeDateText: nil, timeText: "15:00", dueHint: nil)
        )
        XCTAssertTrue(result.hasPrefix(rule.displayTextWithEndDate), "result should start with recurrence text: \(result)")
        XCTAssertTrue(result.contains("15:00"), "result should contain time text: \(result)")
        XCTAssertTrue(result.contains(" · "), "result should join with ' · ': \(result)")
    }

    func testTimeDisplayComposerDropsDueHintWhenStructuredFieldsPresent() throws {
        let rule = RecurrenceRule(frequency: .daily)
        let result = try XCTUnwrap(
            TodoTimeDisplayComposer.compose(recurrenceRule: rule, relativeDateText: nil, timeText: "15:00", dueHint: "每天下午三点")
        )
        XCTAssertFalse(result.contains("每天下午三点"), "should drop redundant dueHint: \(result)")
    }

    func testTimeDisplayComposerTrimsWhitespaceOnInputs() throws {
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(recurrenceRule: nil, relativeDateText: nil, timeText: "  15:00  ", dueHint: "  \n  "),
            "15:00"
        )
    }

    func testTimeDisplayComposerUsesTimeBucketWhenClockTimeIsAbsent() {
        XCTAssertEqual(
            TodoTimeDisplayComposer.compose(
                recurrenceRule: nil,
                relativeDateText: nil,
                timeText: nil,
                dueHint: "今天晚上去健身",
                timeBucketText: "晚上"
            ),
            "晚上"
        )
    }

    // MARK: - TodoDetailUpdate

    func testTodoDetailUpdateNormalizesClockTimeWithoutDueDate() {
        let update = TodoDetailUpdate(
            title: "无日期但带钟点标记",
            detail: nil,
            category: nil,
            priority: nil,
            dueDate: nil,
            hasDueTime: true,
            timeBucket: .evening,
            dueHint: nil,
            recurrenceRule: nil
        )

        XCTAssertFalse(update.hasDueTime)
        XCTAssertEqual(update.timeBucket, .evening)
    }

    // MARK: - TimeBucketResolver

    func testTimeBucketResolverPrefersClockTimeOverConflictingExplicitBucket() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let dueDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 15)))

        XCTAssertEqual(
            TimeBucketResolver.effective(explicitBucket: .morning, dueDate: dueDate, hasDueTime: true, calendar: calendar),
            .afternoon
        )
    }

    func testTimeBucketResolverDerivesClockTimeAndFallsBackToAnytime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 5)))
        let afternoon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 12)))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 23)))

        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: morning, hasDueTime: true, calendar: calendar), .morning)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: afternoon, hasDueTime: true, calendar: calendar), .afternoon)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: evening, hasDueTime: true, calendar: calendar), .evening)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: nil, hasDueTime: false, calendar: calendar), .anytime)
    }

    // MARK: - TodoRelativeDateFormatter

    func testRelativeDateFormatterToday() {
        let result = TodoRelativeDateFormatter.format(Date())
        XCTAssertNotNil(result)
        XCTAssertFalse(result.isEmpty)
    }

    func testRelativeDateFormatterTomorrow() {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let result = TodoRelativeDateFormatter.format(tomorrow)
        XCTAssertNotNil(result)
        XCTAssertFalse(result.isEmpty)
    }

    func testRelativeDateFormatterConsistency() {
        // 同一个日期多次格式化结果应一致（确定性）
        let date = Calendar.current.date(byAdding: .day, value: 3, to: Date())!
        let r1 = TodoRelativeDateFormatter.format(date)
        let r2 = TodoRelativeDateFormatter.format(date)
        XCTAssertEqual(r1, r2)
    }

    // MARK: - RelativeDueLabel

    func testRelativeDueLabelClassifiesOverdueTodayTomorrowAndFuture() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let future = try XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: today))

        XCTAssertEqual(RelativeDueLabel.status(dueDate: yesterday, isCompleted: false, recurrenceRule: nil, now: today, calendar: calendar), .overdue)
        XCTAssertEqual(RelativeDueLabel.status(dueDate: today, isCompleted: false, recurrenceRule: nil, now: today, calendar: calendar), .today)
        XCTAssertEqual(RelativeDueLabel.status(dueDate: tomorrow, isCompleted: false, recurrenceRule: nil, now: today, calendar: calendar), .tomorrow)
        XCTAssertEqual(RelativeDueLabel.status(dueDate: future, isCompleted: false, recurrenceRule: nil, now: today, calendar: calendar), .future(future))
    }

    func testRelativeDueLabelHidesCompletedAndRecurringTasks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))

        XCTAssertNil(RelativeDueLabel.status(dueDate: yesterday, isCompleted: true, recurrenceRule: nil, now: today, calendar: calendar))
        XCTAssertNil(RelativeDueLabel.status(dueDate: yesterday, isCompleted: false, recurrenceRule: RecurrenceRule(frequency: .daily), now: today, calendar: calendar))
    }

    func testRelativeDueLabelMarksTimedTaskOverdueOncePastClockTimeSameDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 12, minute: 0)))
        let sameDayEvening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 23, minute: 21)))
        let sameDayMorning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 9, minute: 0)))

        // 今天 12:00 的定时任务，23:21 看 → 过期（带钟点、时刻已过）。
        XCTAssertEqual(RelativeDueLabel.status(dueDate: noon, isCompleted: false, recurrenceRule: nil, hasDueTime: true, now: sameDayEvening, calendar: calendar), .overdue)
        // 今天 12:00 的定时任务，09:00 看 → 今天（还没到点）。
        XCTAssertEqual(RelativeDueLabel.status(dueDate: noon, isCompleted: false, recurrenceRule: nil, hasDueTime: true, now: sameDayMorning, calendar: calendar), .today)
        // 无钟点（模糊时段/时段⇒今天）今天任务，23:21 看 → 今天，不误判过期。
        XCTAssertEqual(RelativeDueLabel.status(dueDate: noon, isCompleted: false, recurrenceRule: nil, hasDueTime: false, now: sameDayEvening, calendar: calendar), .today)
    }

    // MARK: - TodoScheduleDefaults（时段⇒今天）

    func testTodoScheduleDefaultsBucketWithoutDateFallsToToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 23, minute: 21)))
        let startOfToday = calendar.startOfDay(for: now)

        // 有模糊时段、无日期、无钟点 → 补今天。
        XCTAssertEqual(TodoScheduleDefaults.effectiveDueDate(resolvedDate: nil, hasDueTime: false, timeBucket: .morning, now: now, calendar: calendar), startOfToday)
        // 无时段、无日期 → 仍 nil（保持 Unscheduled）。
        XCTAssertNil(TodoScheduleDefaults.effectiveDueDate(resolvedDate: nil, hasDueTime: false, timeBucket: nil, now: now, calendar: calendar))
        // anytime 不算显式时段 → nil。
        XCTAssertNil(TodoScheduleDefaults.effectiveDueDate(resolvedDate: nil, hasDueTime: false, timeBucket: .anytime, now: now, calendar: calendar))
        // 已有日期 → 原样返回，不覆盖。
        let explicit = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 20)))
        XCTAssertEqual(TodoScheduleDefaults.effectiveDueDate(resolvedDate: explicit, hasDueTime: false, timeBucket: .morning, now: now, calendar: calendar), explicit)
    }

    func testTimeBucketResolverBoundariesLockNoonToAfternoon() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func at(_ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: hour, minute: minute)))
        }
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(4, 59), hasDueTime: true, calendar: calendar), .evening)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(5, 0), hasDueTime: true, calendar: calendar), .morning)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(11, 59), hasDueTime: true, calendar: calendar), .morning)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(12, 0), hasDueTime: true, calendar: calendar), .afternoon)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(17, 59), hasDueTime: true, calendar: calendar), .afternoon)
        XCTAssertEqual(TimeBucketResolver.effective(explicitBucket: nil, dueDate: try at(18, 0), hasDueTime: true, calendar: calendar), .evening)
    }

    // MARK: - TimeBucket.inferred(fromHint:)（dueHint 时段反哺）

    /// 模型漏给 time_bucket 时,客户端从 due_hint 原文反哺时段。
    /// 覆盖用户实际踩到的场景:"明天下午去公园" → 确认页显示对、落库时段丢失。
    func testInferredBucketParsesChineseTimeOfDayKeywords() {
        XCTAssertEqual(TimeBucket.inferred(fromHint: "明天上午"), .morning)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "明天下午"), .afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "今晚"), .evening)
        // 中午/正午与 TimeBucketResolver 钟点口径一致(noon → afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "明天中午"), .afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "正午"), .afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "傍晚吃完饭"), .evening)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "深夜"), .evening)
    }

    /// MVP 三语的英文/日文词典命中;英文大小写不敏感。
    func testInferredBucketParsesEnglishAndJapaneseKeywords() {
        XCTAssertEqual(TimeBucket.inferred(fromHint: "tomorrow morning"), .morning)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "Tomorrow Afternoon"), .afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "tonight"), .evening)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "明日午前"), .morning)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "明日の午後"), .afternoon)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "今夜"), .evening)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "夕方"), .evening)
    }

    /// 无时段词 / nil / 空白 → 不反哺(不能凭空造时段)。
    func testInferredBucketReturnsNilForNoKeywordOrEmpty() {
        XCTAssertNil(TimeBucket.inferred(fromHint: "明天"))
        XCTAssertNil(TimeBucket.inferred(fromHint: "这周末"))
        XCTAssertNil(TimeBucket.inferred(fromHint: "next Wednesday"))
        XCTAssertNil(TimeBucket.inferred(fromHint: nil))
        XCTAssertNil(TimeBucket.inferred(fromHint: "  "))
    }

    /// 区间表达多词命中 → 取文本中最先出现者(起点)。
    func testInferredBucketPicksFirstOccurrenceWhenMultipleKeywords() {
        XCTAssertEqual(TimeBucket.inferred(fromHint: "上午10点到下午2点"), .morning)
        XCTAssertEqual(TimeBucket.inferred(fromHint: "下午到晚上"), .afternoon)
    }

    /// memberwise init:time_bucket 缺失时出生点即反哺(下游落库/展示全链路继承)。
    func testExtractedTodoBackfillsTimeBucketFromDueHintWhenModelOmitsIt() {
        let todo = ExtractedTodo(title: "去公园", detail: "明天下午去公园", dueHint: "明天下午", categoryHint: .life)
        XCTAssertEqual(todo.timeBucket, .afternoon)
        XCTAssertNil(todo.dueTime)
    }

    /// AI 响应解码:time_bucket=null + due_hint="明天下午" → 反哺 afternoon。
    func testExtractedTodoDecodingBackfillsTimeBucketFromDueHint() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000010",
                "title": "去公园",
                "detail": "明天下午去公园",
                "due_date": "2026-10-07",
                "due_hint": "明天下午",
                "due_time": null,
                "time_bucket": null,
                "priority": "normal",
                "category_hint": "life"
            }],
            "ignored": ""
        }
        """
        let decoder = JSONCoding.makeResponseDecoder()

        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))
        XCTAssertEqual(result.todos[0].timeBucket, .afternoon)
    }

    /// 解码路径的 explicit 优先(生产 decoder):模型给了 time_bucket 时反哺不得覆盖。
    /// 回归守护:曾因 CodingKeys 显式 snake raw 与 convertFromSnakeCase 策略不匹配,
    /// time_bucket 在生产解码里恒为 nil(模型给了也被丢,反哺变成唯一来源)。
    func testExtractedTodoDecodingKeepsExplicitBucketOverBackfill() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000011",
                "title": "上普拉提课",
                "detail": "明天上午去上普拉提课",
                "due_hint": "明天下午去公园前先上课",
                "due_time": null,
                "time_bucket": "morning",
                "priority": "normal",
                "category_hint": "health"
            }],
            "ignored": ""
        }
        """
        let result = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))
        XCTAssertEqual(result.todos[0].timeBucket, .morning, "explicit time_bucket 应被生产 decoder 读到且优先于 due_hint 反哺")
    }

    /// explicit time_bucket 优先,反哺不覆盖模型的显式判断。
    func testExtractedTodoKeepsExplicitBucketOverBackfill() {
        let todo = ExtractedTodo(title: "去公园", detail: "明天下午去公园", dueHint: "明天下午", timeBucket: .morning, categoryHint: .life)
        XCTAssertEqual(todo.timeBucket, .morning)
    }

    /// 钟点优先不变式:due_hint 带时段词但模型同时给了 due_time → 不反哺,
    /// 时段由钟点在 TimeBucketResolver 推导(避免与钟点矛盾的独立时段)。
    func testExtractedTodoSkipsBackfillWhenDueTimePresent() {
        let todo = ExtractedTodo(title: "开会", detail: "明天下午3点开会", dueHint: "明天下午3点", dueTime: "15:00", categoryHint: .work)
        XCTAssertNil(todo.timeBucket)
    }

    // MARK: - TodoDueDateResolver (N days offset)

    func testDueDateResolverParsesNDaysFromNow() throws {
        let reference = Date()
        let calendar = Calendar.current
        let result = try XCTUnwrap(TodoDueDateResolver.resolve(
            dueHint: "3 days from now", referenceDate: reference, calendar: calendar
        ))
        XCTAssertEqual(calendar.startOfDay(for: result), calendar.startOfDay(for: calendar.date(byAdding: .day, value: 3, to: reference)!))
    }

    func testDueDateResolverParsesSpelledOutDays() throws {
        let reference = Date()
        let calendar = Calendar.current
        let result = try XCTUnwrap(TodoDueDateResolver.resolve(
            dueHint: "three days from now", referenceDate: reference, calendar: calendar
        ))
        XCTAssertEqual(calendar.startOfDay(for: result), calendar.startOfDay(for: calendar.date(byAdding: .day, value: 3, to: reference)!))
    }

    func testDueDateResolverParsesInNDays() throws {
        let reference = Date()
        let calendar = Calendar.current
        let result = try XCTUnwrap(TodoDueDateResolver.resolve(
            dueHint: "in 5 days", referenceDate: reference, calendar: calendar
        ))
        XCTAssertEqual(calendar.startOfDay(for: result), calendar.startOfDay(for: calendar.date(byAdding: .day, value: 5, to: reference)!))
    }

    func testDueDateResolverParsesOtherEnglishDaysOffsets() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        for (hint, day) in [
            ("in one day", 5), ("in about 3 days", 7), ("within 3 days", 7), ("3 days later", 7),
            ("in 2-3 days", 7), ("in two or three days", 7), ("in another 3 days", 7), ("in the next 3 days", 7),
            ("call back after 3 days", 7), ("I have 3 days to finish the report", 7), ("only 3 days left to return it", 7),
            ("every day for 10 days, starting in 3 days", 7),
        ] {
            let result = try XCTUnwrap(TodoDueDateResolver.resolve(dueHint: hint, referenceDate: reference, calendar: calendar), hint)
            XCTAssertEqual(calendar.component(.day, from: result), day, hint)
        }
    }

    /// 「N days」说的是多久、多频繁,不是 N 天后。
    func testDueDateResolverIgnoresEnglishDayCountsThatAreNotOffsets() {
        for text in [
            "Take the antibiotics three times a day for the next 5 days", "Run every day for 10 days",
            "Stretch every day for ten days", "Stretch every day in the next 5 days", "Journal every day over the next 7 days",
            "In the next 5 days, take the antibiotics three times a day", "Take the pills daily and stop after 5 days",
            "Water the plants every 3 days", "Pack for a 5 day trip", "Order 30 days of contact lenses",
            "One day I want to learn piano",
        ] {
            XCTAssertNil(TodoDueDateResolver.resolve(dueHint: nil, title: text, detail: text), text)
        }
    }

    func testDueDateResolverParsesChineseDaysOffset() throws {
        let reference = Date()
        let calendar = Calendar.current
        let result = try XCTUnwrap(TodoDueDateResolver.resolve(
            dueHint: "三天后", referenceDate: reference, calendar: calendar
        ))
        XCTAssertEqual(calendar.startOfDay(for: result), calendar.startOfDay(for: calendar.date(byAdding: .day, value: 3, to: reference)!))
    }

    func testDueDateResolverParsesChineseDigitDaysOffset() throws {
        let reference = Date()
        let calendar = Calendar.current
        let result = try XCTUnwrap(TodoDueDateResolver.resolve(
            dueHint: "5天之后", referenceDate: reference, calendar: calendar
        ))
        XCTAssertEqual(calendar.startOfDay(for: result), calendar.startOfDay(for: calendar.date(byAdding: .day, value: 5, to: reference)!))
    }

    // MARK: - hasExplicitTimeCue (方案 3 兜底核心逻辑)

    /// 直接时间词(今天/明天/后天/today/tomorrow)命中即 true。
    func testHasExplicitTimeCueDirectTimeWords() {
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "今天交房租"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "明天开会"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "今晚去健身"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "后天截止"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Pay rent tomorrow"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Submit tonight"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Meeting day after tomorrow"))
    }

    /// weekday 词单独出现(无目标语义) → true。
    /// 覆盖"周日去健身""周五前交报告""on Friday"等合法时间状语。
    func testHasExplicitTimeCueWeekdayWithoutTargetSemantics() {
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "周日去健身"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "周五前交报告"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "周一开会"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Meeting on Friday"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Submit by Sunday"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Pay rent next Wednesday"))
    }

    /// weekday + 目标语义(prepare for / 为 X 准备) → false。
    /// 这是 bug 修复的核心场景:标题里的日期词不该被识别为 due_date。
    func testHasExplicitTimeCueWeekdayWithTargetSemantics() {
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "prepare for Sunday"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "Prepare for Sunday"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "get ready for Friday"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "prep for Monday"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "为周日聚会做准备"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "为周五的报告准备"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "为周六的考试打算"))
    }

    /// 模糊时段(这周末/月底等) → true。
    func testHasExplicitTimeCueFuzzyPeriods() {
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "这周末去爬山"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "本周末大扫除"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "下周末大扫除"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "月底前交税"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "月初交房租"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Go hiking this weekend"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Submit by end of month"))
    }

    /// 下周X / N天后 / in N days → true(明确未来时间)。
    func testHasExplicitTimeCueRelativeOffsets() {
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "下周三交房租"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "下周一开会"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "三天后开会"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "5天后交报告"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Meeting in 3 days"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "Submit three days from now"))
        XCTAssertTrue(TodoDueDateResolver.hasExplicitTimeCue(in: "next week"))
    }

    /// 空文本 / nil / 无时间词 → false。
    func testHasExplicitTimeCueEmptyAndIrrelevant() {
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: nil))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: ""))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "   "))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "买菜"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "Buy groceries"))
        XCTAssertFalse(TodoDueDateResolver.hasExplicitTimeCue(in: "准备面试"))
    }

    // MARK: - RecurrenceAnchorPolicy

    /// dateRowMode 三档判定:无重复→.dueDate;weekly+interval>1→.startAnchor;
    /// daily / weekly(interval==1) / monthly → .hidden。
    /// interval>=4(AI 几乎不返回的 fallback)也要进 .startAnchor,
    /// 因为 occurs() 的 weekly + interval>1 + 无 weekdays 分支同样依赖锚点。
    func testRecurrenceAnchorPolicyDateRowModeBranches() {
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: nil, interval: 1), .dueDate)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .daily, interval: 1), .hidden)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .weekly, interval: 1), .hidden)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .weekly, interval: 2), .startAnchor)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .weekly, interval: 3), .startAnchor)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .weekly, interval: 4), .startAnchor)
        XCTAssertEqual(RecurrenceAnchorPolicy.dateRowMode(frequency: .monthly, interval: 1), .hidden)
    }

    /// canAddClockTime:有 dueDate 或 有重复规则 即可。
    /// 关键回归点:(nil, .weekly) → true —— 切到双周/三周时 editedDueDate 还没补,
    /// 但「添加钟点」按钮必须可见,否则用户没法在 interval>1 时设钟点。
    func testRecurrenceAnchorPolicyCanAddClockTime() {
        XCTAssertFalse(RecurrenceAnchorPolicy.canAddClockTime(dueDate: nil, frequency: nil))
        XCTAssertTrue(RecurrenceAnchorPolicy.canAddClockTime(dueDate: Date(), frequency: nil))
        XCTAssertTrue(RecurrenceAnchorPolicy.canAddClockTime(dueDate: nil, frequency: .weekly))
        XCTAssertTrue(RecurrenceAnchorPolicy.canAddClockTime(dueDate: nil, frequency: .daily))
        XCTAssertTrue(RecurrenceAnchorPolicy.canAddClockTime(dueDate: nil, frequency: .monthly))
    }

    /// showsAnchorPrefix:.startAnchor 恒带;.dueDate 恒不带;
    /// .hidden 仅当锚点严格在今天之后才带(同日 / 过去 / nil 都不带)。
    func testRecurrenceAnchorPolicyShowsAnchorPrefix() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 26)))
        let sameDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 26)))
        let tomorrow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 27)))
        let yesterday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 25)))

        // .startAnchor 恒带,即使锚点为 nil(实际场景不会发生,但语义上要让前缀占位)
        XCTAssertTrue(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .startAnchor, anchor: nil, now: now, calendar: calendar))
        XCTAssertTrue(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .startAnchor, anchor: sameDay, now: now, calendar: calendar))

        // .dueDate 恒不带
        XCTAssertFalse(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .dueDate, anchor: sameDay, now: now, calendar: calendar))

        // .hidden:锚点在今天/过去/nil → false;严格在未来 → true
        XCTAssertFalse(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .hidden, anchor: nil, now: now, calendar: calendar))
        XCTAssertFalse(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .hidden, anchor: sameDay, now: now, calendar: calendar))
        XCTAssertFalse(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .hidden, anchor: yesterday, now: now, calendar: calendar))
        XCTAssertTrue(RecurrenceAnchorPolicy.showsAnchorPrefix(mode: .hidden, anchor: tomorrow, now: now, calendar: calendar))
    }

    /// 回归锁定:双周规则的 occurs(on:startDate:) 在锚点相差一周时结果翻转。
    /// 证明锚点必须可见可控——否则用户改不到「从哪一周开始」。
    func testBiweeklyOccursFlipsWhenAnchorShiftsByOneWeek() throws {
        let calendar = Calendar(identifier: .gregorian)
        let anchorMonday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 27)))   // 周一
        let nextMonday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3)))      // 下周一(应为 hit)
        let twoWeeksLater = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 10)))  // 双周后周一

        let rule = RecurrenceRule(frequency: .weekly, interval: 2, weekdays: [2])

        // 锚点 = 7/27:8/3 是一周后(不命中),8/10 是双周后(命中)
        XCTAssertFalse(rule.occurs(on: nextMonday, startDate: anchorMonday, calendar: calendar))
        XCTAssertTrue(rule.occurs(on: twoWeeksLater, startDate: anchorMonday, calendar: calendar))

        // 锚点前移一周 = 7/20:翻转 —— 8/3 现在是双周后(命中),8/10 变成三周后(不命中)
        let shiftedAnchor = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 20)))
        XCTAssertTrue(rule.occurs(on: nextMonday, startDate: shiftedAnchor, calendar: calendar))
        XCTAssertFalse(rule.occurs(on: twoWeeksLater, startDate: shiftedAnchor, calendar: calendar))
    }
}
