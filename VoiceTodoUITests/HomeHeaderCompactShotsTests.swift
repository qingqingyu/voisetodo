import XCTest

/// 首页头部压缩 + 月历网格铺高的截图验收套件(docs/home-header-compact-task.md §6)。
///
/// 运行方式:不由常规 UI 测试套件跑——用环境变量门禁:
/// ```
/// TEST_RUNNER_HEADER_COMPACT_SHOTS=1 xcodebuild test \
///   -project VoiceTodo.xcodeproj -scheme VoiceTodo \
///   -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
///   -only-testing:VoiceTodoUITests/HomeHeaderCompactShotsTests
/// ```
/// 三台设备各跑一轮(iPhone SE test / iPhone 17 Pro / iPhone 17 Pro Max),
/// 用 `TEST_RUNNER_HEADER_COMPACT_DEVICE=<se|pro|promax>` 声明当前设备,
/// 各用例据此自判是否跳过;附件名按任务书 §6 固定(如 month-zh-se.png)。
/// 附件从 xcresult 导出:`xcrun xcresulttool export attachments`。
///
/// 实测值以 `MEASURE {json}` 行打印到 runner stdout(xcodebuild 日志可见),
/// 对照任务书 §0.4 / §6 逐条核对。
///
/// 已知陷阱(沿用 ScreenshotUITests 的结论,不再重验):
/// - Home 根容器 identifier 污染子元素 → tab/FAB/统计条一律 label 直查;
/// - 对不存在的 identifier 查询会触发取证 dump、runner 被 jetsam 杀 →
///   只查确定性存在的元素(种子保证的日期格),或 label/谓词兜底;
/// - 种子 JSON 标题不得含撇号(会毁 JSON);
/// - 同一用例多次 launch 前必须先 terminate(僵尸 app 卡死启动)。
final class HomeHeaderCompactShotsTests: XCTestCase {

    private var appHelper: AppLaunchHelper!

