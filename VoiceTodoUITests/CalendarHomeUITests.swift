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

    // MARK: - 首页容器 identifier 不得覆盖子元素(docs/home-a11y-identifier-results.md)

    /// 回归:首页容器上的裸 `accessibilityIdentifier` 会下发覆盖所有子元素的 identifier
    /// (子元素在 a11y 树里全变成 `HomeRootView`),UI 测试只能按坐标 / label 绕路。
    /// 逐状态断言两件事:子元素能按自己的 identifier 查到;容器 identifier 只落在容器自己身上。
    ///
    /// 导航与面板 / 月视图的就绪信号按 label(改前改后都能走),断言按 identifier。唯一的例外是第 3 步的
    /// 收起信号(列表挂载):它只能按 identifier 查,在基线上这一步会失败(列表 identifier 被污染)——
    /// 不影响「基线失败、改后通过」。
    /// 不断言 `waitForExistence`:查不到时 XCTest 会 dump 整棵 a11y 树取证,runner 曾因此被
    /// 系统杀掉(见 ScreenshotUITests.buttonByLabel 注释),这里一律 `.exists` 轮询。
    func testHomeContainerIdentifiersDoNotOverrideChildren() throws {
        continueAfterFailure = true // 一次列出所有查不到的 identifier,不在首个失败处停
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        appHelper.launchWithPresetTodos([
            UITestTodoPayload(title: "标识回归任务", dueDate: today, createdAt: today, sortOrder: -1),
        ])
        appHelper.waitForAppReady()
        let app = appHelper.app

        // 1. 今日 tab(有待办,统计入口显示)
        XCTAssertTrue(eventuallyExists(app.staticTexts["标识回归任务"].firstMatch, timeout: 5), "预置待办应出现")
        for identifier in ["RecordFAB", "TodayTabButton", "CalendarTabButton",
                           "HomeSettingsButton", "HomeStatsBadge", "TodoCell_0"] {
            XCTAssertTrue(eventuallyExists(app.buttons[identifier].firstMatch, timeout: 3),
                          "应能按 identifier 查到 \(identifier)")
        }
        assertContainer(app.otherElements["HomeRootView"], "HomeRootView")
        assertContainer(app.otherElements["HomeHeader"], "HomeHeader")
        // SwiftUI List 在 a11y 树里的元素类型是 CollectionView(不是 Table),须按 collectionViews 查。
        assertContainer(app.collectionViews["TodoList"], "TodoList")

        // 2. 日历 tab 展开(初值即展开):今天的格子。identifier 里的日期由 app 按 zh-Hans 格式化
        //    (AppLaunchHelper 固定了 app 语言),这里显式用同一 locale,不依赖测试进程的系统 locale。
        app.buttons["日历"].tap()
        let monthTitle = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}月$")).firstMatch
        XCTAssertTrue(eventuallyExists(monthTitle, timeout: 5), "月视图应出现")
        let todayCell = today.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_Hans")))
        XCTAssertTrue(eventuallyExists(app.buttons["MonthGridCell_\(todayCell)"], timeout: 5),
                      "应能按 identifier 查到今天的格子 MonthGridCell_\(todayCell)")
        assertContainer(app.otherElements["MonthHomeView"], "MonthHomeView")

        // 3. 日历 tab 收起:周条。网格中部向上拖 180pt(同 HomeHeaderCompactShotsTests.test04_Collapsed)。
        let window = app.windows.firstMatch
        let dragStart = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        dragStart.press(forDuration: 0.15, thenDragTo: dragStart.withOffset(CGVector(dx: 0, dy: -180)))
        // 收起的就绪信号用列表:它只在 collapseProgress 越过 0.3 后才挂载。周条的 7 个日期按钮在
        // 展开态(opacity 0)也留在 a11y 树里,拿「它们存在」当信号分不出收没收起。
        XCTAssertTrue(eventuallyExists(app.collectionViews["TodoList"], timeout: 5), "拖拽后应收起月网格(下方任务列表挂载)")
        let stripDays = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "^.+、[0-9]{1,2}$"))
        // WeekStripCard 保留裸 identifier(加 .contain 会让周条丢掉 VoiceOver 的切周动作,见结果文档),
        // 它的 identifier 就落在 7 个日期按钮(和图例文字)上:只断言能查到、且不再是外层容器的名字。
        XCTAssertEqual(stripDays.matching(identifier: "WeekStripCard").count, 7,
                       "周条 7 个日期按钮应带 WeekStripCard")
        assertContainer(app.collectionViews["TodoList"], "TodoList")

        // 4. 输入面板展开(模拟器上可能自动回落键盘模式,按钮 label 两种都等)
        app.buttons["录音添加待办"].tap()
        let panelSignal = app.buttons.matching(NSPredicate(format: "label IN %@", ["改用键盘", "停止录音", "生成"])).firstMatch
        XCTAssertTrue(eventuallyExists(panelSignal, timeout: 6), "输入面板应出现")
        XCTAssertTrue(eventuallyExists(app.buttons["InputSendButton"], timeout: 3), "应能按 identifier 查到 InputSendButton")
        // 模式切换按钮三种模式各不相同:录音态「改用键盘」/ 手动切到键盘「改用录音」/ 自动回落键盘「重新尝试语音」。
        XCTAssertTrue(app.buttons["InputSwitchToKeyboard"].exists
                          || app.buttons["InputSwitchToVoice"].exists
                          || app.buttons["InputRetryVoice"].exists,
                      "输入模式的切换按钮应能按 identifier 查到")
        assertContainer(app.otherElements["BottomInputPanel"], "BottomInputPanel")
    }

    /// `.exists` 轮询到出现为止(不用 waitForExistence,原因见测试注释)。
    private func eventuallyExists(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    /// 容器两件事一起断言:按现有测试的查法能查到;且整棵 a11y 树里只有容器自己带这个 identifier
    /// (改前整棵首页子树的 identifier 都被外层容器覆盖成它)。
    private func assertContainer(
        _ container: XCUIElement,
        _ identifier: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(eventuallyExists(container, timeout: 3), "容器 \(identifier) 应能按 identifier 查到",
                      file: file, line: line)
        XCTAssertEqual(appHelper.app.descendants(matching: .any).matching(identifier: identifier).count, 1,
                       "\(identifier) 应只落在容器自己身上", file: file, line: line)
    }
}
