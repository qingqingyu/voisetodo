import XCTest

/// 日历页便利贴的截图验收套件(docs/overdue-sticky-note-task.md §6)。
///
/// 运行方式:不由常规 UI 测试套件跑——用环境变量门禁:
/// ```
/// TEST_RUNNER_OVERDUE_NOTE_SHOTS=1 xcodebuild test \
///   -project VoiceTodo.xcodeproj -scheme VoiceTodo \
///   -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
///   -only-testing:VoiceTodoUITests/OverdueNoteShotsTests
/// ```
/// 三台设备各跑一轮(iPhone SE test / iPhone 17 Pro / iPhone 17 Pro Max),
/// `TEST_RUNNER_OVERDUE_NOTE_DEVICE=<se|pro|promax>` 声明当前设备,各用例据此自判是否跳过。
/// 「改之前」的图(§6 第 5、6 行)在提交 1 的代码上跑同一套用例:
/// `TEST_RUNNER_OVERDUE_NOTE_PHASE=before`,此时只跑 today-* / calendar-* 两张。
/// 附件名按任务书 §6 固定(如 note-zh-pro.png),从 xcresult 导出:
/// `xcrun xcresulttool export attachments`。
///
/// 实测值以 `MEASURE_SHOT {json}` 行打印(xcodebuild 日志可见):头部高度、便利贴 / × /
/// 月份标题 / 齿轮的 frame,对照 §6「不碰月份和齿轮」「头部仍是 100pt」逐条核对。
///
/// 沿用 HomeHeaderCompactShotsTests 的结论:种子标题不含撇号;同一用例多次 launch 前先 terminate;
/// 动态字号用 UIKit 缩写名(`UICTContentSizeCategoryAccessibilityXL` = AX3)。
/// 模拟器没订阅也连不上额度服务,额度胶囊不渲染——胶囊与便利贴并排只能真机看(任务书 §6)。
final class OverdueNoteShotsTests: XCTestCase {

    private var appHelper: AppLaunchHelper!
    private var app: XCUIApplication { appHelper.app }

    // MARK: - 门禁、设备与阶段路由