    // MARK: - 门禁与设备路由

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard ProcessInfo.processInfo.environment["HEADER_COMPACT_SHOTS"] == "1" else {
            throw XCTSkip("截图套件只由 HEADER_COMPACT_SHOTS=1 运行")
        }
        appHelper = AppLaunchHelper()
    }

    override func tearDown() {
        appHelper = nil
        super.tearDown()
    }

    /// 当前声明的设备标签(se / pro / promax)。
    private var deviceTag: String {
        ProcessInfo.processInfo.environment["HEADER_COMPACT_DEVICE"] ?? "pro"
    }

    private func skipIfDeviceNot(_ allowed: Set<String>) throws {
        guard allowed.contains(deviceTag) else {
            throw XCTSkip("本用例只在 \(allowed.joined(separator: "/")) 上跑,当前 \(deviceTag)")
        }
    }

    // MARK: - 种子与启动

    private struct Lang {
        let tag: String          // -AppleLanguages 值
        let appleLocale: String  // -AppleLocale 值
        let localeIdentifier: String
        let titles: [String]     // 无撇号
    }

    private let zh = Lang(
        tag: "zh-Hans", appleLocale: "zh_CN", localeIdentifier: "zh-Hans",
        titles: ["整理季度汇报材料", "私人训练课", "给绿萝浇水", "准备周会材料", "牙医复诊",
                 "买生日礼物", "读三十页书", "给爸妈打电话", "采购一周食材", "听力练习二十分钟"]
    )
    private let en = Lang(
        tag: "en", appleLocale: "en_US", localeIdentifier: "en-US",
        titles: ["Finish quarterly report", "Personal training session", "Water the plants",
                 "Prep for team weekly", "Dentist follow-up", "Buy a birthday gift",
                 "Read thirty pages", "Call parents", "Grocery run for the week",
                 "Listening practice"]
    )
    private let ja = Lang(
        tag: "ja", appleLocale: "ja_JP", localeIdentifier: "ja-JP",
        titles: ["四半期報告を仕上げる", "パーソナルトレーニング", "観葉植物に水をやる",
                 "週会議の資料準備", "歯医者の再診", "誕生日プレゼントを買う",
                 "三十ページ読む", "両親に電話する", "一週間の買い物", "リスニング練習"]
    )

    /// 任务多的月份种子:当月每天 1~3 条(15 号留空供 §6.3),今日 6 条(2 完成)。
    /// 日期全部由运行时 Date() 推算;UUID 固定序号保证重跑 diff 稳定。
    private func seedJSON(for lang: Lang) throws -> String {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let createdAt = todayStart.addingTimeInterval(-32 * 86400).timeIntervalSinceReferenceDate

        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) throws -> Double {
            let date = try XCTUnwrap(
                calendar.date(byAdding: DateComponents(day: dayOffset, hour: hour, minute: minute), to: todayStart),
                "种子日期计算失败"
            )
            return date.timeIntervalSinceReferenceDate
        }

        var index = 0
        func item(
            _ title: String,
            category: String,
            due: Double?,
            hasDueTime: Bool = false,
            isCompleted: Bool = false,
            completedAt: Double? = nil
        ) -> String {
            index += 1
            var fields: [String] = [
                "\"id\":\"bbbb0000-0000-4000-8000-\(String(format: "%012d", index))\"",
                "\"title\":\"\(title)\"",
            ]
            if let due {
                fields.append("\"dueDate\":\(String(format: "%.3f", due))")
            }
            fields.append("\"hasDueTime\":\(hasDueTime)")
            fields.append("\"priority\":\"normal\"")
            fields.append("\"category\":\"\(category)\"")
            fields.append("\"isCompleted\":\(isCompleted)")
            if let completedAt {
                fields.append("\"completedAt\":\(String(format: "%.3f", completedAt))")
            }
            fields.append("\"createdAt\":\(String(format: "%.3f", createdAt))")
            fields.append("\"needsAIProcessing\":false")
            fields.append("\"sortOrder\":\(index)")
            fields.append("\"extractionOutcome\":\"parsed\"")
            fields.append("\"source\":\"voice\"")
            fields.append("\"localeIdentifier\":\"\(lang.localeIdentifier)\"")
            return "{" + fields.joined(separator: ",") + "}"
        }

        let categories = ["work", "study", "life", "health", "finance", "social"]
        var objects: [String] = []

        // 今日 6 条(4 开放 + 2 完成):进度条 X / Y 可见(§6.1)。
        for day in 0..<6 {
            objects.append(item(
                lang.titles[day],
                category: categories[day % categories.count],
                due: try at(0, 9 + day),
                isCompleted: day >= 4,
                completedAt: day >= 4 ? try at(0, 8 + day, 30) : nil
            ))
        }

        // 当月其余每天 1~3 条;15 号(今日恰为 15 号则 16 号)整天空,供 §6.3。
        let range = calendar.range(of: .day, in: .month, for: todayStart) ?? (1...28)
        let emptyDayNumber = calendar.component(.day, from: todayStart) == 15 ? 16 : 15
        for dayNumber in 1...(range.upperBound - 1) where dayNumber != emptyDayNumber {
            let comps = DateComponents(calendar: calendar, year: calendar.component(.year, from: todayStart),
                                       month: calendar.component(.month, from: todayStart), day: dayNumber)
            let dayDate = try XCTUnwrap(calendar.date(from: comps), "当月日期构造失败")
            let dayOffset = calendar.dateComponents([.day], from: todayStart, to: dayDate).day ?? 0
            let count = 1 + (dayNumber % 3)
            for k in 0..<count {
                objects.append(item(
                    lang.titles[(dayNumber + k * 3) % lang.titles.count],
                    category: categories[(dayNumber + k) % categories.count],
                    due: try at(dayOffset, 8 + (dayNumber + k) % 11)
                ))
            }
        }

        return "[" + objects.joined(separator: ",") + "]"
    }

    /// 整体重建 launchArguments 并启动(先 terminate 防僵尸)。
    private func launch(_ lang: Lang, extraArguments: [String] = []) throws {
        appHelper.app.terminate()
        appHelper.app.launchArguments = [
            "-AppleLanguages", "(\(lang.tag))",
            "-AppleLocale", lang.appleLocale,
            "--ui-testing",
            "--enable-accessibility-identifiers",
            "--reset-user-data",
            "--skip-onboarding",
            "--preset-todos",
            "--todos-data=\(try seedJSON(for: lang))",
        ] + extraArguments
        appHelper.app.launch()
    }

    // MARK: - 就绪探测与查询助手

    /// locale 无关的首页就绪探测(同 ScreenshotUITests)。
    @discardableResult
    private func waitForHomeNeutral(timeout: TimeInterval = 10) -> Bool {
        let app = appHelper.app
        let probes = [
            app.otherElements["HomeHeader"],
            app.otherElements["MonthHomeView"],
            app.tables["TodoList"],
        ]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if probes.contains(where: \.exists) { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return false
    }

    private func buttonByLabel(_ labels: [String]) -> XCUIElement {
        appHelper.app.buttons.matching(
            NSPredicate(format: "label IN %@", labels)
        ).firstMatch
    }

    /// 月视图就绪:月份大标题(zh "12月" / en "Dec" / ja "12月")。
    @discardableResult
    private func waitForMonthTitle(timeout: TimeInterval = 4) -> Bool {
        appHelper.app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}月$|^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)$")
        ).firstMatch.waitForExistence(timeout: timeout)
    }

    /// 切到日历 tab 并等月视图就绪。
    private func openCalendarTab(_ lang: Lang) throws {
        let calendarTab = buttonByLabel(["日历", "Calendar", "カレンダー"])
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 3.0), "[\(lang.tag)] 日历 tab 应存在")
        calendarTab.tap()
        XCTAssertTrue(waitForMonthTitle(), "[\(lang.tag)] 月视图大标题应出现")
        Thread.sleep(forTimeInterval: 0.8)
    }

    // MARK: - 测量与截屏

    /// 打印实测值 + 挂永久附件。frame 全部取自 a11y 树(点坐标)。
    private func measureAndCapture(_ name: String) {
        let app = appHelper.app
        var lines: [String] = []

        if app.otherElements["HomeHeader"].exists {
            let f = app.otherElements["HomeHeader"].frame
            lines.append(String(format: "\"headerFrame\":[%.1f,%.1f,%.1f,%.1f]", f.minX, f.minY, f.width, f.height))
        } else {
            lines.append("\"headerFrame\":null")
        }

        // RecordFAB 的 a11y 元素 = VoiceFAB 外层 ZStack(光晕参与布局)→
        // 高度 = 直径 + 光晕外溢×2(32)。宽度会被 .frame(maxWidth: .infinity)
        // 撑成全屏(容器 identifier 污染的既有记录),只信高度。
        let fab = app.otherElements["RecordFAB"].exists
            ? app.otherElements["RecordFAB"]
            : app.buttons["RecordFAB"]
        if fab.exists {
            let f = fab.frame
            lines.append(String(format: "\"fabHaloFrame\":[%.1f,%.1f,%.1f,%.1f]", f.minX, f.minY, f.width, f.height))
            lines.append(String(format: "\"fabDiameterEst\":%.1f", f.height - 32))
        } else {
            lines.append("\"fabHaloFrame\":null")
        }

        // 月历格子范围(存在时):网格顶=首格顶,底=末格底。
        let cells = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'MonthGridCell_'")
        )
        if cells.count > 0 {
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = -CGFloat.greatestFiniteMagnitude
            for i in 0..<min(cells.count, 60) {
                let f = cells.element(boundBy: i).frame
                minY = min(minY, f.minY)
                maxY = max(maxY, f.maxY)
            }
            lines.append(String(format: "\"gridTop\":%.1f,\"gridBottom\":%.1f,\"gridHeight\":%.1f",
                                minY, maxY, maxY - minY))
        } else {
            lines.append("\"gridTop\":null,\"gridBottom\":null")
        }

        print("MEASURE_SHOT \(name) {\(lines.joined(separator: ","))}")

        Thread.sleep(forTimeInterval: 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - §6.1 日历 tab 展开月视图(三台设备,zh)

    func test01_MonthViewZH() throws {
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(), "首页应出现")
        try openCalendarTab(zh)
        measureAndCapture("month-zh-\(deviceTag)")
        appHelper.app.terminate()
    }

    // MARK: - §6.2 SE 上英文/日文(SE only)

    func test02_MonthViewEnJa() throws {
        try skipIfDeviceNot(["se"])
        for lang in [en, ja] {
            try launch(lang)
            XCTAssertTrue(waitForHomeNeutral(), "[\(lang.tag)] 首页应出现")
            try openCalendarTab(lang)
            // §6.2:切换行不换行、不截断,进度完整显示。
            let progress = appHelper.app.buttons.matching(
                NSPredicate(format: "label MATCHES %@", "^[0-9]+ / [0-9]+$")
            ).firstMatch
            XCTAssertTrue(progress.waitForExistence(timeout: 3.0),
                          "[\(lang.tag)] 进度(切换行右侧)应完整显示")
            measureAndCapture("month-\(lang.tag)-se")
            appHelper.app.terminate()
        }
    }

    // MARK: - §6.3 选中无任务的日子,进度隐藏但头部高度不变(17 Pro)

    func test03_EmptyDay() throws {
        try skipIfDeviceNot(["pro"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(), "首页应出现")
        try openCalendarTab(zh)

        // 先量有任务日(今天)的头部高度。
        measureAndCapture("month-empty-day-zh--before-empty") // 中间产物,结果文档不引用

        // 种子保证 15 号(或 16 号)整天空。格子 identifier 是确定性的:
        // MonthGridCell_<年-月-日>(HomeMonthGridButton)。
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let emptyDayNumber = calendar.component(.day, from: today) == 15 ? 16 : 15
        var comps = calendar.dateComponents([.year, .month], from: today)
        comps.day = emptyDayNumber
        let emptyDay = try XCTUnwrap(calendar.date(from: comps), "空日构造失败")
        let key = emptyDay.formatted(.dateTime.year().month().day())
        let cell = appHelper.app.descendants(matching: .any)
            .matching(identifier: "MonthGridCell_\(key)").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 3.0), "空日格子应存在(\(key))")
        cell.tap()
        Thread.sleep(forTimeInterval: 1.0)

        // 进度应隐藏(整行淡出),头部高度与有任务日完全一致(§1.3)。
        let progress = appHelper.app.buttons.matching(
            NSPredicate(format: "label MATCHES %@", "^[0-9]+ / [0-9]+$")
        ).firstMatch
        XCTAssertFalse(progress.exists, "空日进度应隐藏")
        measureAndCapture("month-empty-day-zh")
        appHelper.app.terminate()
    }

    // MARK: - §6.4 折叠态:周条 + 列表(Pro Max)

    func test04_Collapsed() throws {
        try skipIfDeviceNot(["promax"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(), "首页应出现")
        try openCalendarTab(zh)

        // 网格中部向下拖 180pt 折叠(阈值 40 / 满量 80,慢速避免被判 flick 也无妨,
        // flick 同样 snap 到折叠端)。
        let window = appHelper.app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        let end = start.withOffset(CGVector(dx: 0, dy: 180))
        start.press(forDuration: 0.15, thenDragTo: end)
        Thread.sleep(forTimeInterval: 1.2)

        // 折叠成功的信号:今日列表行出现(选中日=今天,有种子任务)。
        XCTAssertTrue(appHelper.app.buttons["TodoCell_0"].waitForExistence(timeout: 5.0),
                      "折叠后应出现列表首行")

        var extra = ""
        let strip = appHelper.app.descendants(matching: .any)
            .matching(identifier: "WeekStripCard").firstMatch
        let firstCard = appHelper.app.buttons["TodoCell_0"]
        if strip.exists && firstCard.exists {
            let gap = firstCard.frame.minY - strip.frame.maxY
            extra = String(format: ",\"weekStripBottom\":%.1f,\"firstCardTop\":%.1f,\"stripToCardGap\":%.1f",
                           strip.frame.maxY, firstCard.frame.minY, gap)
        } else {
            extra = ",\"weekStripBottom\":null,\"firstCardTop\":null"
        }
        print("MEASURE_COLLAPSED \(extra)")

        Thread.sleep(forTimeInterval: 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "collapsed-zh-promax"
        attachment.lifetime = .keepAlways
        add(attachment)
        appHelper.app.terminate()
    }

    // MARK: - §6.5 今日 tab 列表滚到最底(17 Pro)

    func test05_TodayBottom() throws {
        try skipIfDeviceNot(["pro"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(), "首页应出现")
        // 今日 tab 是默认 tab,直接滚到底。
        appHelper.app.swipeUp(velocity: .slow)
        appHelper.app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 0.6)
        measureAndCapture("today-bottom-zh")
        appHelper.app.terminate()
    }

    // MARK: - §6.6 动态字号 AX3(17 Pro)

    func test06_AX3() throws {
        try skipIfDeviceNot(["pro"])
        try launch(zh, extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraLarge",
        ])
        XCTAssertTrue(waitForHomeNeutral(), "首页应出现")
        try openCalendarTab(zh)
        // §6.6:tab 文字不被裁切——label 仍能查到即视为在树内可完整朗读;
        // 视觉截断由截图人工复核。
        XCTAssertTrue(buttonByLabel(["日历", "Calendar"]).exists, "AX3 下日历 tab 应存在")
        XCTAssertTrue(buttonByLabel(["今日", "Today"]).exists, "AX3 下今日 tab 应存在")
        measureAndCapture("month-ax3-zh")
        appHelper.app.terminate()
    }
}
