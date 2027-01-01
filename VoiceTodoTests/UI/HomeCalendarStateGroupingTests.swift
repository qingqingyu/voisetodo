import XCTest
@testable import VoiceTodo

/// `HomeCalendarState` 的分组不变量测试。
///
/// 覆盖四个 bug 的回归:
/// 1. 「未安排」不再撒谎:有 `timeBucket` 或 `dueHint` 的条目不应进 `unscheduledTodos`。
/// 2. `.rawFallback` 条目路由到 `unparsedTodos`,不混进 Today。
/// 3. 今天内部三层 tier(allDay → period → timed)顺序与 HTML 设计稿一致。
/// 4. 完成反馈「原地保留」:deferred 集合内的已完成条目留在原分区,不进「已完成」。
final class HomeCalendarStateGroupingTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)
    private var today: Date!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // 保险：清掉共享 startHour，避免上一条用例残留污染本类的 hour=0 前提。
        DayClock.appGroupDefaults.removeObject(forKey: DayClock.startHourKey)
        today = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 24))
        )
    }

    override func tearDownWithError() throws {
        // 与 setUp 对称：清掉本类可能 set 过的 startHour，避免影响后续测试类。
        DayClock.appGroupDefaults.removeObject(forKey: DayClock.startHourKey)
        try super.tearDownWithError()
    }

    // MARK: - 稍后大任务只露一步

    /// 该藏的条目在列表和月历格子里都不出现(有日期的行来自月历缓存,不是 todos)。
    func testHiddenLaterStepsAppearNowhere() throws {
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        var step = makeTodo(title: "过期的一步", dueDate: yesterday)
        var parent = makeTodo(title: "大任务", dueDate: nil)
        step.parentTodoId = parent.id
        parent.stepPlanRaw = try LaterStepPlan(steps: [LaterStep(title: "过期的一步", taskID: step.id)]).encoded()

        func state(today: Date) -> HomeCalendarState {
            HomeCalendarState.makeForTests(
                todos: [parent, step],
                selectedDate: yesterday,
                occurrencesByDay: [
                    TodoOccurrenceData.dayKey(for: yesterday, calendar: calendar): [
                        TodoOccurrenceData(todo: step, occurrenceDate: yesterday, isCompleted: false)
                    ]
                ],
                calendar: calendar,
                now: today,
                hiddenIDs: LaterSteps.hiddenIDs(in: [parent, step], today: today, calendar: calendar)
            )
        }

        // 那一步当天:露步骤,藏原任务。
        let sameDay = state(today: yesterday)
        XCTAssertEqual(sameDay.uncompletedOccurrences.map(\.todo.id), [step.id])
        XCTAssertTrue(sameDay.unscheduledTodos.isEmpty)
        XCTAssertFalse(sameDay.occurrencesByDay.values.joined().contains { $0.todo.id == parent.id })

        // 第二天:步骤收回,原任务回来。
        let nextDay = state(today: today)
        XCTAssertTrue(nextDay.uncompletedOccurrences.isEmpty)
        XCTAssertEqual(nextDay.unscheduledTodos.map(\.id), [parent.id])
        XCTAssertFalse(nextDay.occurrencesByDay.values.joined().contains { $0.todo.id == step.id })
    }

    // MARK: - 分组不再撒谎

    /// timeBucket=.afternoon + dueDate=nil → 进 pendingDateTodos,不进 unscheduledTodos。
    /// 回归用户报告的 bug:「下午寄快递」被错归到 Unscheduled。
    func testTimeBucketOnlyGoesToPendingDateNotUnscheduled() throws {
        let todo = makeTodo(title: "搬箱子", timeBucket: .afternoon, dueDate: nil)
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.pendingDateTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.unscheduledTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.unparsedTodos.contains { $0.id == todo.id })
    }

    /// dueHint="等会儿" + dueDate=nil → 进 pendingDateTodos(AI 返回了 hint 但没结构化日期)。
    func testDueHintOnlyGoesToPendingDateNotUnscheduled() throws {
        let todo = makeTodo(title: "拿咖啡", dueHint: "等会儿", dueDate: nil)
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.pendingDateTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.unscheduledTodos.contains { $0.id == todo.id })
    }

    /// 既无 timeBucket 也无 dueHint + dueDate=nil → 进 unscheduledTodos(「未定时间」组)。
    func testNoTimeSignalStaysInUnscheduled() throws {
        let todo = makeTodo(title: "要去重庆", dueDate: nil)
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.unscheduledTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.pendingDateTodos.contains { $0.id == todo.id })
    }

    /// extractionOutcome=.rawFallback → 进 unparsedTodos,不进其他三个组。
    func testRawFallbackOutcomeGoesToUnparsed() throws {
        let todo = makeTodo(
            title: "下午3:00开会下午4:00有用下午6:",
            dueDate: nil,
            extractionOutcome: .rawFallback
        )
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.unparsedTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.unscheduledTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.pendingDateTodos.contains { $0.id == todo.id })
    }

    /// 已完成的 rawFallback 条目进 completedUnscheduledTodos,不进 unparsedTodos。
    /// 已完成 Section 不分原 outcome,统一归档。
    /// 注:`completedAt: today` 必传——`completedUnscheduledTodos` 自 bug 修复后
    /// 按「完成日」归档,无 completedAt 的条目不进任何一天(详见下方边界测试)。
    func testCompletedRawFallbackGoesToCompletedSection() throws {
        let todo = makeTodo(
            title: "原文片段",
            dueDate: nil,
            extractionOutcome: .rawFallback,
            isCompleted: true,
            completedAt: today
        )
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.completedUnscheduledTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.unparsedTodos.contains { $0.id == todo.id })
    }

    // MARK: - 复盘批量出口的落点回归(2026-09-01 拍板 3,docs/todo-review-flow-v2.md)

    /// 批量出口写出的**精确字段组合**:dueDate=nil + timeBucket=nil + dueHint=""
    /// (空串,不是 nil——updateFull 的三态语义里空串才是清除)→ 必须落
    /// 「稍后」(unscheduledTodos)。空串路径与 nil 不同,单独锁住。
    func testBatchExitClearedFieldsLandInUnscheduled() throws {
        let todo = makeTodo(title: "批量推后的老任务", dueHint: "", dueDate: nil)
        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(state.unscheduledTodos.contains { $0.id == todo.id })
        XCTAssertFalse(state.pendingDateTodos.contains { $0.id == todo.id },
                       "只清日期不清时段信号会落「待定日期」——批量出口最大的坑")
    }

    // MARK: - 已完成无日期任务按「完成日」归档

    /// 主 bug 修复:无日期任务完成 → 只出现在「完成那天」的已完成区,
    /// 不再撒谎成「每一天都有」。回归 docs/completed-unscheduled-todo-placement.md。
    func testCompletedUnscheduledTodoOnlyShownOnCompletionDay() throws {
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let todo = makeTodo(
            title: "随手记的事",
            dueDate: nil,
            isCompleted: true,
            completedAt: today
        )

        let stateToday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )
        let stateYesterday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: yesterday, calendar: calendar
        )

        XCTAssertTrue(stateToday.completedUnscheduledTodos.contains { $0.id == todo.id },
                      "完成当天应出现在已完成区")
        XCTAssertFalse(stateYesterday.completedUnscheduledTodos.contains { $0.id == todo.id },
                       "其他日期不应出现——修复前 bug 是每一天都出现")
    }

    /// 回看历史日:文档第 110 行验收项「次日再打开 App 看昨天 → 确认条目仍在昨天的
    /// 已完成区」。若把 filter 退化成 `calendar.isDateInToday(completedAt)` 此测试会失败。
    func testCompletedUnscheduledTodoVisibleOnPastCompletionDay() throws {
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let todo = makeTodo(
            title: "昨天做完的",
            dueDate: nil,
            isCompleted: true,
            completedAt: yesterday
        )

        let stateLookingAtYesterday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: yesterday, calendar: calendar
        )
        let stateLookingAtToday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(stateLookingAtYesterday.completedUnscheduledTodos.contains { $0.id == todo.id },
                      "回看完成日当天应能看到该条目(历史不断层)")
        XCTAssertFalse(stateLookingAtToday.completedUnscheduledTodos.contains { $0.id == todo.id },
                       "完成日的次日不应再看到该条目")
    }

    /// 边界 1:历史数据 `completedAt == nil`(模型字段补全前完成的老条目)
    /// 不显示在任何一天。不兜底塞进今天,避免陈年条目涌入。
    func testCompletedUnscheduledTodoNilCompletedAtShownNowhere() throws {
        let todo = makeTodo(
            title: "上古时代完成的",
            dueDate: nil,
            isCompleted: true,
            completedAt: nil
        )

        let state = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )

        XCTAssertFalse(state.completedUnscheduledTodos.contains { $0.id == todo.id },
                       "completedAt=nil 的历史数据不应进任何一天")
    }

    /// 边界 2:取消完成(uncheck)→ 自动离开已完成区,回到未完成分区。
    /// filter 结构上天然成立(未完成组都 !$0.isCompleted),测试兜底验证。
    func testUncheckRemovesFromCompletedSection() throws {
        let completed = makeTodo(
            title: "做完了又取消",
            dueDate: nil,
            isCompleted: true,
            completedAt: today
        )
        let unchecked = makeTodo(
            title: "做完了又取消",
            dueDate: nil,
            isCompleted: false,
            completedAt: nil
        )

        let stateCompleted = HomeCalendarState.makeForTests(
            todos: [completed], selectedDate: today, calendar: calendar
        )
        let stateUnchecked = HomeCalendarState.makeForTests(
            todos: [unchecked], selectedDate: today, calendar: calendar
        )

        XCTAssertTrue(stateCompleted.completedUnscheduledTodos.contains { $0.id == completed.id })
        XCTAssertFalse(stateUnchecked.completedUnscheduledTodos.contains { $0.id == unchecked.id },
                       "uncheck 后不应再出现在已完成区")
        XCTAssertTrue(stateUnchecked.unscheduledTodos.contains { $0.id == unchecked.id },
                      "uncheck 后回到未完成分区(此处无 timeBucket/dueHint → unscheduled)")
    }

    // MARK: - 今天内三层 tier 顺序

    /// 顺序必须与 HTML 设计稿 line 326-367 一致:整天 → 时段(chronological)→ 按时间(asc)。
    func testTierOrderAllDayFirstThenPeriodThenTimed() throws {
        let timed = makeOccurrence(
            title: "去游泳",
            dueDate: makeDate(hour: 18, minute: 0),
            hasDueTime: true
        )
        let allDay = makeOccurrence(title: "去学车", dueDate: today, hasDueTime: false)
        let afternoon = makeOccurrence(
            title: "寄快递",
            dueDate: today,
            hasDueTime: false,
            timeBucket: .afternoon
        )

        let state = HomeCalendarState.makeForTests(
            todos: [],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [timed, allDay, afternoon]
            ],
            calendar: calendar
        )

        let tiers = state.tieredUncompletedOccurrences.map(\.tier)
        XCTAssertEqual(tiers, [.allDay, .period(.afternoon), .timed])
    }

    /// 多个时段按 TimeBucket.chronologicalOrder 聚合:morning → afternoon → evening。
    func testPeriodTiersInChronologicalOrder() throws {
        let evening = makeOccurrence(
            title: "看剧", dueDate: today, hasDueTime: false, timeBucket: .evening
        )
        let morning = makeOccurrence(
            title: "晨跑", dueDate: today, hasDueTime: false, timeBucket: .morning
        )
        let afternoon = makeOccurrence(
            title: "寄快递", dueDate: today, hasDueTime: false, timeBucket: .afternoon
        )

        let state = HomeCalendarState.makeForTests(
            todos: [],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [evening, morning, afternoon]
            ],
            calendar: calendar
        )

        let tiers = state.tieredUncompletedOccurrences.map(\.tier)
        XCTAssertEqual(tiers, [.period(.morning), .period(.afternoon), .period(.evening)])
    }

    /// 同一 tier 内,timed 按 dueDate 升序。
    func testTimedTierSortedByDueDateAscending() throws {
        let early = makeOccurrence(
            title: "早饭", dueDate: makeDate(hour: 7, minute: 30), hasDueTime: true
        )
        let late = makeOccurrence(
            title: "晚饭", dueDate: makeDate(hour: 19, minute: 0), hasDueTime: true
        )
        let noon = makeOccurrence(
            title: "午饭", dueDate: makeDate(hour: 12, minute: 0), hasDueTime: true
        )

        let state = HomeCalendarState.makeForTests(
            todos: [],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [late, early, noon]
            ],
            calendar: calendar
        )

        let timed = state.tieredUncompletedOccurrences.first { $0.tier == .timed }
        XCTAssertEqual(timed?.items.map(\.todo.title), ["早饭", "午饭", "晚饭"])
    }

    /// allDay tier 完全不出现(没有 hasDueTime==false && timeBucket==nil 的 occurrence 时)。
    func testAllDayTierOmittedWhenEmpty() throws {
        let timed = makeOccurrence(
            title: "去游泳", dueDate: makeDate(hour: 18, minute: 0), hasDueTime: true
        )
        let state = HomeCalendarState.makeForTests(
            todos: [],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [timed]
            ],
            calendar: calendar
        )

        let tiers = state.tieredUncompletedOccurrences.map(\.tier)
        XCTAssertEqual(tiers, [.timed])
    }

    // MARK: - 已完成无日期任务在 startHour>0 下与回顾页同源

    /// 缺陷 3 回归：startHour=3 时，凌晨 1:30 完成的无日期任务属于前一用户日。
    /// 修复前 `calendar.isDate(completedAt, inSameDayAs: selectedDate)` 把它归到完成当天的
    /// 自然日（3/16），与 ReviewAggregator 的用户日归档（3/15）分裂。
    /// 修复后用 `isSameUserDay(completedAt, userDayStart(onNaturalDay: selectedDate))`，
    /// 首页应把这条任务归到「3/15 已完成」分区，与回顾页一致。
    ///
    /// 时区用 Asia/Shanghai 显式注入，避免本类默认 calendar（无时区设置）在
    /// bySettingHour 上产生歧义。
    func testCompletedUnscheduledTodoAt1AMHour3_belongsToPreviousUserDay() throws {
        DayClock.setStartHour(3)
        var shanghaiCalendar = Calendar(identifier: .gregorian)
        shanghaiCalendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        let completedAt = try XCTUnwrap(shanghaiCalendar.date(
            from: DateComponents(year: 2026, month: 3, day: 16, hour: 1, minute: 30)
        ))
        let todo = TodoItemData(
            title: "凌晨做完的无日期任务",
            dueDate: nil,
            isCompleted: true,
            completedAt: completedAt
        )

        // selectedDate = 3/15 自然日 0 点（用户日 3/15 的自然日锚）。
        let selectedDay = try XCTUnwrap(shanghaiCalendar.date(from: DateComponents(year: 2026, month: 3, day: 15)))
        let statePrev = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: selectedDay, calendar: shanghaiCalendar
        )
        // selectedDate = 3/16 自然日 0 点（用户日 3/16 的自然日锚）。
        let selectedDayNext = try XCTUnwrap(shanghaiCalendar.date(from: DateComponents(year: 2026, month: 3, day: 16)))
        let stateNext = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: selectedDayNext, calendar: shanghaiCalendar
        )

        XCTAssertTrue(
            statePrev.completedUnscheduledTodos.contains { $0.id == todo.id },
            "凌晨 1:30 完成的任务应归到前一用户日 3/15（与回顾页同源）"
        )
        XCTAssertFalse(
            stateNext.completedUnscheduledTodos.contains { $0.id == todo.id },
            "凌晨 1:30 完成的任务不应归到完成当天的自然日 3/16（修复前的 bug）"
        )

        // 闸门：与 ReviewAggregator 的归属必须一致。
        let aggregatorExpected = DayClock.startOfUserDay(for: completedAt, calendar: shanghaiCalendar)
        let homeAssigned = statePrev.selectedDate // 已归一化的自然日 0 点
        XCTAssertTrue(
            DayClock.isSameUserDay(aggregatorExpected, DayClock.userDayStart(onNaturalDay: homeAssigned, calendar: shanghaiCalendar), calendar: shanghaiCalendar),
            "首页归到的日子必须与 ReviewAggregator 同源"
        )
    }

    /// 零回归闸门：startHour=0 时本类原有 13 条用例的口径不变。
    /// 凌晨 1:30 完成的任务在 hour=0 下仍归到完成当天的自然日（与修复前一致）。
    func testCompletedUnscheduledTodoAt1AMHour0_belongsToSameNaturalDay() throws {
        // hour=0 是默认（setUp 已清），不显式 setStartHour。
        let completedAt = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2026, month: 7, day: 24, hour: 1, minute: 30)
        ))
        let todo = TodoItemData(
            title: "凌晨做完的无日期任务",
            dueDate: nil,
            isCompleted: true,
            completedAt: completedAt
        )

        let stateToday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: today, calendar: calendar
        )
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let stateYesterday = HomeCalendarState.makeForTests(
            todos: [todo], selectedDate: yesterday, calendar: calendar
        )

        XCTAssertTrue(
            stateToday.completedUnscheduledTodos.contains { $0.id == todo.id },
            "hour=0 时凌晨 1:30 完成应归到当自然日（零回归）"
        )
        XCTAssertFalse(
            stateYesterday.completedUnscheduledTodos.contains { $0.id == todo.id },
            "hour=0 时不应归到昨天"
        )
    }

    // MARK: - 完成反馈原地保留(deferredCompletionIDs)

    /// 「原地保留」修订:deferred 集合内的已完成条目留在原分区(当日 tier /
    /// 稍后 / 待定日期),「已完成」分区到点前不含它(防同一行双处渲染)。
    /// 回归 bug:完成当拍行即被移进底部已完成区,0.22s 后爆花在空槽上"凭空"炸开,
    /// 勾号 trim 描画也从未在原位播过。同一份数据 + 空 deferred 集合 = 旧归档行为。
    func testDeferredCompletionStaysInPlaceAndOutOfCompletedSection() throws {
        let timed = TodoOccurrenceData(
            todo: makeTodo(
                title: "带钟点的",
                dueDate: makeDate(hour: 9, minute: 0),
                hasDueTime: true,
                isCompleted: true,
                completedAt: today
            ),
            occurrenceDate: today,
            isCompleted: true
        )
        let later = makeTodo(title: "稍后任务", dueDate: nil)
        let completedUnscheduled = makeTodo(
            title: "完成的稍后任务", dueDate: nil, isCompleted: true, completedAt: today
        )
        let completedPendingDate = makeTodo(
            title: "完成的待定日期", timeBucket: .afternoon, dueDate: nil,
            isCompleted: true, completedAt: today
        )
        let deferred: Set<UUID> = [timed.todo.id, completedUnscheduled.id, completedPendingDate.id]

        let state = HomeCalendarState.makeForTests(
            todos: [later, completedUnscheduled, completedPendingDate],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [timed]
            ],
            calendar: calendar,
            deferredCompletionIDs: deferred
        )

        // 当日 tier:deferred 已完成 occurrence 留在原 tier。
        let timedTier = state.tieredUncompletedOccurrences.first { $0.tier == .timed }
        XCTAssertEqual(timedTier?.items.map(\.todo.id), [timed.todo.id])
        // 稍后 / 待定日期:deferred 已完成条目各留原分区。
        XCTAssertTrue(state.unscheduledTodos.contains { $0.id == completedUnscheduled.id })
        XCTAssertTrue(state.pendingDateTodos.contains { $0.id == completedPendingDate.id })
        // 「已完成」分区到点前不含 deferred 条目。
        XCTAssertTrue(state.completedOccurrences.isEmpty)
        XCTAssertTrue(state.completedUnscheduledTodos.isEmpty)

        // 空 deferred 集合(到点移出后)= 旧归档行为,零回归。
        let archived = HomeCalendarState.makeForTests(
            todos: [later, completedUnscheduled, completedPendingDate],
            selectedDate: today,
            occurrencesByDay: [
                TodoOccurrenceData.dayKey(for: today, calendar: calendar): [timed]
            ],
            calendar: calendar
        )
        XCTAssertEqual(archived.completedOccurrences.map(\.todo.id), [timed.todo.id])
        XCTAssertEqual(
            Set(archived.completedUnscheduledTodos.map(\.id)),
            [completedUnscheduled.id, completedPendingDate.id]
        )
        XCTAssertTrue(archived.unscheduledTodos.contains { $0.id == later.id })
    }

    // MARK: - 进度条口径:「稍后」/「待定日期」计入(2026-10-09 拍板)

    /// `hasTimeSignal`:timeBucket / 非空 dueHint(含空白串判空)任一命中即真,
    /// 空串与 nil 同义(批量出口清日期写空串,见 testBatchExitClearedFieldsLandInUnscheduled)。
    func testHasTimeSignalClassification() throws {
        XCTAssertTrue(HomeCalendarState.hasTimeSignal(makeTodo(title: "a", timeBucket: .afternoon, dueDate: nil)))
        XCTAssertTrue(HomeCalendarState.hasTimeSignal(makeTodo(title: "b", dueHint: "等会儿", dueDate: nil)))
        XCTAssertFalse(HomeCalendarState.hasTimeSignal(makeTodo(title: "c", dueDate: nil)))
        XCTAssertFalse(HomeCalendarState.hasTimeSignal(makeTodo(title: "d", dueHint: "  ", dueDate: nil)))
        XCTAssertFalse(HomeCalendarState.hasTimeSignal(makeTodo(title: "e", dueHint: "", dueDate: nil)))
    }

    /// `isLaterActiveTodo` 排除项:有日期安排 / unparsed / 已放弃 / 已归档完成
    /// 均不属于「稍后 + 待定日期」母集;deferred 原地保留的已完成条目属于。
    func testIsLaterActiveTodoExclusions() throws {
        var abandoned = makeTodo(title: "划掉的", dueDate: nil)
        abandoned.abandonedAt = today

        XCTAssertTrue(HomeCalendarState.isLaterActiveTodo(
            makeTodo(title: "稍后", dueDate: nil), deferredCompletionIDs: []
        ))
        XCTAssertTrue(HomeCalendarState.isLaterActiveTodo(
            makeTodo(title: "待定", timeBucket: .morning, dueDate: nil), deferredCompletionIDs: []
        ))
        XCTAssertFalse(HomeCalendarState.isLaterActiveTodo(
            makeTodo(title: "有日期", dueDate: today), deferredCompletionIDs: []
        ), "有日期任务走当日 occurrence 统计,不计 later")
        XCTAssertFalse(HomeCalendarState.isLaterActiveTodo(
            makeTodo(title: "没识别", dueDate: nil, extractionOutcome: .rawFallback),
            deferredCompletionIDs: []
        ), "unparsed 不计入进度条(2026-10-09 拍板)")
        XCTAssertFalse(HomeCalendarState.isLaterActiveTodo(abandoned, deferredCompletionIDs: []))
        let archivedDone = makeTodo(title: "已完成", dueDate: nil, isCompleted: true, completedAt: today)
        XCTAssertFalse(HomeCalendarState.isLaterActiveTodo(archivedDone, deferredCompletionIDs: []))
        XCTAssertTrue(HomeCalendarState.isLaterActiveTodo(
            archivedDone, deferredCompletionIDs: [archivedDone.id]
        ), "deferred 原地保留期间仍属 later 母集")
    }

    /// `laterActiveCounts` 的 deferred 交接不变量:勾选瞬间(条目在 deferred 集合内)
    /// total 与 completed 同步计入,圆环前进;归档(移出集合)后 later 侧让位,
    /// 由「当日完成的无日期任务」段接上——两侧合计恒定,不双计。
    func testLaterActiveCountsDeferredHandoff() throws {
        let doneDeferred = makeTodo(title: "刚勾的", dueDate: nil, isCompleted: true, completedAt: today)
        let pending = makeTodo(title: "还没做", dueDate: nil)

        // 勾选瞬间(0.75s 原地保留期内):2 条都在 later,其中 1 条已完成。
        let during = HomeCalendarState.laterActiveCounts(
            todos: [doneDeferred, pending], deferredCompletionIDs: [doneDeferred.id]
        )
        XCTAssertEqual(during.total, 2)
        XCTAssertEqual(during.completed, 1)

        // 归档后(移出 deferred):later 侧只剩未完成那条,已完成让位给
        // selectedDayStats 的 completedUnscheduledToday 段(排除 deferred,见其注释)。
        let after = HomeCalendarState.laterActiveCounts(
            todos: [doneDeferred, pending], deferredCompletionIDs: []
        )
        XCTAssertEqual(after.total, 1)
        XCTAssertEqual(after.completed, 0)
    }

    /// 统计与分组的一致性:同一输入下,`laterActiveCounts.total` 恒等于
    /// `unscheduledTodos + pendingDateTodos` 两分区条数之和——进度条分母与列表
    /// 可见条目严格同源,防两处口径再漂移。
    func testLaterActiveCountsMatchGroupingSections() throws {
        let todos = [
            makeTodo(title: "稍后A", dueDate: nil),
            makeTodo(title: "稍后B", dueDate: nil),
            makeTodo(title: "待定A", timeBucket: .evening, dueDate: nil),
            makeTodo(title: "有日期", dueDate: today),
            makeTodo(title: "没识别", dueDate: nil, extractionOutcome: .unparsed),
            makeTodo(title: "归档完成", dueDate: nil, isCompleted: true, completedAt: today)
        ]
        let state = HomeCalendarState.makeForTests(todos: todos, selectedDate: today, calendar: calendar)
        let counts = HomeCalendarState.laterActiveCounts(todos: todos, deferredCompletionIDs: [])

        XCTAssertEqual(
            counts.total,
            state.unscheduledTodos.count + state.pendingDateTodos.count
        )
        XCTAssertEqual(counts.total, 3)
        XCTAssertEqual(counts.completed, 0)
    }

    // MARK: - 长按「移到稍后」(2026-11)

    /// `canMoveToLater`:有日期、未完成、不重复、已识别 → 可以移。
    func testCanMoveToLaterDatedTodo() throws {
        XCTAssertTrue(HomeCalendarState.canMoveToLater(makeTodo(title: "有日期", dueDate: today)))
        XCTAssertTrue(HomeCalendarState.canMoveToLater(
            makeTodo(title: "有钟点", dueDate: today, hasDueTime: true)
        ))
    }

    /// 无日期但有 timeBucket(「待定日期」)→ 可以移,移的时候把时段清掉。
    func testCanMoveToLaterPendingDateWithTimeBucket() throws {
        XCTAssertTrue(HomeCalendarState.canMoveToLater(
            makeTodo(title: "待定-时段", timeBucket: .afternoon, dueDate: nil)
        ))
    }

    /// 无日期、只有 dueHint(「待定日期」)→ 可以移。
    func testCanMoveToLaterPendingDateWithDueHintOnly() throws {
        XCTAssertTrue(HomeCalendarState.canMoveToLater(
            makeTodo(title: "待定-提示", dueHint: "下周", dueDate: nil)
        ))
    }

    /// 无日期、无时间信号:已经在「稍后」里 → 不可以移。
    func testCanMoveToLaterAlreadyInLaterReturnsFalse() throws {
        XCTAssertFalse(HomeCalendarState.canMoveToLater(makeTodo(title: "稍后", dueDate: nil)))
    }

    /// 无日期、dueHint 只有空白:等同无时间信号 → 不可以移。
    func testCanMoveToLaterWhitespaceDueHintReturnsFalse() throws {
        XCTAssertFalse(HomeCalendarState.canMoveToLater(
            makeTodo(title: "空白提示", dueHint: "   ", dueDate: nil)
        ))
    }

    /// 重复任务本期不支持 → false(有日期和无日期都一样)。
    func testCanMoveToLaterRecurringReturnsFalse() throws {
        var dated = makeTodo(title: "重复-有日期", dueDate: today)
        dated.recurrenceRule = RecurrenceRule(frequency: .daily)
        var undated = makeTodo(title: "重复-无日期", dueDate: nil)
        undated.recurrenceRule = RecurrenceRule(frequency: .weekly, weekdays: [2])

        XCTAssertFalse(HomeCalendarState.canMoveToLater(dated))
        XCTAssertFalse(HomeCalendarState.canMoveToLater(undated))
    }

    /// 已完成的任务 → false(有没有日期都一样)。
    func testCanMoveToLaterCompletedReturnsFalse() throws {
        XCTAssertFalse(HomeCalendarState.canMoveToLater(
            makeTodo(title: "已完成-有日期", dueDate: today, isCompleted: true, completedAt: today)
        ))
        XCTAssertFalse(HomeCalendarState.canMoveToLater(
            makeTodo(title: "已完成-无日期", dueDate: nil, isCompleted: true, completedAt: today)
        ))
    }

    /// 没识别成功的任务 → false:清日期后会进「没能识别」而不是「稍后」。
    func testCanMoveToLaterUnparsedReturnsFalse() throws {
        XCTAssertFalse(HomeCalendarState.canMoveToLater(
            makeTodo(title: "rawFallback", dueDate: today, extractionOutcome: .rawFallback)
        ))
        XCTAssertFalse(HomeCalendarState.canMoveToLater(
            makeTodo(title: "unparsed", dueDate: today, extractionOutcome: .unparsed)
        ))
    }

    /// 已放弃的任务 → false。
    func testCanMoveToLaterAbandonedReturnsFalse() throws {
        var abandoned = makeTodo(title: "放弃", dueDate: today)
        abandoned.abandonedAt = today
        XCTAssertFalse(HomeCalendarState.canMoveToLater(abandoned))
    }

    /// 按 `HomeView.moveTodoToLater` 的字段改法(dueDate nil、hasDueTime false、timeBucket nil、dueHint "")
    /// 改完后,任务必须出现在 `unscheduledTodos`、不在 `pendingDateTodos`。
    /// 覆盖两个起点:有日期的任务,和「待定日期」里带时段的任务。
    func testMoveToLaterFieldsLandInUnscheduledNotPendingDate() throws {
        let dated = makeTodo(title: "有日期的", dueDate: today)
        let pendingDate = makeTodo(title: "下午寄快递", timeBucket: .afternoon, dueDate: nil)

        let before = HomeCalendarState.makeForTests(
            todos: [dated, pendingDate], selectedDate: today, calendar: calendar, now: today
        )
        XCTAssertFalse(before.unscheduledTodos.contains { $0.id == dated.id })
        XCTAssertTrue(before.pendingDateTodos.contains { $0.id == pendingDate.id })
        XCTAssertTrue(HomeCalendarState.canMoveToLater(dated))
        XCTAssertTrue(HomeCalendarState.canMoveToLater(pendingDate))

        func moved(_ todo: TodoItemData) -> TodoItemData {
            var copy = todo
            copy.dueDate = nil
            copy.hasDueTime = false
            copy.timeBucket = nil
            copy.dueHint = ""
            return copy
        }
        let after = HomeCalendarState.makeForTests(
            todos: [moved(dated), moved(pendingDate)], selectedDate: today, calendar: calendar, now: today
        )

        XCTAssertEqual(
            Set(after.unscheduledTodos.map(\.id)), [dated.id, pendingDate.id],
            "移完后两条都在「稍后」"
        )
        XCTAssertTrue(after.pendingDateTodos.isEmpty, "带时段的那条清掉时段后不再留在「待定日期」")
        for todo in after.unscheduledTodos {
            XCTAssertFalse(HomeCalendarState.canMoveToLater(todo), "已在「稍后」:菜单不再显示「移到稍后」")
        }
    }

    // MARK: - 月历今天格子注入(2026-10-13 拍板)

    /// 注入命中:「稍后」+「待定日期」条目以 occurrence 形态进今天 bucket,
    /// 且只进今天(其他天零污染)。
    func testInjectsLaterAndPendingDateIntoTodayCell() throws {
        let later = makeTodo(title: "稍后买猫砂", dueDate: nil)
        let pending = makeTodo(title: "下午寄快递", timeBucket: .afternoon, dueDate: nil)
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [later, pending],
            selectedDate: today,
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        let injected = state.occurrencesByDay[todayKey] ?? []
        XCTAssertEqual(injected.count, 2)
        XCTAssertEqual(Set(injected.map(\.todo.id)), Set([later.id, pending.id]))
        // 注入 occurrence 的元数据:挂今天、未完成、非跨天。
        XCTAssertTrue(injected.allSatisfy { $0.occurrenceDate == today })
        XCTAssertTrue(injected.allSatisfy { !$0.isCompleted && !$0.isSpanning })
        // 只进今天:整个字典再无其他 key。
        XCTAssertEqual(Set(state.occurrencesByDay.keys), Set([todayKey]))
    }

    /// 跨月守卫:注入的「今天」不在可见 42 天窗口 → 不注入任何格子。
    func testNoInjectionWhenTodayOutsideVisibleMonth() throws {
        let later = makeTodo(title: "稍后买猫砂", dueDate: nil)
        let nextMonth = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 8, day: 24, hour: 12))
        )

        let state = HomeCalendarState.makeForTests(
            todos: [later],
            selectedDate: today,
            calendar: calendar,
            now: nextMonth
        )

        XCTAssertTrue(state.occurrencesByDay.isEmpty)
    }

    /// 双显示防护:selectedOccurrences(当日 tier 数据源)不含注入条目——
    /// Today 列表已由「稍后/待定日期」独立分区渲染;同时有日期条目照常进。
    func testSelectedOccurrencesExcludesInjectedEntries() throws {
        let later = makeTodo(title: "稍后买猫砂", dueDate: nil)
        let timed = makeTodo(title: "有日期", dueDate: today, hasDueTime: true)
        let timedOccurrence = TodoOccurrenceData(todo: timed, occurrenceDate: today, isCompleted: false)
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [later, timed],
            selectedDate: today,
            occurrencesByDay: [todayKey: [timedOccurrence]],
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        // 格子侧:今天 bucket = 1 条有日期 + 1 条注入。
        XCTAssertEqual(state.occurrencesByDay[todayKey]?.count, 2)
        // 列表侧:当日 tier 只有有日期那条,注入条目不重复出现。
        XCTAssertEqual(state.selectedOccurrences.map(\.todo.id), [timed.id])
        XCTAssertEqual(state.uncompletedOccurrences.map(\.todo.id), [timed.id])
        let tierIDs = state.tieredUncompletedOccurrences.flatMap { $0.items.map(\.todo.id) }
        XCTAssertEqual(tierIDs, [timed.id])
    }

    /// deferred 原地保留:勾选后 0.75s 内条目仍注入今天格子且 isCompleted=true
    /// (格子灰显,与列表分区原地保留行为一致);归档后由「月历完成态注入」测试组
    /// 接管(完成日格子 isCompleted=true,不再消失)。
    func testDeferredCompletionInjectedAsCompleted() throws {
        let justChecked = makeTodo(title: "刚勾的", dueDate: nil, isCompleted: true, completedAt: today)
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [justChecked],
            selectedDate: today,
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0),
            deferredCompletionIDs: [justChecked.id]
        )

        let injected = state.occurrencesByDay[todayKey] ?? []
        XCTAssertEqual(injected.count, 1)
        XCTAssertEqual(injected.first?.todo.id, justChecked.id)
        XCTAssertTrue(injected.first?.isCompleted ?? false)
    }

    /// 空守卫:无「稍后/待定日期」条目时 occurrencesByDay 与传入值恒等
    /// (注入零开销,不额外创建 key)。
    func testEmptyLaterSectionsLeaveOccurrencesByDayUntouched() throws {
        let timed = makeTodo(title: "有日期", dueDate: today)
        let occurrence = TodoOccurrenceData(todo: timed, occurrenceDate: today, isCompleted: false)
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [timed],
            selectedDate: today,
            occurrencesByDay: [todayKey: [occurrence]],
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        XCTAssertEqual(state.occurrencesByDay[todayKey]?.count, 1)
        XCTAssertEqual(state.occurrencesByDay[todayKey]?.first?.todo.id, timed.id)
    }

    // MARK: - 月历完成态注入(2026-10-16 修复:完成不再"消失")

    /// 归档后(fallback 路径):已完成的无安排条目按完成日注入今天格子,
    /// isCompleted=true 走格子完成态渲染(灰底+删除线),不再随分组移除消失。
    func testCompletedLaterInjectedIntoTodayCellAfterArchive() throws {
        let archived = makeTodo(
            title: "已完成的稍后",
            dueDate: nil,
            isCompleted: true,
            completedAt: makeDate(hour: 10, minute: 30)
        )
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [archived],
            selectedDate: today,
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        let injected = state.occurrencesByDay[todayKey] ?? []
        XCTAssertEqual(injected.count, 1)
        XCTAssertEqual(injected.first?.todo.id, archived.id)
        XCTAssertTrue(injected.first?.isCompleted ?? false)
    }

    /// 查表路径(生产 completedUnscheduledByDay):与 fallback 同口径注入完成日格子;
    /// 同 bucket 内 deferred 条目被排除(它仍由未完成注入挂今天),不双条。
    func testCompletedLaterInjectedFromLookupTableWithoutDeferredDuplication() throws {
        let archived = makeTodo(
            title: "归档完成",
            dueDate: nil,
            isCompleted: true,
            completedAt: makeDate(hour: 10, minute: 30)
        )
        let justChecked = makeTodo(
            title: "刚勾的",
            dueDate: nil,
            isCompleted: true,
            completedAt: makeDate(hour: 11, minute: 0)
        )
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [archived, justChecked],
            selectedDate: today,
            completedUnscheduledByDay: [todayKey: [archived, justChecked]],
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0),
            deferredCompletionIDs: [justChecked.id]
        )

        // justChecked 由未完成注入挂今天(deferred 原地保留),archived 由完成态注入:
        // 今天 bucket 恰好 2 条,各一条,无双注。
        let injected = state.occurrencesByDay[todayKey] ?? []
        XCTAssertEqual(injected.count, 2)
        let byID = Dictionary(injected.map { ($0.todo.id, $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byID[archived.id]?.isCompleted, true)
        XCTAssertEqual(byID[justChecked.id]?.isCompleted, true)
    }

    /// 历史完成日:条目挂到完成那天的格子,不挂今天(翻到含完成日的月可见灰条)。
    func testCompletedLaterInjectedIntoHistoricalDayCell() throws {
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let archived = makeTodo(
            title: "昨天完成的稍后",
            dueDate: nil,
            isCompleted: true,
            completedAt: yesterday
        )
        let todayKey = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
        let yesterdayKey = TodoOccurrenceData.dayKey(for: yesterday, calendar: calendar)

        let state = HomeCalendarState.makeForTests(
            todos: [archived],
            selectedDate: today,
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        let injected = state.occurrencesByDay[yesterdayKey] ?? []
        XCTAssertEqual(injected.count, 1)
        XCTAssertEqual(injected.first?.todo.id, archived.id)
        XCTAssertTrue(injected.first?.isCompleted ?? false)
        XCTAssertTrue(injected.allSatisfy { $0.occurrenceDate == yesterday })
        XCTAssertNil(state.occurrencesByDay[todayKey])
    }

    /// 窗口守卫:完成日在 42 天可视窗口之外 → 不注入任何格子。
    func testCompletedLaterOutsideVisibleWindowNotInjected() throws {
        let longAgo = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 5, day: 1, hour: 10))
        )
        let archived = makeTodo(
            title: "很久以前完成的",
            dueDate: nil,
            isCompleted: true,
            completedAt: longAgo
        )

        let state = HomeCalendarState.makeForTests(
            todos: [archived],
            selectedDate: today,
            calendar: calendar,
            now: makeDate(hour: 12, minute: 0)
        )

        XCTAssertTrue(state.occurrencesByDay.isEmpty)
    }

    /// 用户日归日(注入口径):startHour=3 时凌晨 1:30 完成的无安排任务属前一用户日
    /// ——注入挂 7/23 格子,不挂 7/24 今天。与底部分区
    /// `testCompletedUnscheduledTodoAt1AMHour3_belongsToPreviousUserDay` 同一归日口径,
    /// 锁住注入块的 `completedUnscheduledDayKey` 折算不被退化回自然日比较。
    func testCompletedLaterInjectionAt1AMHour3_belongsToPreviousUserDayCell() throws {
        DayClock.setStartHour(3)
        var shanghaiCalendar = Calendar(identifier: .gregorian)
        shanghaiCalendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        let completedAt = try XCTUnwrap(shanghaiCalendar.date(
            from: DateComponents(year: 2026, month: 7, day: 24, hour: 1, minute: 30)
        ))
        let todo = makeTodo(
            title: "凌晨做完的稍后任务",
            dueDate: nil,
            isCompleted: true,
            completedAt: completedAt
        )
        let day23 = try XCTUnwrap(
            shanghaiCalendar.date(from: DateComponents(year: 2026, month: 7, day: 23))
        )
        let day24 = try XCTUnwrap(
            shanghaiCalendar.date(from: DateComponents(year: 2026, month: 7, day: 24, hour: 12))
        )
        let prevUserDayKey = TodoOccurrenceData.dayKey(for: day23, calendar: shanghaiCalendar)
        let todayKey = TodoOccurrenceData.dayKey(for: day24, calendar: shanghaiCalendar)

        let state = HomeCalendarState.makeForTests(
            todos: [todo],
            selectedDate: day24,
            calendar: shanghaiCalendar,
            now: day24
        )

        let injected = state.occurrencesByDay[prevUserDayKey] ?? []
        XCTAssertEqual(injected.count, 1)
        XCTAssertEqual(injected.first?.todo.id, todo.id)
        XCTAssertTrue(injected.first?.isCompleted ?? false)
        XCTAssertNil(
            state.occurrencesByDay[todayKey],
            "startHour=3 时凌晨 1:30 完成应归前一用户日格子,不挂今天"
        )
    }

    // MARK: - Helpers

    private func makeDate(hour: Int, minute: Int) -> Date {
        calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: today
        )!
    }

    // MARK: - 今日页过期汇总(2026-12)

    private func daysAgo(_ n: Int, hour: Int = 0) -> Date {
        let day = calendar.date(byAdding: .day, value: -n, to: today)!
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    private func overdue(_ todos: [TodoItemData]) -> [String] {
        HomeCalendarState.overdueTodos(from: todos, today: today, calendar: calendar).map(\.title)
    }

    /// 昨天、7 天前的未完成任务算;今天、8 天前的不算。
    func testOverdue_windowIsLastSevenDaysExcludingToday() {
        let todos = [
            makeTodo(title: "今天", dueDate: daysAgo(0, hour: 9), hasDueTime: true),
            makeTodo(title: "昨天", dueDate: daysAgo(1)),
            makeTodo(title: "7天前", dueDate: daysAgo(7, hour: 23), hasDueTime: true),
            makeTodo(title: "8天前", dueDate: daysAgo(8)),
            makeTodo(title: "明天", dueDate: calendar.date(byAdding: .day, value: 1, to: today)),
            makeTodo(title: "无日期", dueDate: nil),
        ]
        XCTAssertEqual(overdue(todos), ["7天前", "昨天"])
    }

    /// 已完成、已放弃、没识别、重复任务都不算。
    func testOverdue_excludesCompletedAbandonedUnparsedAndRecurring() {
        var abandoned = makeTodo(title: "放弃", dueDate: daysAgo(2))
        abandoned.abandonedAt = daysAgo(1)
        var recurring = makeTodo(title: "每天喝水", dueDate: daysAgo(3))
        recurring.recurrenceRule = RecurrenceRule(frequency: .daily)
        let todos = [
            makeTodo(title: "完成", dueDate: daysAgo(2), isCompleted: true, completedAt: daysAgo(1)),
            abandoned,
            makeTodo(title: "没识别", dueDate: daysAgo(2), extractionOutcome: .unparsed),
            recurring,
            makeTodo(title: "留下", dueDate: daysAgo(2)),
        ]
        XCTAssertEqual(overdue(todos), ["留下"])
    }

    /// 跨天事件:结束日还没过(今天仍在进行)不算;结束日已过才算。
    func testOverdue_spanningEventStillOngoingIsExcluded() {
        var ongoing = makeTodo(title: "进行中", dueDate: daysAgo(3))
        ongoing.eventEndDate = calendar.date(byAdding: .day, value: 1, to: today)
        var ended = makeTodo(title: "已结束", dueDate: daysAgo(3))
        ended.eventEndDate = daysAgo(1)
        XCTAssertEqual(overdue([ongoing, ended]), ["已结束"])
    }

    /// 按 dueDate 升序:最早过期的在上。
    func testOverdue_sortedOldestFirst() {
        let todos = [
            makeTodo(title: "昨天下午", dueDate: daysAgo(1, hour: 15), hasDueTime: true),
            makeTodo(title: "三天前", dueDate: daysAgo(3)),
            makeTodo(title: "昨天上午", dueDate: daysAgo(1, hour: 9), hasDueTime: true),
        ]
        XCTAssertEqual(overdue(todos), ["三天前", "昨天上午", "昨天下午"])
    }

    // MARK: - 日历页便利贴(docs/overdue-sticky-note-task.md)

    private func groups(_ todos: [TodoItemData]) -> HomeCalendarState.OverdueGroups {
        HomeCalendarState.overdueGroups(from: todos, today: today, calendar: calendar)
    }

    /// 7 天前算最近,8 天前算更早;今天的不算。两组都是最早的在前。
    func testOverdueGroups_splitAtSevenDays() {
        let result = groups([
            makeTodo(title: "8天前", dueDate: daysAgo(8, hour: 23), hasDueTime: true),
            makeTodo(title: "7天前", dueDate: daysAgo(7)),
            makeTodo(title: "26天前", dueDate: daysAgo(26)),
            makeTodo(title: "昨天", dueDate: daysAgo(1)),
            makeTodo(title: "今天", dueDate: daysAgo(0)),
        ])
        XCTAssertEqual(result.recent.map(\.title), ["7天前", "昨天"])
        XCTAssertEqual(result.older.map(\.title), ["26天前", "8天前"])
    }

    /// 更早的一组和最近 7 天同一套口径:已完成、已放弃、没识别、重复、还在进行的跨天事件都不算。
    func testOverdueGroups_olderUsesSameExclusions() {
        var abandoned = makeTodo(title: "放弃", dueDate: daysAgo(20))
        abandoned.abandonedAt = daysAgo(1)
        var recurring = makeTodo(title: "每天喝水", dueDate: daysAgo(20))
        recurring.recurrenceRule = RecurrenceRule(frequency: .daily)
        var ongoing = makeTodo(title: "还在进行", dueDate: daysAgo(20))
        ongoing.eventEndDate = today
        var ended = makeTodo(title: "已结束", dueDate: daysAgo(20))
        ended.eventEndDate = daysAgo(1)
        let result = groups([
            makeTodo(title: "完成", dueDate: daysAgo(20), isCompleted: true, completedAt: daysAgo(1)),
            makeTodo(title: "没识别", dueDate: daysAgo(20), extractionOutcome: .unparsed),
            abandoned, recurring, ongoing, ended,
        ])
        XCTAssertEqual(result.recent, [])
        XCTAssertEqual(result.older.map(\.title), ["已结束"])
    }

    /// 清单按天分组:新的日子在上,同一天里保持原来的先后。
    func testOverdueDaySections_newestDayFirst() {
        let recent = groups([
            makeTodo(title: "昨天下午", dueDate: daysAgo(1, hour: 15), hasDueTime: true),
            makeTodo(title: "三天前", dueDate: daysAgo(3)),
            makeTodo(title: "昨天上午", dueDate: daysAgo(1, hour: 9), hasDueTime: true),
        ]).recent
        let sections = HomeCalendarState.overdueDaySections(recent, calendar: calendar)
        XCTAssertEqual(sections.map(\.day), [daysAgo(1), daysAgo(3)])
        XCTAssertEqual(sections.map { $0.todos.map(\.title) }, [["昨天上午", "昨天下午"], ["三天前"]])
    }

    /// 没有日期的任务直接跳过,不归到任何一节(原为 `?? .distantPast` 兜底;上游 overdueGroups 保证不会有)。
    func testOverdueDaySections_skipsTodosWithoutDate() {
        let sections = HomeCalendarState.overdueDaySections(
            [makeTodo(title: "三天前", dueDate: daysAgo(3)), makeTodo(title: "没日期", dueDate: nil),
             makeTodo(title: "昨天", dueDate: daysAgo(1))],
            calendar: calendar
        )
        XCTAssertEqual(sections.map { $0.todos.map(\.title) }, [["昨天"], ["三天前"]])
        XCTAssertFalse(sections.flatMap(\.todos).contains { $0.dueDate == nil })
    }

    /// 收起只管当天,第二天自动再出现。
    func testOverdueNote_hiddenOnlyForThatDay() {
        let hiddenDay = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
        XCTAssertTrue(HomeCalendarState.isOverdueNoteHidden(hiddenDay: hiddenDay, today: today, calendar: calendar))
        XCTAssertFalse(HomeCalendarState.isOverdueNoteHidden(hiddenDay: hiddenDay, today: daysAgo(-1), calendar: calendar))
        XCTAssertFalse(HomeCalendarState.isOverdueNoteHidden(hiddenDay: "", today: today, calendar: calendar))
    }

    private func makeTodo(
        title: String,
        timeBucket: TimeBucket? = nil,
        dueHint: String? = nil,
        dueDate: Date? = nil,
        hasDueTime: Bool = false,
        extractionOutcome: ExtractionOutcome = .parsed,
        isCompleted: Bool = false,
        completedAt: Date? = nil
    ) -> TodoItemData {
        TodoItemData(
            title: title,
            dueHint: dueHint,
            dueDate: dueDate,
            hasDueTime: hasDueTime,
            timeBucket: timeBucket,
            isCompleted: isCompleted,
            completedAt: completedAt,
            extractionOutcome: extractionOutcome
        )
    }

    private func makeOccurrence(
        title: String,
        dueDate: Date?,
        hasDueTime: Bool,
        timeBucket: TimeBucket? = nil
    ) -> TodoOccurrenceData {
        TodoOccurrenceData(
            todo: makeTodo(
                title: title,
                timeBucket: timeBucket,
                dueDate: dueDate,
                hasDueTime: hasDueTime
            ),
            occurrenceDate: dueDate ?? today!,
            isCompleted: false
        )
    }
}
