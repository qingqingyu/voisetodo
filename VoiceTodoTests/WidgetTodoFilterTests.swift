import XCTest
import SwiftData
@testable import VoiceTodo

@MainActor
final class WidgetTodoFilterTests: XCTestCase {
    func testAppGroupIdentifierMatchesWidgetConfig() {
        XCTAssertEqual(AppGroupConfig.identifier, WidgetConfig.appGroupIdentifier)
    }

    func testExternalChangeVersionCanBeMarkedWhenSharedDefaultsIsAvailable() throws {
        guard AppGroupConfig.sharedDefaults() != nil else {
            throw XCTSkip("App Group defaults are unavailable without the test host entitlement.")
        }

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        AppGroupConfig.markExternalDataChanged(date: date)

        XCTAssertEqual(AppGroupConfig.currentExternalChangeVersion(), date.timeIntervalSince1970)
    }

    func testWidgetInteractionErrorReadsWhenFreshAndExpiresAfterRetention() throws {
        let defaults = try makeTemporaryDefaults()
        let todoID = UUID()
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)

        AppGroupConfig.recordWidgetInteractionError(
            operation: .toggleTodo,
            todoID: todoID,
            date: timestamp,
            defaults: defaults
        )

        let fresh = try XCTUnwrap(AppGroupConfig.widgetInteractionError(
            from: defaults,
            now: timestamp.addingTimeInterval(WidgetConfig.interactionErrorRetention - 1)
        ))
        XCTAssertEqual(fresh.operation, .toggleTodo)
        XCTAssertEqual(fresh.todoID, todoID)
        XCTAssertEqual(fresh.messageKey, WidgetInteractionError.defaultMessageKey)
        XCTAssertNil(AppGroupConfig.widgetInteractionError(
            from: defaults,
            now: timestamp.addingTimeInterval(WidgetConfig.interactionErrorRetention + 1)
        ))
    }

    func testWidgetInteractionErrorCanBeCleared() throws {
        let defaults = try makeTemporaryDefaults()
        AppGroupConfig.recordWidgetInteractionError(
            operation: .toggleTodo,
            todoID: UUID(),
            defaults: defaults
        )

        AppGroupConfig.clearWidgetInteractionError(defaults: defaults)

        XCTAssertNil(AppGroupConfig.widgetInteractionError(from: defaults))
    }

    func testVisibleTodosShowsTodayRecurringAndFiltersFutureAndCompletedOccurrences() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let tomorrowWeekday = calendar.component(.weekday, from: tomorrow)

        let todayRecurring = TodoItemData(
            title: "今天规律任务",
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -4
        )
        let futureRecurring = TodoItemData(
            title: "未来规律任务",
            dueDate: tomorrow,
            recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [tomorrowWeekday]),
            createdAt: today,
            sortOrder: -3
        )
        let completedRecurring = TodoItemData(
            title: "今天已完成规律任务",
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -2
        )
        let todayNormal = TodoItemData(
            title: "今天普通任务",
            dueDate: today,
            createdAt: today,
            sortOrder: -1
        )
        let completedNormal = TodoItemData(
            title: "已完成普通任务",
            dueDate: today,
            isCompleted: true,
            createdAt: today,
            sortOrder: 0
        )
        let completionKeys = Set([
            TodoOccurrenceCompletion.key(
                todoId: completedRecurring.id,
                occurrenceDate: today,
                calendar: calendar
            )
        ])

        let result = WidgetTodoFilter.visibleTodos(
            from: [todayRecurring, futureRecurring, completedRecurring, todayNormal, completedNormal],
            completionKeys: completionKeys,
            today: today,
            limit: 10,
            calendar: calendar
        )

        XCTAssertEqual(result.map(\.title), ["今天规律任务", "今天普通任务"])
    }

    /// 大任务和拿进今天的那一步只露一个;第二天换回原任务。
    func testVisibleTodosShowsOnlyOneOfParentAndItsStep() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        var step = TodoItemData(title: "第一步", dueDate: calendar.startOfDay(for: today))
        var parent = TodoItemData(title: "大任务")
        step.parentTodoId = parent.id
        parent.stepPlanRaw = try LaterStepPlan(steps: [LaterStep(title: "第一步", taskID: step.id)]).encoded()

        func titles(on day: Date) -> [String] {
            WidgetTodoFilter.visibleTodos(
                from: [step, parent], completionKeys: [], today: day, limit: 10, calendar: calendar
            ).map(\.title)
        }
        XCTAssertEqual(titles(on: today), ["第一步"])
        XCTAssertEqual(titles(on: tomorrow), ["大任务"])
    }

    func testVisibleTodosPrioritizesTodayItemsBeforeUnscheduledSupplement() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))

        let unscheduled = TodoItemData(
            title: "无日期补充任务",
            createdAt: today,
            sortOrder: -2
        )
        let todayNormal = TodoItemData(
            title: "今天任务",
            dueDate: today,
            createdAt: today,
            sortOrder: -1
        )

        let result = WidgetTodoFilter.visibleTodos(
            from: [unscheduled, todayNormal],
            completionKeys: [],
            today: today,
            limit: 1,
            calendar: calendar
        )

        XCTAssertEqual(result.map(\.title), ["今天任务"])
    }

    /// 未识别原文(.rawFallback / .unparsed)不进 widget——与 App「没能识别」分组同口径。
    /// 回归场景:离线保存的原文转写 sortOrder 最新,曾抢占锁屏组件第一行。
    func testVisibleTodosExcludesUnparsedRawFallbackItems() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 22)))

        let rawFallback = TodoItemData(
            title: "等会儿还要回去吧等会儿回去吧自己...",
            createdAt: today,
            sortOrder: -3,
            extractionOutcome: .rawFallback
        )
        let unparsed = TodoItemData(
            title: "没能识别的手动卡片",
            createdAt: today,
            sortOrder: -2,
            extractionOutcome: .unparsed
        )
        let parsed = TodoItemData(
            title: "正常任务",
            createdAt: today,
            sortOrder: -1
        )

        let result = WidgetTodoFilter.visibleTodos(
            from: [rawFallback, unparsed, parsed],
            completionKeys: [],
            today: today,
            limit: 3,
            calendar: calendar
        )

        XCTAssertEqual(result.map(\.title), ["正常任务"])
    }

    func testVisibleTodosKeepsRecentlyCompletedNormalTodoForWidgetIntermediateAnimation() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let cutoff = today.addingTimeInterval(-WidgetConfig.completionAnimationRetention)

        let recentlyCompleted = TodoItemData(
            title: "刚完成普通任务",
            dueDate: today,
            isCompleted: true,
            completedAt: today.addingTimeInterval(-0.1),
            createdAt: today,
            sortOrder: -3
        )
        let oldCompleted = TodoItemData(
            title: "旧完成普通任务",
            dueDate: today,
            isCompleted: true,
            completedAt: today.addingTimeInterval(-2),
            createdAt: today,
            sortOrder: -2
        )
        let uncompleted = TodoItemData(
            title: "未完成普通任务",
            dueDate: today,
            createdAt: today,
            sortOrder: -1
        )

        let result = WidgetTodoFilter.visibleTodos(
            from: [recentlyCompleted, oldCompleted, uncompleted],
            completionKeys: [],
            today: today,
            limit: 10,
            calendar: calendar,
            recentCompletionCutoff: cutoff
        )

        XCTAssertEqual(result.map(\.title), ["刚完成普通任务", "未完成普通任务"])
        XCTAssertTrue(try XCTUnwrap(result.first).isCompleted)
    }

    func testWidgetTodoFetchKeepsRecentlyCompletedRecurringOccurrenceForWidgetIntermediateAnimation() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let cutoff = today.addingTimeInterval(-WidgetConfig.completionAnimationRetention)

        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: VoiceTodoSchema.schema, configurations: config)
        let context = container.mainContext

        let recentlyCompleted = TodoItem(
            title: "刚完成规律任务",
            dueDate: today,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -2
        )
        let oldCompleted = TodoItem(
            title: "旧完成规律任务",
            dueDate: today,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -1
        )

        context.insert(recentlyCompleted)
        context.insert(oldCompleted)
        context.insert(TodoOccurrenceCompletion(
            todoId: recentlyCompleted.id,
            occurrenceDate: today,
            completedAt: today.addingTimeInterval(-0.1),
            calendar: calendar
        ))
        context.insert(TodoOccurrenceCompletion(
            todoId: oldCompleted.id,
            occurrenceDate: today,
            completedAt: today.addingTimeInterval(-2),
            calendar: calendar
        ))
        try context.save()

        let intermediateResult = try WidgetTodoFetch.recentTodos(
            context: context,
            today: today,
            limit: 10,
            calendar: calendar,
            recentCompletionCutoff: cutoff
        )
        let filteredResult = try WidgetTodoFetch.recentTodos(
            context: context,
            today: today,
            limit: 10,
            calendar: calendar
        )

        XCTAssertEqual(intermediateResult.map(\.title), ["刚完成规律任务"])
        XCTAssertTrue(try XCTUnwrap(intermediateResult.first).isCompleted)
        XCTAssertTrue(filteredResult.isEmpty)
    }

    func testToggleTodoMutationTogglesNormalTodoCompletionAndCompletedAt() throws {
        let now = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(title: "普通任务", createdAt: now)
        context.insert(todo)
        try context.save()

        let completed = try ToggleTodoMutation.apply(todoID: todo.id, context: context, today: now, completedAt: now)
        XCTAssertEqual(completed, .toggled(recurrence: false, isCompleted: true))
        XCTAssertTrue(todo.isCompleted)
        XCTAssertEqual(todo.completedAt, now)

        let uncompleted = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: now.addingTimeInterval(1),
            completedAt: now.addingTimeInterval(1)
        )
        XCTAssertEqual(uncompleted, .toggled(recurrence: false, isCompleted: false))
        XCTAssertFalse(todo.isCompleted)
        XCTAssertNil(todo.completedAt)
    }

    func testToggleTodoMutationTogglesTodayRecurringOccurrenceWithoutCompletingBaseTodo() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "规律任务",
            dueDate: today,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today
        )
        context.insert(todo)
        try context.save()

        let completed = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today
        )
        XCTAssertEqual(completed, .toggled(recurrence: true, isCompleted: true))
        XCTAssertFalse(todo.isCompleted)

        var descriptor = FetchDescriptor<TodoOccurrenceCompletion>()
        let completionsAfterComplete = try context.fetch(descriptor)
        XCTAssertEqual(completionsAfterComplete.count, 1)
        XCTAssertEqual(completionsAfterComplete.first?.todoId, todo.id)

        let uncompleted = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today.addingTimeInterval(1)
        )
        XCTAssertEqual(uncompleted, .toggled(recurrence: true, isCompleted: false))
        XCTAssertFalse(todo.isCompleted)

        descriptor = FetchDescriptor<TodoOccurrenceCompletion>()
        XCTAssertTrue(try context.fetch(descriptor).isEmpty)
    }

    /// 一天起点设在 3 点时,凌晨 1:30 在 Widget 打勾要记到用户日(前一天)那一次,
    /// Widget 读回来才显示为已完成。此前写的是自然日(下一天),打了勾看起来没反应。
    func testToggleTodoMutationRecordsUserDayOccurrenceBeforeDayStartHour() throws {
        let savedStartHour = DayClock.appGroupDefaults.object(forKey: DayClock.startHourKey)
        defer {
            if let savedStartHour {
                DayClock.appGroupDefaults.set(savedStartHour, forKey: DayClock.startHourKey)
            } else {
                DayClock.appGroupDefaults.removeObject(forKey: DayClock.startHourKey)
            }
        }
        DayClock.setStartHour(3)

        let calendar = Calendar(identifier: .gregorian)
        let seriesStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 1)))
        let lateNight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 22, hour: 1, minute: 30)))
        let userDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "规律任务",
            dueDate: seriesStart,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: seriesStart
        )
        context.insert(todo)
        try context.save()

        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: lateNight,
            calendar: calendar,
            completedAt: lateNight
        )

        XCTAssertEqual(result, .toggled(recurrence: true, isCompleted: true))
        let completions = try context.fetch(FetchDescriptor<TodoOccurrenceCompletion>())
        XCTAssertEqual(
            completions.map(\.occurrenceKey),
            [TodoOccurrenceCompletion.key(todoId: todo.id, occurrenceDate: userDay, calendar: calendar)]
        )

        let visible = WidgetTodoFilter.visibleTodos(
            from: [todo.toData()],
            completionKeys: Set(completions.map(\.occurrenceKey)),
            today: lateNight,
            limit: 5,
            calendar: calendar,
            recentCompletionCutoff: lateNight.addingTimeInterval(-60),
            completionDatesByKey: Dictionary(uniqueKeysWithValues: completions.map { ($0.occurrenceKey, $0.completedAt) })
        )
        XCTAssertEqual(visible.map(\.id), [todo.id])
        XCTAssertEqual(visible.map(\.isCompleted), [true])
    }

    func testToggleTodoMutationIgnoresRecurringTodoThatDoesNotOccurToday() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let tomorrowWeekday = calendar.component(.weekday, from: tomorrow)
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "未来规律任务",
            dueDate: tomorrow,
            recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [tomorrowWeekday]),
            createdAt: today
        )
        context.insert(todo)
        try context.save()

        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today
        )

        XCTAssertEqual(result, .nonOccurringToday)
        XCTAssertFalse(todo.isCompleted)
        XCTAssertTrue(try context.fetch(FetchDescriptor<TodoOccurrenceCompletion>()).isEmpty)
    }

    // MARK: - ToggleTodoMutation.apply(direction: .complete)

    /// Siri CompleteTodoIntent 走 `.complete` 方向,核心语义是"幂等置完成":
    /// 已完成的不重复 save、不覆盖 `completedAt`。这几个测试覆盖 4 条关键分支:
    ///   1. 一次性任务从未完成 → 置完成
    ///   2. 一次性任务已完成 → 不覆盖原 completedAt
    ///   3. 重复任务今日首次完成 → 插 occurrence
    ///   4. 重复任务今日已完成 → 不重复插 occurrence
    ///   5. 重复任务今日不发生 → `.nonOccurringToday`
    ///   6. 不存在的 ID → `.notFound`

    func testCompleteDirectionSetsNormalTodoCompleted() throws {
        let now = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(title: "一次性任务", createdAt: now)
        context.insert(todo)
        try context.save()

        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: now,
            completedAt: now,
            direction: .complete
        )
        XCTAssertEqual(result, .toggled(recurrence: false, isCompleted: true))
        XCTAssertTrue(todo.isCompleted)
        XCTAssertEqual(todo.completedAt, now)
    }

    func testCompleteDirectionDoesNotOverwriteCompletedAtForAlreadyCompletedTodo() throws {
        let originalCompletedAt = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 20, hour: 9)))
        let laterDate = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "已完成的任务",
            isCompleted: true,
            completedAt: originalCompletedAt,
            createdAt: originalCompletedAt
        )
        context.insert(todo)
        try context.save()

        // 再次 .complete —— 不应覆盖原来的 completedAt。
        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: laterDate,
            completedAt: laterDate,
            direction: .complete
        )
        XCTAssertEqual(result, .toggled(recurrence: false, isCompleted: true))
        XCTAssertTrue(todo.isCompleted)
        // 关键断言:completedAt 必须保留原值,不被 laterDate 覆盖。
        XCTAssertEqual(todo.completedAt, originalCompletedAt)
    }

    func testCompleteDirectionInsertsOccurrenceForTodayRecurringTodo() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "规律任务",
            dueDate: today,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today
        )
        context.insert(todo)
        try context.save()

        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today,
            direction: .complete
        )
        XCTAssertEqual(result, .toggled(recurrence: true, isCompleted: true))
        // 关键:base todo 的 isCompleted 仍然 false(只记录 occurrence,不翻转 base)。
        XCTAssertFalse(todo.isCompleted)

        let completions = try context.fetch(FetchDescriptor<TodoOccurrenceCompletion>())
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions.first?.todoId, todo.id)
    }

    func testCompleteDirectionDoesNotDuplicateOccurrenceWhenAlreadyCompletedToday() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21, hour: 12)))
        let originalCompletedAt = today.addingTimeInterval(-3600)
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "今日已完成的规律任务",
            dueDate: today,
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today
        )
        context.insert(todo)
        try context.save()

        // 第一次 .complete —— 插入 occurrence,记录 originalCompletedAt。
        _ = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: originalCompletedAt,
            direction: .complete
        )

        // 第二次 .complete —— 幂等:不应插入重复 occurrence,不应覆盖 originalCompletedAt。
        let secondResult = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today,
            direction: .complete
        )
        XCTAssertEqual(secondResult, .toggled(recurrence: true, isCompleted: true))

        let completions = try context.fetch(FetchDescriptor<TodoOccurrenceCompletion>())
        XCTAssertEqual(completions.count, 1, "重复 .complete 不应产生第二条 occurrence")
        XCTAssertEqual(completions.first?.completedAt, originalCompletedAt, "原 completedAt 必须保留")
    }

    func testCompleteDirectionReturnsNonOccurringForRecurringTodoNotToday() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let tomorrowWeekday = calendar.component(.weekday, from: tomorrow)
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let todo = TodoItem(
            title: "非今日规律任务",
            dueDate: tomorrow,
            recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [tomorrowWeekday]),
            createdAt: today
        )
        context.insert(todo)
        try context.save()

        let result = try ToggleTodoMutation.apply(
            todoID: todo.id,
            context: context,
            today: today,
            calendar: calendar,
            completedAt: today,
            direction: .complete
        )
        XCTAssertEqual(result, .nonOccurringToday)
        XCTAssertFalse(todo.isCompleted)
        XCTAssertTrue(try context.fetch(FetchDescriptor<TodoOccurrenceCompletion>()).isEmpty)
    }

    func testCompleteDirectionReturnsNotFoundForUnknownID() throws {
        let now = Date()
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let result = try ToggleTodoMutation.apply(
            todoID: UUID(),
            context: context,
            today: now,
            completedAt: now,
            direction: .complete
        )
        XCTAssertEqual(result, .notFound)
    }

    func testWidgetTodoFetchReadsSwiftDataAndFiltersTodayOccurrences() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let tomorrowWeekday = calendar.component(.weekday, from: tomorrow)

        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: VoiceTodoSchema.schema, configurations: config)
        let context = container.mainContext

        let unscheduled = TodoItem(title: "无日期补充任务", createdAt: today, sortOrder: -4)
        let todayRecurring = TodoItem(
            title: "今天规律任务",
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -3
        )
        let futureRecurring = TodoItem(
            title: "未来规律任务",
            dueDate: tomorrow,
            recurrenceRule: RecurrenceRule(frequency: .weekly, weekdays: [tomorrowWeekday]),
            createdAt: today,
            sortOrder: -2
        )
        let completedRecurring = TodoItem(
            title: "今天已完成规律任务",
            recurrenceRule: RecurrenceRule(frequency: .daily),
            createdAt: today,
            sortOrder: -1
        )

        context.insert(unscheduled)
        context.insert(todayRecurring)
        context.insert(futureRecurring)
        context.insert(completedRecurring)
        context.insert(TodoOccurrenceCompletion(todoId: completedRecurring.id, occurrenceDate: today, calendar: calendar))
        try context.save()

        let result = try WidgetTodoFetch.recentTodos(
            context: context,
            today: today,
            limit: 2,
            calendar: calendar
        )

        XCTAssertEqual(result.map(\.title), ["今天规律任务", "无日期补充任务"])
    }

    func testWidgetTodoFetchHonorsCandidateScanLimit() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 21)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))

        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: VoiceTodoSchema.schema, configurations: config)
        let context = container.mainContext

        for index in 0..<5 {
            context.insert(TodoItem(
                title: "未来任务 \(index)",
                dueDate: tomorrow,
                createdAt: today,
                sortOrder: index
            ))
        }
        context.insert(TodoItem(
            title: "候选范围外的今天任务",
            dueDate: today,
            createdAt: today,
            sortOrder: 6
        ))
        try context.save()

        let result = try WidgetTodoFetch.recentTodos(
            context: context,
            today: today,
            limit: 1,
            maxCandidateScan: 5,
            calendar: calendar
        )

        XCTAssertTrue(result.isEmpty)
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: VoiceTodoSchema.schema, configurations: config)
    }

    private func makeTemporaryDefaults() throws -> UserDefaults {
        let suiteName = "VoiceTodoTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
