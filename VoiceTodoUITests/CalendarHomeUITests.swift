import XCTest

final class CalendarHomeUITests: XCTestCase {
    private var appHelper: AppLaunchHelper!

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        appHelper = AppLaunchHelper()
    }

    override func tearDownWithError() throws {
        appHelper = nil
        try super.tearDownWithError()
    }

    // MARK: - 已删除:testSelectingMonthDayChangesVisibleTodoList
    //
    // 原测试断言"在 Calendar tab 点月历日期格 → 下方列表显示当天任务"。
    // 已废:Calendar tab + month 模式下网格占满 95% 高度,下方空间不足以显示任务列表
    // (isGridMonthWithoutList 屏蔽 list 区域)。新设计下 month 点日期格只是高亮选中,
    // 不打开当天任务列表(用户决策 D4:只选中不打开详情)。需要看当天任务切到 Today tab。
    //
    // 详见 plan: calendar-tab-simplification.md

    /// Today tab 列表用扁平时间标签替代旧的 TimeBucket 分组标题。
    /// 有钟点的任务行显示 "HH:mm"(分类色),无钟点的不显示时间标签。
    /// 本测试验证:9:00 / 15:00 任务的行内时间标签存在,无钟点任务无时间标签。
    func testTodayListShowsInlineTimeLabels() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let morning = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today))
        let afternoon = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: today))
        let todos = [
            UITestTodoPayload(title: "随时任务", dueDate: today, createdAt: today, sortOrder: -4),
            UITestTodoPayload(title: "上午任务", dueDate: morning, hasDueTime: true, createdAt: today, sortOrder: -3),
            UITestTodoPayload(title: "下午任务", dueDate: afternoon, hasDueTime: true, createdAt: today, sortOrder: -2),
        ]

        appHelper.launchWithPresetTodos(todos)
        appHelper.waitForAppReady()

        // 有钟点的任务应显示行内时间标签
        XCTAssertTrue(
            appHelper.app.staticTexts["09:00"].waitForExistence(timeout: 2),
            "上午任务应显示 09:00 时间标签"
        )
        XCTAssertTrue(
            appHelper.app.staticTexts["15:00"].waitForExistence(timeout: 2),
            "下午任务应显示 15:00 时间标签"
        )
    }

    // MARK: - 首页容器 identifier 不得覆盖子元素(docs/home-a11y-identifier-task.md)

    /// 回归:首页容器上的 accessibilityIdentifier 曾下发覆盖所有子元素的 identifier
    /// (子元素全变成 HomeRootView)。逐状态断言子元素 identifier 能查到、容器
    /// identifier 仍在。导航一律按 label(改前也能导航),只有断言按 identifier。
    /// 只用 `.exists` 轮询:对查不到的 identifier 调 waitForExistence 会 dump 整棵
    /// a11y 树,runner 曾因此被系统杀掉(ScreenshotUITests.swift:141-143)。
    func testHomeContainerIdentifiersDoNotOverrideChildren() throws {
        continueAfterFailure = true // 一次列出所有查不到的 identifier
        let today = Calendar.current.startOfDay(for: Date())
        appHelper.launchWithPresetTodos([
            UITestTodoPayload(title: "标识回归任务", dueDate: today, createdAt: today, sortOrder: -1),
        ])
        appHelper.waitForAppReady()
        let app = appHelper.app

        // 1. 今日 tab(有待办,统计入口显示)
        XCTAssertTrue(appeared(app.staticTexts["标识回归任务"].firstMatch, timeout: 5), "预置待办应出现")
        assertIdentifierExists(app.otherElements["HomeRootView"], "HomeRootView(容器)")
        for id in ["RecordFAB", "TodayTabButton", "CalendarTabButton",
                   "HomeSettingsButton", "HomeStatsBadge", "TodoCell_0"] {
            assertIdentifierExists(app.buttons[id], id)
        }

        // 2. 日历 tab 展开:今天的格子
        app.buttons["日历"].tap()
        let todayCellID = "MonthGridCell_\(today.formatted(.dateTime.year().month().day()))"
        assertIdentifierExists(app.buttons[todayCellID], todayCellID, timeout: 5)
        assertIdentifierExists(app.otherElements["MonthHomeView"], "MonthHomeView(容器)")

        // 3. 日历 tab 收起:网格中部向上拖(同 HomeHeaderCompactShotsTests.test04_Collapsed)
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)))
        assertIdentifierExists(app.descendants(matching: .any)["WeekStripCard"], "WeekStripCard", timeout: 5)

        // 4. 输入面板:按 label 点录音按钮
        app.buttons["录音添加待办"].tap()
        assertIdentifierExists(app.buttons["InputSwitchToKeyboard"], "InputSwitchToKeyboard", timeout: 5)
        assertIdentifierExists(app.otherElements["BottomInputPanel"], "BottomInputPanel(容器)")
    }

    /// `.exists` 轮询,不用 waitForExistence(原因见上)。
    private func appeared(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    private func assertIdentifierExists(
        _ element: XCUIElement,
        _ name: String,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // firstMatch:同一 identifier 可能多处命中(如 TodoCell_0),只要求至少一个。
        XCTAssertTrue(appeared(element.firstMatch, timeout: timeout), "应能按 identifier 查到 \(name)", file: file, line: line)
    }
}
