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
        // tearDown 在 setUp 抛错后也会跑,此时 appHelper 可能还是 nil,不强解包。
        appHelper?.app.terminate()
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

    /// 月视图大标题:zh-Hans 下是「1月」;看的月份不在今年时带年份(「2026年12月」)。
    private var monthTitle: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^([0-9]{4}年)?[0-9]{1,2}月$")).firstMatch
    }

    // MARK: - 操作

    /// 切到日历 tab 并等月视图就绪。后面要断言「没有便利贴」的用例也走这里:
    /// 先确认真的切到了日历页,tab 没切过去时负向断言不会空过。
    private func openCalendarTab() {
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 5), "日历 tab 应该出现")
        calendarTab.tap()
        XCTAssertTrue(monthTitle.waitForExistence(timeout: 5), "月视图大标题应该出现")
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

    /// 等一小段时间,确认便利贴**始终**都在(对照「收起后消失」的用例:收起是同步改 @AppStorage,
    /// 回归成「关清单也收起」会在 dismiss 完成的那一帧就没了)。
    private func assertNoteStaysPresent(_ what: String, seconds: TimeInterval = 2) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            XCTAssertTrue(note.exists, "\(what):便利贴应该一直在")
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
        // 更早那组每行右边写日期。App 跟 zh-Hans 启动,这里按同一 locale、**同一条年份规则**算期望文案:
        // 不是今年的带年份(OverduePickSheet.olderDateText)。20 天前在每年 1 月 1–20 日落在去年,
        // 不套这条规则测试就会找「12月12日」而 App 画的是「2026年12月12日」。
        var olderDateStyle = Date.FormatStyle(locale: Locale(identifier: "zh-Hans"), timeZone: .current)
            .month(.abbreviated).day()
        if !Calendar.current.isDate(olderDate, equalTo: Date(), toGranularity: .year) {
            olderDateStyle = olderDateStyle.year()
        }
        let expectedDate = olderDate.formatted(olderDateStyle)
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

        // 切页这一步两头都要确认真的切了(今日页头部是「周四 / 1月1日」,没有「N月」标题):
        // 没切走的话,下面的「切回来」只是对着原地不动的日历页断言,场景等于没跑。
        todayTab.tap()
        XCTAssertTrue(monthTitle.waitForNonExistence(timeout: 5), "切到今日页后月视图大标题应该消失")
        calendarTab.tap()
        XCTAssertTrue(monthTitle.waitForExistence(timeout: 5), "切回日历页后月视图大标题应该出现")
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

    /// 关掉清单、没点移动:便利贴还在(任务书 §1.3「关掉清单,没点移动 → 还在」),也没写库——
    /// 不出「撤销」提示。顺带验 §1.2 第 1 条「只在日历页」:今日页没有,切回来又有。
    func testCloseWithoutSubmitKeepsNote() {
        appHelper.launchWithPresetTodos([todo("交水电费", daysAgo(1), category: .finance)])
        openCalendarTab()
        XCTAssertTrue(note.waitForExistence(timeout: 5), "有昨天没做完的,应该出现便利贴")

        note.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5), "点便利贴应该弹出清单")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "点 × 后清单收起")
        XCTAssertFalse(undo.exists, "没点移动就关掉清单,不该写库、不该有「撤销」提示")
        assertNoteStaysPresent("关掉清单没点移动")

        todayTab.tap()
        XCTAssertTrue(monthTitle.waitForNonExistence(timeout: 5), "切到今日页后月视图大标题应该消失")
        assertNoteStaysAbsent("今日页")
        calendarTab.tap()
        XCTAssertTrue(monthTitle.waitForExistence(timeout: 5), "切回日历页后月视图大标题应该出现")
        XCTAssertTrue(note.waitForExistence(timeout: 3), "切回日历页,便利贴应该回来")
    }
}