    override func setUpWithError() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard env["OVERDUE_NOTE_SHOTS"] == "1" else {
            throw XCTSkip("截图套件只由 OVERDUE_NOTE_SHOTS=1 运行")
        }
        appHelper = AppLaunchHelper()
    }

    /// 门禁在 setUp 里 `throw XCTSkip` 时 `appHelper` 还是 nil,而 tearDown 照样会跑——
    /// 这里不强解包,否则不带 `OVERDUE_NOTE_SHOTS=1` 的全量 UI 跑会被本套件打崩(实测,每条用例崩一次)。
    override func tearDown() {
        appHelper?.app.terminate()
        appHelper = nil
        super.tearDown()
    }

    private var deviceTag: String {
        ProcessInfo.processInfo.environment["OVERDUE_NOTE_DEVICE"] ?? "pro"
    }

    /// before = 在提交 1 的代码上跑(便利贴还不存在),只截 today-* / calendar-* 对照图。
    private var isBeforePhase: Bool {
        ProcessInfo.processInfo.environment["OVERDUE_NOTE_PHASE"] == "before"
    }

    private func skipUnlessDevice(_ allowed: Set<String>) throws {
        guard allowed.contains(deviceTag) else {
            throw XCTSkip("本用例只在 \(allowed.joined(separator: "/")) 上跑,当前 \(deviceTag)")
        }
    }

    private func skipIfBeforePhase() throws {
        guard !isBeforePhase else { throw XCTSkip("before 轮只跑 today-* / calendar-* 对照图") }
    }

    // MARK: - 语言

    private struct Lang {
        let tag: String
        let appleLocale: String
        let titles: [String]      // 无撇号;前 11 条进「最近 7 天」,再 6 条进「更早」,最后 3 条在今天
        let firstWeekday: String  // home.week.mon
        let submitLabel: String   // 「把 11 件移到今天」,按语言写死
        let undo: String          // common.undo
    }

    private let zh = Lang(
        tag: "zh-Hans", appleLocale: "zh_CN",
        titles: [
            "写周报", "买咖啡豆", "修台灯", "订体检", "整理发票", "看两章书",
            "交水电费", "回房东邮件", "取快递", "更新应用截图", "备份手机照片",
            "洗车", "续费域名", "改简历", "清理收件箱", "预约牙医", "整理旧书",
            "晨会纪要", "取干洗", "发下周计划",
        ],
        firstWeekday: "一",
        submitLabel: "把 11 件移到今天", undo: "撤销"
    )
    private let en = Lang(
        tag: "en", appleLocale: "en_US",
        titles: [
            "Write weekly report", "Buy coffee beans", "Fix desk lamp", "Book health check",
            "Sort receipts", "Read two chapters", "Pay utility bills", "Reply to landlord",
            "Pick up parcel", "Update app screenshots", "Back up phone photos",
            "Wash the car", "Renew domain", "Update resume", "Clear inbox", "Book dentist",
            "Organize old books", "Morning meeting notes", "Pick up dry cleaning", "Plan next week",
        ],
        firstWeekday: "Mon",
        submitLabel: "Move 11 to today", undo: "Undo"
    )
    private let ja = Lang(
        tag: "ja", appleLocale: "ja_JP",
        titles: [
            "週報を書く", "コーヒー豆を買う", "デスクランプを直す", "健康診断を予約する",
            "領収書を整理する", "二章読む", "水道光熱費を払う", "大家さんに返信する",
            "荷物を受け取る", "アプリのスクショを更新", "スマホの写真をバックアップ",
            "車を洗う", "ドメインを更新する", "履歴書を直す", "受信箱を整理する", "歯医者を予約する",
            "古い本を整理する", "朝会の議事録", "クリーニングを受け取る", "来週の計画を立てる",
        ],
        firstWeekday: "月",
        submitLabel: "11 件を今日に移動", undo: "元に戻す"
    )

    // MARK: - 种子

    /// `daysAgo` 天前 0 点(指定 hour 则带钟点)。日期按运行时 Date() 推算。
    private func daysAgo(_ n: Int, hour: Int = 0) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -n, to: calendar.startOfDay(for: Date()))!
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    private func payload(_ title: String, _ date: Date, category: UITestCategory, hasDueTime: Bool = false) -> UITestTodoPayload {
        UITestTodoPayload(title: title, dueDate: date, hasDueTime: hasDueTime, category: category)
    }

    /// §6 标准种子:最近 7 天 11 件(昨天 6、前天 4、三天前 1)+ 更早 6 件(8/15/22/26/29/31 天前)+ 今天 3 件。
    /// 最近 11 件落在三天里,清单顶部分成三节;更早 6 件各在不同日子,「7 天以前」一节六行各带日期。
    private func standardSeed(_ lang: Lang) -> [UITestTodoPayload] {
        let categories: [UITestCategory] = [.work, .life, .health, .finance, .study, .social, .other]
        var items: [UITestTodoPayload] = []
        let recentPlan: [(daysAgo: Int, count: Int)] = [(1, 6), (2, 4), (3, 1)]
        var index = 0
        for plan in recentPlan {
            for k in 0..<plan.count {
                // 最近 7 天的都带钟点(9:00~14:00):移到今天后钟点原样保留,截图里看得见。
                items.append(payload(lang.titles[index], daysAgo(plan.daysAgo, hour: 9 + k), category: categories[index % categories.count], hasDueTime: true))
                index += 1
            }
        }
        for older in [8, 15, 22, 26, 29, 31] {
            items.append(payload(lang.titles[index], daysAgo(older), category: categories[index % categories.count]))
            index += 1
        }
        while index < lang.titles.count {
            items.append(payload(lang.titles[index], daysAgo(0, hour: 9 + (index - 17)), category: categories[index % categories.count], hasDueTime: true))
            index += 1
        }
        return items
    }

    /// §6 第 6 行种子:没有任何过期任务(今天 3 件 + 明天 2 件),对照「没有便利贴时标题行不变」。
    private func noOverdueSeed(_ lang: Lang) -> [UITestTodoPayload] {
        let categories: [UITestCategory] = [.work, .life, .health, .finance, .study]
        var items: [UITestTodoPayload] = []
        for k in 0..<3 {
            items.append(payload(lang.titles[17 + k], daysAgo(0, hour: 9 + k), category: categories[k], hasDueTime: true))
        }
        for k in 0..<2 {
            items.append(payload(lang.titles[10 + k], daysAgo(-1 - k), category: categories[3 + k]))
        }
        return items
    }

    // MARK: - 启动

    /// 整体重建 launchArguments 并启动(先 terminate 防僵尸)。JSON 由 JSONEncoder 出,单行。
    private func launch(_ lang: Lang, seed: [UITestTodoPayload], extraArguments: [String] = []) throws {
        let data = try JSONEncoder().encode(seed)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8), "种子 JSON 编码失败")
        app.terminate()
        app.launchArguments = [
            "-AppleLanguages", "(\(lang.tag))",
            "-AppleLocale", lang.appleLocale,
            "--ui-testing",
            "--enable-accessibility-identifiers",
            "--reset-user-data",
            "--skip-onboarding",
            "--preset-todos",
            "--todos-data=\(json)",
        ] + extraArguments
        app.launch()
    }

    // MARK: - 查询

    private var note: XCUIElement { app.buttons["OverdueNote"] }
    private var noteDismiss: XCUIElement { app.buttons["OverdueNoteDismiss"] }
    private var submit: XCUIElement { app.buttons["OverduePickSubmit"] }
    private var pickClose: XCUIElement { app.buttons["OverduePickClose"] }

    private func buttonByLabel(_ labels: [String]) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
    }

    private var settingsButton: XCUIElement {
        let byID = app.buttons["HomeSettingsButton"]
        return byID.exists ? byID : app.buttons.matching(NSPredicate(format: "label IN %@", ["设置", "Settings", "設定"])).firstMatch
    }

    /// 月视图大标题:zh/ja "12月",en "Dec";看的月份不在今年时带年份("2026年12月" / "Dec 2026")。
    /// 英文分支必须枚举月份名:泛写成 `^[A-Z][a-z]{2}$` 会同时命中星期行的 "Mon"…"Sun",
    /// `firstMatch` 只是靠 a11y 树顺序才碰巧拿到月份。
    private var monthTitle: XCUIElement {
        app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@",
                        "^([0-9]{4}年)?[0-9]{1,2}月$|^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)( [0-9]{4})?$")
        ).firstMatch
    }

    private func firstWeekdayLabel(_ lang: Lang) -> XCUIElement? {
        app.staticTexts.matching(NSPredicate(format: "label == %@", lang.firstWeekday))
            .allElementsBoundByIndex.min { $0.frame.minY < $1.frame.minY }
    }

    private var calendarTabButton: XCUIElement {
        let byID = app.buttons["CalendarTabButton"]
        return byID.exists ? byID : buttonByLabel(["日历", "Calendar", "カレンダー"])
    }

    private var todayTabButton: XCUIElement {
        let byID = app.buttons["TodayTabButton"]
        return byID.exists ? byID : buttonByLabel(["今日", "Today", "今日"])
    }

    /// 首页就绪:设置按钮出现。
    @discardableResult
    private func waitForHome(timeout: TimeInterval = 10) -> Bool {
        settingsButton.waitForExistence(timeout: timeout)
    }

    /// 切到日历 tab 并等月视图就绪,再留 1.2s 给入场动画 / 便利贴落下动画收尾。
    private func openCalendarTab(_ lang: Lang) {
        XCTAssertTrue(calendarTabButton.waitForExistence(timeout: 5), "[\(lang.tag)] 日历 tab 应存在")
        calendarTabButton.tap()
        XCTAssertTrue(monthTitle.waitForExistence(timeout: 4), "[\(lang.tag)] 月视图大标题应出现")
        Thread.sleep(forTimeInterval: 1.2)
    }

    // MARK: - 测量与截屏

    /// 一个锚点的 frame:[minX, minY, width, height];元素不存在时为 null。
    private func frameLine(_ key: String, _ el: XCUIElement?) -> String {
        guard let el, el.exists else { return "\"\(key)\":null" }
        let f = el.frame
        return String(format: "\"%@\":[%.1f,%.1f,%.1f,%.1f]", key, f.minX, f.minY, f.width, f.height)
    }

    /// 打印实测值 + 挂永久附件。frame 全部取自 a11y 树(pt)。
    private func measureAndCapture(_ name: String, lang: Lang) {
        var lines: [String] = []

        lines.append(frameLine("settings", settingsButton))
        lines.append(frameLine("monthTitle", monthTitle.exists ? monthTitle : nil))
        lines.append(frameLine("note", note.exists ? note : nil))
        lines.append(frameLine("noteDismiss", noteDismiss.exists ? noteDismiss : nil))
        lines.append(frameLine("todayTab", todayTabButton.exists ? todayTabButton : nil))
        lines.append(frameLine("calendarTab", calendarTabButton.exists ? calendarTabButton : nil))
        // 星期行首列标签:头部底边 = 它的顶 − 4(网格顶部内边距 xxs)。
        lines.append(frameLine("weekday", firstWeekdayLabel(lang)))
        if let weekday = firstWeekdayLabel(lang), let settings = settingsButton.exists ? settingsButton : nil {
            let headerTop = settings.frame.minY - 8
            let headerBottom = weekday.frame.minY - 4
            lines.append(String(format: "\"headerHeight\":%.1f", headerBottom - headerTop))
        } else {
            lines.append("\"headerHeight\":null")
        }
        // 便利贴与月份 / 齿轮是否相交(含 × 的 44 点击区)。
        if note.exists, monthTitle.exists, settingsButton.exists {
            let n = note.frame
            let m = monthTitle.frame
            let g = settingsButton.frame
            let d = noteDismiss.exists ? noteDismiss.frame : n
            func overlaps(_ a: CGRect, _ b: CGRect) -> Bool { a.intersects(b) }
            lines.append("\"noteOverlapsMonth\":\(overlaps(n, m))")
            lines.append("\"noteOverlapsGear\":\(overlaps(n, g))")
            lines.append("\"dismissHitOverlapsGear\":\(overlaps(d, g))")
            lines.append(String(format: "\"noteCenterYInTitleRow\":%.1f", n.midY - g.midY))
            if noteDismiss.exists {
                // × 视觉圆 20pt,以 44 点击区为中心;状态栏高度 SE 20 / 其余 62(Pro 系)。只看纵向。
                lines.append(String(format: "\"dismissCircleTop\":%.1f", d.midY - 10))
            }
        }
        let window = app.windows.firstMatch.frame
        lines.append(String(format: "\"window\":[%.1f,%.1f,%.1f,%.1f]", window.minX, window.minY, window.width, window.height))
        print("MEASURE_SHOT \(name) {\(lines.joined(separator: ","))}")
        attachScreenshot(name)
    }

    private func attachScreenshot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 对照用:头部 / 标题行各锚点 frame 的 JSON(不截图也不依赖便利贴)。锚点全按 identifier / 三语 label 找,与语言无关。
    private func measureHeaderAnchors(_ name: String) {
        var lines: [String] = []
        lines.append(frameLine("settings", settingsButton))
        lines.append(frameLine("todayTab", todayTabButton))
        lines.append(frameLine("calendarTab", calendarTabButton))
        lines.append(frameLine("monthTitle", monthTitle.exists ? monthTitle : nil))
        print("MEASURE_SHOT \(name) {\(lines.joined(separator: ","))}")
    }

    /// 字号上限的回归断言:贴纸与默认档同大小(17 Pro 中文实测 102.3×53.6,见 test01)。
    /// 不锁的话 AX 档位是 177×94.9;只量不断言的话,上限被人拿掉套件照样绿。
    private func assertNoteDefaultSize() {
        XCTAssertTrue(note.waitForExistence(timeout: 3), "便利贴应出现")
        XCTAssertEqual(note.frame.width, 102.3, accuracy: 0.5, "贴纸宽度应与默认档一致")
        XCTAssertEqual(note.frame.height, 53.6, accuracy: 0.5, "贴纸高度应与默认档一致")
    }

    // MARK: - §6 第 1 行:17 Pro,日历页,三语

    func test01_NoteThreeLanguages_Pro() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        for lang in [zh, en, ja] {
            try launch(lang, seed: standardSeed(lang))
            XCTAssertTrue(waitForHome(), "[\(lang.tag)] 首页应出现")
            openCalendarTab(lang)
            XCTAssertTrue(note.waitForExistence(timeout: 3), "[\(lang.tag)] 有最近 7 天没做完的,便利贴应出现")
            measureAndCapture("note-\(shortTag(lang))-pro", lang: lang)
        }
    }

    // MARK: - §6 第 2 行:SE 第 3 代、17 Pro Max,英文

    func test02_NoteEnglish_SeAndProMax() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["se", "promax"])
        try launch(en, seed: standardSeed(en))
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(en)
        XCTAssertTrue(note.waitForExistence(timeout: 3), "有最近 7 天没做完的,便利贴应出现(放不下则本用例失败,见 test07)")
        measureAndCapture("note-en-\(deviceTag == "se" ? "se" : "promax")", lang: en)
    }

    // MARK: - §6 第 3 行:清单,中英各两张

    func test03_Sheet_TopAndBottom() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        for lang in [zh, en] {
            try launch(lang, seed: standardSeed(lang))
            XCTAssertTrue(waitForHome(), "[\(lang.tag)] 首页应出现")
            openCalendarTab(lang)
            XCTAssertTrue(note.waitForExistence(timeout: 3), "[\(lang.tag)] 便利贴应出现")
            note.tap()
            XCTAssertTrue(pickClose.waitForExistence(timeout: 5), "[\(lang.tag)] 清单应弹出")
            XCTAssertEqual(submit.label, lang.submitLabel, "[\(lang.tag)] 11 件默认勾上")
            attachScreenshot("sheet-\(shortTag(lang))-top")
            // 滚到底:11 件三节 + 6 件一节,一屏放不下;向上滑两次到「7 天以前」。
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.5)
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            attachScreenshot("sheet-\(shortTag(lang))-bottom")
            pickClose.tap()
            XCTAssertTrue(pickClose.waitForNonExistence(timeout: 3), "[\(lang.tag)] 关闭后清单收起")
        }
    }

    // MARK: - §6 第 4 行:移动之后,提示还在的时候

    func test04_Moved_ToastWithUndo() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: standardSeed(zh))
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(zh)
        XCTAssertTrue(note.waitForExistence(timeout: 3), "便利贴应出现")
        let barsBefore = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MonthGridBar_'")).count
        note.tap()
        XCTAssertTrue(pickClose.waitForExistence(timeout: 5), "清单应弹出")
        submit.tap()
        XCTAssertTrue(pickClose.waitForNonExistence(timeout: 5), "移动后清单收起")
        let undoButton = app.buttons.matching(NSPredicate(format: "label == %@", zh.undo)).firstMatch
        XCTAssertTrue(undoButton.waitForExistence(timeout: 3), "应出现带「撤销」的提示")
        XCTAssertFalse(note.exists, "移完后便利贴收起")
        let barsAfter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MonthGridBar_'")).count
        print("MEASURE_SHOT moved-zh {\"barsBefore\":\(barsBefore),\"barsAfter\":\(barsAfter),\"undoVisible\":true}")
        attachScreenshot("moved-zh")
    }

    // MARK: - §6 第 5 行:今日页,改前改后同一份数据

    func test05_TodayPage_BeforeAfter() throws {
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: standardSeed(zh))
        XCTAssertTrue(waitForHome(), "首页应出现")
        Thread.sleep(forTimeInterval: 0.8)
        measureHeaderAnchors("today-\(phase())-zh")
        attachScreenshot("today-\(phase())-zh")
    }

    // MARK: - §6 第 6 行:日历页没有过期任务,改前改后

    func test06_CalendarNoOverdue_BeforeAfter() throws {
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: noOverdueSeed(zh))
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(zh)
        if !isBeforePhase {
            XCTAssertFalse(note.exists, "没有过期任务不该有便利贴")
        }
        measureHeaderAnchors("calendar-\(phase())-zh")
        attachScreenshot("calendar-\(phase())-zh")
    }

    // MARK: - §6 第 7 行:系统字号 AX3

    func test07_Note_AX3() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: standardSeed(zh), extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ])
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(zh)
        // 贴纸字号上限锁在默认档(OverdueNoteView.dynamicTypeSize(...large),用户 2027-01-01 拍板):
        // AX3 下贴纸 frame 应与默认档一致(102.3×53.6 / × 点击区同默认),头部仍随 Dynamic Type 变高。
        assertNoteDefaultSize()
        measureAndCapture("note-ax3-zh", lang: zh)
    }

    /// 字号上限的上边界:XXXL(最大的普通档)下贴纸也应与默认档一致。
    func test09_Note_XXXL() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: standardSeed(zh), extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL",
        ])
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(zh)
        assertNoteDefaultSize()
        measureAndCapture("note-xxxl-zh", lang: zh)
    }

    /// §6 第 7 行的对照:AX3 下**没有**过期任务时的头部高度。便利贴槽位固定 44pt、不参与撑高,
    /// 这个数应与 test07 的 headerHeight 相等——证明 AX3 下头部变高是 Dynamic Type 本身,不是便利贴。
    func test08_AX3_HeaderWithoutNote_Control() throws {
        try skipIfBeforePhase()
        try skipUnlessDevice(["pro"])
        try launch(zh, seed: noOverdueSeed(zh), extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ])
        XCTAssertTrue(waitForHome(), "首页应出现")
        openCalendarTab(zh)
        XCTAssertFalse(note.exists, "没有过期任务不该有便利贴")
        measureAndCapture("note-ax3-control-zh", lang: zh)
    }

    // MARK: - 命名

    private func shortTag(_ lang: Lang) -> String {
        switch lang.tag {
        case "zh-Hans": return "zh"
        case "en": return "en"
        case "ja": return "ja"
        default: return lang.tag
        }
    }

    private func phase() -> String { isBeforePhase ? "before" : "after" }
}
