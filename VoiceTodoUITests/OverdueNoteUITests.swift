import XCTest

/// 日历页便利贴的界面测试(docs/overdue-sticky-note-task.md §5.2)。
///
/// AppLaunchHelper 固定 zh-Hans,断言文案按中文写;任务名不带撇号(会毁种子 JSON)。
/// 提示只停 4 秒,找到「撤销」就马上点。判断「没有便利贴」一律轮询 `.exists`
/// (对不存在的 identifier 用 waitForExistence 会拖垮测试进程)。
/// 关键步骤留截图附件(keepAlways),`xcrun xcresulttool export attachments` 导出。
final class OverdueNoteUITests: XCTestCase {
    private var appHelper: AppLaunchHelper!
    private var app: XCUIApplication { appHelper.app }

    override func setUpWithError() throws {
        continueAfterFailure = false
        appHelper = AppLaunchHelper()
    }

    override func tearDown() {
        app.terminate()
        appHelper = nil
        super.tearDown()
    }

    // MARK: - 元素

    private var note: XCUIElement { app.buttons["OverdueNote"] }
    private var dismiss: XCUIElement { app.buttons["OverdueNoteDismiss"] }
    private var submit: XCUIElement { app.buttons["OverduePickSubmit"] }
    private var close: XCUIElement { app.buttons["OverduePickClose"] }
    private var todayTab: XCUIElement { app.buttons["TodayTabButton"] }
    private var calendarTab: XCUIElement { app.buttons["CalendarTabButton"] }

    /// 清单里的第一行(LazyVStack 里按顺序第一个可点的行)。
    private var firstRow: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'OverduePickRow_'")).firstMatch
    }

    /// 提示里的「撤销」。Toast 容器挂了裸 identifier 会盖掉子元素的 identifier,所以按 label 找。
    private var undo: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", "撤销")).firstMatch
    }

    // MARK: - 种子

    private func daysAgo(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -n, to: Calendar.current.startOfDay(for: Date()))!
    }

    private func todo(_ title: String, _ date: Date, category: UITestCategory = .other) -> UITestTodoPayload {
        UITestTodoPayload(title: title, dueDate: date, category: category)
    }

    // MARK: - 操作

    private func openCalendarTab() {
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 5), "日历 tab 应该出现")
        calendarTab.tap()
    }

    /// 轮询到便利贴消失为止。
    @discardableResult
    private func waitNoteGone(timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !note.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return !note.exists
    }

    /// 等一小段时间,确认便利贴**始终**没有出现(对照「有」的用例,不用 waitForExistence)。
    private func assertNoteStaysAbsent(_ what: String, seconds: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            XCTAssertFalse(note.exists, "\(what):不应该有便利贴")
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }

    private func attachScreenshot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - 用例

    /// 移动和撤销:昨天 2 件 + 20 天前 2 件(一短一长标题,验日期列与换行)。点掉昨天一件后按钮数字
    /// 跟着变;移完便利贴消失、提示「已把 1 件挪到今天」;撤销后便利贴回来。
    func testMoveAndUndo() {
        let olderDate = daysAgo(20)
        appHelper.launchWithPresetTodos([
            todo("写周报", daysAgo(1), category: .work),
            todo("买咖啡豆", daysAgo(1), category: .life),
            todo("续费域名", olderDate, category: .finance),
            todo("整理上个季度所有的发票和收据并且归档到文件夹里", olderDate, category: .work),
        ])
        openCalendarTab()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "有最近 7 天没做完的,日历页应该出现便利贴")
        attachScreenshot("ui-move-1-note")

        note.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "点便利贴应该弹出清单")
        XCTAssertEqual(submit.label, "把 2 件移到今天", "最近 7 天的 2 件默认勾上,更早的不勾")
        // 更早那组每行右边写日期(App 跟 zh-Hans 启动,这里按同一 locale 算期望文案)。
        let expectedDate = olderDate.formatted(
            Date.FormatStyle(locale: Locale(identifier: "zh-Hans"), timeZone: .current)
                .month(.abbreviated).day()
        )
        XCTAssertTrue(app.staticTexts[expectedDate].waitForExistence(timeout: 2), "更早那组的行应该带日期「\(expectedDate)」")
        attachScreenshot("ui-move-2-sheet")

        firstRow.tap()
        XCTAssertEqual(submit.label, "把 1 件移到今天", "点掉一件后按钮数字跟着变")

        submit.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "点移动后清单收起")
        XCTAssertTrue(waitNoteGone(), "勾的都移成了,便利贴今天收起")

        let undoButton = undo
        XCTAssertTrue(undoButton.waitForExistence(timeout: 3), "应该出现带「撤销」的提示")
        XCTAssertTrue(app.staticTexts["已把 1 件挪到今天"].exists, "提示应写真正移成的件数")
        attachScreenshot("ui-move-3-moved-toast")
        undoButton.tap()

        XCTAssertTrue(note.waitForExistence(timeout: 5), "撤销后便利贴回来")
    }

    /// 点 ×:今天不再出现。切到今日页再切回来、重启 App,都没有便利贴。
    func testDismissHidesForToday() {
        let seed = [todo("交水电费", daysAgo(1), category: .finance)]
        appHelper.launchWithPresetTodos(seed)
        openCalendarTab()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "有昨天没做完的,应该出现便利贴")

        dismiss.tap()
        XCTAssertTrue(waitNoteGone(), "点 × 后便利贴收起")

        todayTab.tap()
        calendarTab.tap()
        assertNoteStaysAbsent("切到今日页再切回来")

        // 重启:收起标记在 UserDefaults 里,不能带 --reset-user-data;预置任务只在内存里,要重新种。
        app.terminate()
        appHelper.launchWithPresetTodos(seed, resetUserData: false)
        openCalendarTab()
        assertNoteStaysAbsent("重启 App 之后")
    }

    /// 只有更早的(20 天前 1 件):没有便利贴。
    func testOnlyOlderShowsNoNote() {
        appHelper.launchWithPresetTodos([todo("续费域名", daysAgo(20), category: .finance)])
        openCalendarTab()
        assertNoteStaysAbsent("只剩 7 天以前的")
    }
}
