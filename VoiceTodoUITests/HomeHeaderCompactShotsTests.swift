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
/// 实测值以 `MEASURE_SHOT {json}` 行打印到 runner stdout(xcodebuild 日志可见),
/// 对照任务书 §0.4 / §6 逐条核对。
///
/// 测量锚点全部走 label / 元素类型,**不用 identifier**:`HomeView` 根上挂的
/// `accessibilityIdentifier("HomeRootView")` 会把所有子元素的 identifier 覆盖掉
/// (2026-12-02 实测层级 dump:头部/格子/FAB/周条的 identifier 全是 HomeRootView),
/// 只有格子内层的事件条 `MonthGridBar_*` 幸免。可靠锚点:
/// - 设置按钮(label 设置/Settings/設定)= 标题行,44×44 与行同高;
/// - 星期行首列标签(一/Mon/月)= 头部底边 + 网格顶部内边距 4;
/// - 格子内层「日期数字」子 Button(label 为纯数字,frame 与格子完全一致);
/// - FAB(label panel.fab.record)= 光晕 ZStack,高 = 直径 + 32。
///
/// 已知陷阱(沿用 ScreenshotUITests 的结论,不再重验):
/// - 对不存在的 identifier 查询会触发取证 dump、runner 被 jetsam 杀 → 只查确定性存在的元素;
/// - 种子 JSON 标题不得含撇号(会毁 JSON);
/// - 同一用例多次 launch 前必须先 terminate(僵尸 app 卡死启动)。
///
/// 本轮(2026-12-02/03)实测新增:
/// - 选格子用坐标点日数字(0.12 处),且只对**空格子**生效:有事件条的格子任何点位的合成点击
///   都不触发 onSelect(基线同样,既有行为);探针靠种子参数把目标日留空。
/// - 折叠手势是**向上拖**;拖拽起止点落在同一格子 Button 内会被当成格子点击,起手要在非按钮区。
/// - 动态字号启动参数用 UIKit 缩写名(`UICTContentSizeCategoryAccessibilityXL` = AX3),
///   写 Swift API 名不报错但静默无效。
/// - 通过的用例 xcresult 不带录屏,要看动画用 `simctl io <udid> recordVideo` 外录后 ffmpeg 抽帧。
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
        // a11y label(与 Localizable.xcstrings 同步)
        let todayTab: String     // tab.today
        let calendarTab: String  // tab.calendar
        let settings: String     // settings.title
        let fab: String          // panel.fab.record
        let firstWeekday: String // home.week.mon(星期行首列,周一开始)
    }

    private let zh = Lang(
        tag: "zh-Hans", appleLocale: "zh_CN", localeIdentifier: "zh-Hans",
        titles: ["整理季度汇报材料", "私人训练课", "给绿萝浇水", "准备周会材料", "牙医复诊",
                 "买生日礼物", "读三十页书", "给爸妈打电话", "采购一周食材", "听力练习二十分钟"],
        todayTab: "今日", calendarTab: "日历", settings: "设置", fab: "录音添加待办", firstWeekday: "一"
    )
    private let en = Lang(
        tag: "en", appleLocale: "en_US", localeIdentifier: "en-US",
        titles: ["Finish quarterly report", "Personal training session", "Water the plants",
                 "Prep for team weekly", "Dentist follow-up", "Buy a birthday gift",
                 "Read thirty pages", "Call parents", "Grocery run for the week",
                 "Listening practice"],
        todayTab: "Today", calendarTab: "Calendar", settings: "Settings",
        fab: "Tap to record a todo", firstWeekday: "Mon"
    )
    private let ja = Lang(
        tag: "ja", appleLocale: "ja_JP", localeIdentifier: "ja-JP",
        titles: ["四半期報告を仕上げる", "パーソナルトレーニング", "観葉植物に水をやる",
                 "週会議の資料準備", "歯医者の再診", "誕生日プレゼントを買う",
                 "三十ページ読む", "両親に電話する", "一週間の買い物", "リスニング練習"],
        todayTab: "今日", calendarTab: "カレンダー", settings: "設定",
        fab: "タップしてタスクを録音", firstWeekday: "月"
    )

    /// 任务多的月份种子:当月每天 1~3 条(15 号留空供 §6.3),今日额外 6 条(2 完成)。
    /// 注意当月循环不排除今天,今日实际 = 6 + (1 + 日号 % 3) 条,进度条可见即可(§6.1)。
    /// 日期全部由运行时 Date() 推算;UUID 固定序号保证重跑 diff 稳定。
    /// - Parameters:
    ///   - extraEmptyDays: 额外留空的日号(§4.1 探针用:留空末行某天,空格子才能被合成点击选中)。
    ///   - minBars: 强制某天至少 N 条(探针用:末行放一个 3 条的格子,行内容 83pt > 80pt 容器)。
    private func seedJSON(
        for lang: Lang, extraEmptyDays: Set<Int> = [], minBars: [Int: Int] = [:]
    ) throws -> String {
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
        // Calendar.range 返回半开区间(1..<32),回退值须同为 Range<Int>,否则类型推断级联报错。
        let range = calendar.range(of: .day, in: .month, for: todayStart) ?? (1..<29)
        let emptyDayNumber = calendar.component(.day, from: todayStart) == 15 ? 16 : 15
        for dayNumber in 1...(range.upperBound - 1)
        where dayNumber != emptyDayNumber && !extraEmptyDays.contains(dayNumber) {
            let comps = DateComponents(calendar: calendar, year: calendar.component(.year, from: todayStart),
                                       month: calendar.component(.month, from: todayStart), day: dayNumber)
            let dayDate = try XCTUnwrap(calendar.date(from: comps), "当月日期构造失败")
            let dayOffset = calendar.dateComponents([.day], from: todayStart, to: dayDate).day ?? 0
            let count = max(1 + (dayNumber % 3), minBars[dayNumber] ?? 0)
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
    private func launch(
        _ lang: Lang, extraArguments: [String] = [],
        seedEmptyDays: Set<Int> = [], seedMinBars: [Int: Int] = [:]
    ) throws {
        appHelper.app.terminate()
        appHelper.app.launchArguments = [
            "-AppleLanguages", "(\(lang.tag))",
            "-AppleLocale", lang.appleLocale,
            "--ui-testing",
            "--enable-accessibility-identifiers",
            "--reset-user-data",
            "--skip-onboarding",
            "--preset-todos",
            "--todos-data=\(try seedJSON(for: lang, extraEmptyDays: seedEmptyDays, minBars: seedMinBars))",
        ] + extraArguments
        appHelper.app.launch()
    }

    // MARK: - 查询助手(label 锚点)

    private var app: XCUIApplication { appHelper.app }

    private func buttonByLabel(_ labels: [String]) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label IN %@", labels)
        ).firstMatch
    }

    /// 切到日历 tab 并等月视图就绪(月份大标题:zh/ja "12月",en "Dec")。
    private func openCalendarTab(_ lang: Lang) throws {
        let calendarTab = buttonByLabel([lang.calendarTab])
        XCTAssertTrue(calendarTab.waitForExistence(timeout: 3.0), "[\(lang.tag)] 日历 tab 应存在")
        calendarTab.tap()
        XCTAssertTrue(waitForMonthTitle(), "[\(lang.tag)] 月视图大标题应出现")
        // 等网格格子铺出来(日期数字子 Button ≥ 28 个),再留 0.8s 给入场动画收尾。
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && monthDayCellButtons().count < 28 {
            Thread.sleep(forTimeInterval: 0.15)
        }
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// 月视图就绪:月份大标题(zh "12月" / en "Dec" / ja "12月")。
    private func waitForMonthTitle(timeout: TimeInterval = 4) -> Bool {
        app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}月$|^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)$")
        ).firstMatch.waitForExistence(timeout: timeout)
    }

    /// 首页就绪(label 锚点):切换行两个 tab 或 FAB 任一出现。
    @discardableResult
    private func waitForHomeNeutral(_ lang: Lang, timeout: TimeInterval = 10) -> Bool {
        let probes = [
            buttonByLabel([lang.todayTab]),
            buttonByLabel([lang.calendarTab]),
            buttonByLabel([lang.fab]),
        ]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if probes.contains(where: \.exists) { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return false
    }

    /// 进度入口内层按钮(label "X / Y",三种语言同形)。
    private var progressButton: XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label MATCHES %@", "^[0-9]+ / [0-9]+$")
        ).firstMatch
    }

    /// 月视图格子:每个格子内层有一个「日期数字」Button(label 纯数字,溢出时形如 "2、+4"),
    /// frame 与格子完全一致。按高度 ≥ 40 过滤掉周条的日按钮;再按 label 排除进度按钮
    /// ("X / Y",默认 32 高、AX3 下 44 高会混进高度过滤)。
    private func monthDayCellButtons() -> [XCUIElement] {
        let predicate = NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}(\\D.*)?$")
        return app.buttons.matching(predicate).allElementsBoundByIndex
            .filter { $0.frame.height >= 40 && !$0.label.contains(" / ") }
    }

    /// 星期行首列标签(周一开始)。取同 label 里最靠上的那个。
    private func firstWeekdayLabel(_ lang: Lang) -> XCUIElement? {
        let matches = app.staticTexts.matching(NSPredicate(format: "label == %@", lang.firstWeekday))
            .allElementsBoundByIndex
        return matches.min { $0.frame.minY < $1.frame.minY }
    }

    /// FAB(label 锚点;SwiftUI Button 带 accessibilityLabel,按 buttons 类型查)。
    private func fabElement(_ lang: Lang) -> XCUIElement {
        app.buttons[lang.fab]
    }

    // MARK: - 测量与截屏

    /// 打印实测值 + 挂永久附件。frame 全部取自 a11y 树。
    /// - Parameter includeCells:只在日历 tab 月视图下为 true;今日列表里以时间开头的卡片
    ///   label 也会命中数字前缀正则,今日 tab 不算格子。
    private func measureAndCapture(_ name: String, lang: Lang, includeCells: Bool = true) {
        var lines: [String] = []

        func frame(_ key: String, _ el: XCUIElement?) {
            guard let el, el.exists else {
                lines.append("\"\(key)\":null")
                return
            }
            let f = el.frame
            lines.append(String(format: "\"%@\":[%.1f,%.1f,%.1f,%.1f]", key, f.minX, f.minY, f.width, f.height))
        }

        // 标题行:设置按钮 44×44,与标题行同高同位。
        frame("settingsFrame", buttonByLabel([lang.settings]))
        // 切换行:今日/日历 tab 文字(28×24,默认字号)。
        frame("todayTabFrame", buttonByLabel([lang.todayTab]))
        frame("calendarTabFrame", buttonByLabel([lang.calendarTab]))
        // 进度入口(切换行右侧或独立行,32 高)。隐藏时为 null。
        frame("progressFrame", progressButton)
        // 星期行首列标签:头部底边 + 4(网格顶部内边距 xxs)。
        frame("weekdayFrame", firstWeekdayLabel(lang))
        // 月历格子范围:网格顶 = 首行格顶,底 = 末行格底;行数 = 不同 minY 的个数。
        let cells = includeCells ? monthDayCellButtons() : []
        if cells.isEmpty {
            lines.append("\"cells\":null")
        } else {
            let frames = cells.map(\.frame)
            let minY = frames.map(\.minY).min() ?? 0
            let maxY = frames.map(\.maxY).max() ?? 0
            let rows = Set(frames.map { Int($0.minY.rounded()) }).count
            let rowHeights = Set(frames.map { Int($0.height.rounded()) }).sorted()
            lines.append(String(format: "\"cells\":{\"count\":%d,\"rows\":%d,\"top\":%.1f,\"bottom\":%.1f,\"rowHeights\":%@}",
                                frames.count, rows, minY, maxY, "\(rowHeights)"))
        }
        // FAB:光晕 ZStack,高 = 直径 + 光晕外溢×2(32);宽被 maxWidth: .infinity 撑成全屏,只信高度。
        let fab = fabElement(lang)
        if fab.exists {
            let f = fab.frame
            let diameter = f.height - 32
            lines.append(String(format: "\"fab\":{\"haloTop\":%.1f,\"haloBottom\":%.1f,\"top\":%.1f,\"diameter\":%.1f}",
                                f.minY, f.maxY, f.minY + 16, diameter))
        } else {
            lines.append("\"fab\":null")
        }
        // 窗口(设备像素点)。
        let window = app.windows.firstMatch.frame
        lines.append(String(format: "\"window\":[%.1f,%.1f,%.1f,%.1f]", window.minX, window.minY, window.width, window.height))

        print("MEASURE_SHOT \(name) {\(lines.joined(separator: ","))}")
        attachHierarchyDump("\(name)--hierarchy")
        attachScreenshot(name)
    }

    private func attachScreenshot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 层级 dump 附件(取证用,结果文档不引用)。
    private func attachHierarchyDump(_ name: String) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - §6.1 日历 tab 展开月视图(三台设备,zh)

    func test01_MonthViewZH() throws {
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        try openCalendarTab(zh)
        measureAndCapture("month-zh-\(deviceTag)", lang: zh)
        app.terminate()
    }

    // MARK: - §6.2 SE 上英文/日文(SE only)

    func test02_MonthViewEnJa() throws {
        try skipIfDeviceNot(["se"])
        for lang in [en, ja] {
            try launch(lang)
            XCTAssertTrue(waitForHomeNeutral(lang), "[\(lang.tag)] 首页应出现")
            try openCalendarTab(lang)
            // §6.2:切换行不换行、不截断,进度完整显示。
            XCTAssertTrue(progressButton.waitForExistence(timeout: 3.0),
                          "[\(lang.tag)] 进度(切换行右侧)应完整显示")
            measureAndCapture("month-\(lang.tag)-se", lang: lang)
            app.terminate()
        }
    }

    // MARK: - §6.3 选中无任务的日子,进度隐藏但头部高度不变(17 Pro)

    func test03_EmptyDay() throws {
        try skipIfDeviceNot(["pro"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        try openCalendarTab(zh)

        // 先量有任务日(今天)的头部高度。
        measureAndCapture("month-empty-day-zh--before-empty", lang: zh) // 中间产物,结果文档不引用

        // 种子保证 15 号(或 16 号)整天空。格子 identifier 被根容器污染,按 label 前缀找:
        // 外层格子 Button 的 label 形如 "12月15日,星期二,无待办"(app 进程 zh_CN,
        // 与 runner 同 locale,Date.formatted 结果一致)。
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let emptyDayNumber = calendar.component(.day, from: today) == 15 ? 16 : 15
        var comps = calendar.dateComponents([.year, .month], from: today)
        comps.day = emptyDayNumber
        let emptyDay = try XCTUnwrap(calendar.date(from: comps), "空日构造失败")
        let prefix = emptyDay.formatted(.dateTime.month().day())
        let cell = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 3.0), "空日格子应存在(\(prefix))")
        // 坐标点日数字(格顶居中),不用 cell.tap():实测对格子中心合成点击不触发
        // onSelect(录屏无变化),与「月历 Pass 3b」记录的坐标点法一致。
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        Thread.sleep(forTimeInterval: 1.0)

        // 进度应隐藏(整行淡出),头部高度与有任务日完全一致(§1.3)。
        XCTAssertFalse(progressButton.exists, "空日进度应隐藏")
        measureAndCapture("month-empty-day-zh", lang: zh)
        app.terminate()
    }

    // MARK: - §6.4 折叠态:周条 + 列表(Pro Max)

    func test04_Collapsed() throws {
        try skipIfDeviceNot(["promax"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        try openCalendarTab(zh)

        // 网格中部**向上**拖 180pt 折叠:HomeView 的 SimultaneousDragGesture 以
        // translation.height < 0(手指上移)增加 collapseProgress,向下是展开方向。
        // 阈值 40 / 满量 80,180pt 足以越过 0.5 snap 到折叠端(任务书「下拉收起」系笔误)。
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        let end = start.withOffset(CGVector(dx: 0, dy: -180))
        start.press(forDuration: 0.15, thenDragTo: end)
        Thread.sleep(forTimeInterval: 1.2)

        // 折叠成功的信号:周条出现。周条日按钮 label 形如「六、5」(星期、日号),63pt 高;
        // 淡出的月网格格子仍在 a11y 树里(label 以「12月」开头),不会命中此正则。
        let stripDeadline = Date().addingTimeInterval(5)
        var stripDays: [XCUIElement] = []
        while Date() < stripDeadline {
            stripDays = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "^.+、[0-9]{1,2}$"))
                .allElementsBoundByIndex
            if stripDays.count >= 7 { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertGreaterThanOrEqual(stripDays.count, 7, "折叠后周条应出现")

        // 锚点(2026-12-02 层级 dump 校准):
        // - 周条底边 = 图例行(工作/学习/… 六个 StaticText)底边 + weekStripPaddingBottom(10);
        // - 列表首卡顶边 = CollectionView.minY(「整天」分组头就是首卡的上段);
        // - 两个原始锚点直接相减得 stripToListRaw,卡片边距 = raw − 10。改前改后比 raw 即可。
        var lines: [String] = []
        if stripDays.isEmpty {
            lines.append("\"stripDays\":null")
        } else {
            let frames = stripDays.map(\.frame)
            let minY = frames.map(\.minY).min() ?? 0
            let maxY = frames.map(\.maxY).max() ?? 0
            lines.append(String(format: "\"stripDays\":{\"count\":%d,\"top\":%.1f,\"bottom\":%.1f}",
                                frames.count, minY, maxY))
        }
        let legendLabels = ["工作", "学习", "生活", "健康", "财务", "社交"]
        let legend = app.staticTexts.matching(NSPredicate(format: "label IN %@", legendLabels)).allElementsBoundByIndex
        let legendBottom = legend.map(\.frame.maxY).max()
        let legendTop = legend.map(\.frame.minY).min()
        let list = app.collectionViews.firstMatch
        let listTop = list.exists ? list.frame.minY : nil
        let firstTodo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "TodoCell_0")).firstMatch
        if let legendTop, let legendBottom {
            lines.append(String(format: "\"legend\":{\"top\":%.1f,\"bottom\":%.1f,\"count\":%d}", legendTop, legendBottom, legend.count))
        } else {
            lines.append("\"legend\":null")
        }
        if let listTop {
            lines.append(String(format: "\"listTop\":%.1f", listTop))
        } else {
            lines.append("\"listTop\":null")
        }
        if let listTop, let legendBottom {
            let raw = listTop - legendBottom
            lines.append(String(format: "\"stripToListRaw\":%.1f,\"stripToListCardEdge\":%.1f", raw, raw - 10))
        }
        if firstTodo.exists {
            let f = firstTodo.frame
            lines.append(String(format: "\"firstTodo\":[%.1f,%.1f,%.1f,%.1f]", f.minX, f.minY, f.width, f.height))
        } else {
            lines.append("\"firstTodo\":null")
        }
        print("MEASURE_COLLAPSED {\(lines.joined(separator: ","))}")
        attachHierarchyDump("collapsed-zh-promax--hierarchy")
        attachScreenshot("collapsed-zh-promax")
        app.terminate()
    }

    // MARK: - §6.5 今日 tab 列表滚到最底(17 Pro)

    func test05_TodayBottom() throws {
        try skipIfDeviceNot(["pro"])
        try launch(zh)
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        // 今日 tab 是默认 tab,直接滚到底。
        app.swipeUp(velocity: .slow)
        app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 0.6)
        measureAndCapture("today-bottom-zh", lang: zh, includeCells: false)
        app.terminate()
    }

    // MARK: - §6.6 动态字号 AX3(17 Pro)

    func test06_AX3() throws {
        try skipIfDeviceNot(["pro"])
        // 原始字符串名是 UIKit 的缩写形式(AccessibilityXL = AX3),不是 Swift API 的
        // `UIContentSizeCategory.accessibilityExtraLarge`;写错不报错,静默按默认字号渲染。
        try launch(zh, extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
        ])
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        try openCalendarTab(zh)
        // §6.6:tab 文字不被裁切——label 仍能查到即视为在树内可完整朗读;
        // 视觉截断由截图人工复核。
        XCTAssertTrue(buttonByLabel([zh.calendarTab]).exists, "AX3 下日历 tab 应存在")
        XCTAssertTrue(buttonByLabel([zh.todayTab]).exists, "AX3 下今日 tab 应存在")
        measureAndCapture("month-ax3-zh", lang: zh)
        app.terminate()
    }


    // MARK: - §4.1 收起动画裁切探针(Pro Max;外录抽帧,截图不入库)

    /// 选中末行(29 号)后慢速上拖收起,看选中周底部是否可见地被裁。
    /// 收起容器固定 48 + 80,Pro Max 展开态行高 96 → 理论多裁 16pt,网格同时在淡出。
    /// 通过的用例 xcresult 不带录屏,用 `xcrun simctl io <udid> recordVideo` 外录后 ffmpeg 抽帧。
    ///
    /// 种子变体:29 号留空(空格子才能被合成点击选中——有事件条的格子任何点位都不触发
    /// onSelect,基线同样,属既有行为,见结果文档「顺带发现」);31 号强制 3 条,
    /// 让末行内容高度(2 + 13.3 + 2 + 3×22 ≈ 83pt)超过 80pt 容器,才真正暴露裁切。
    func test07_CollapseClipProbe() throws {
        try skipIfDeviceNot(["promax"])
        try launch(zh, seedEmptyDays: [29], seedMinBars: [31: 3])
        XCTAssertTrue(waitForHomeNeutral(zh), "首页应出现")
        try openCalendarTab(zh)

        // 坐标点末行 29 号(空格子)的日数字,同 test03。
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var comps = calendar.dateComponents([.year, .month], from: today)
        comps.day = 29
        let lastRowDay = try XCTUnwrap(calendar.date(from: comps), "末行日期构造失败")
        let cell = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", lastRowDay.formatted(.dateTime.month().day()))
        ).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 3.0), "末行格子应存在")
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        Thread.sleep(forTimeInterval: 1.0)
        let progress = progressButton
        print("PROBE_SELECT cell29 selected=\(cell.isSelected) frame=\(cell.frame) progress=\(progress.exists ? progress.label : "null")")
        XCTAssertTrue(cell.isSelected, "末行 29 号应被选中")

        // 拖拽起手在星期行首列标签「一」的中心(非按钮区,且基线/改后头部高度不同也能命中):
        // 起止点若落在同一格子 Button 内,松手会被当成格子点击派发 onSelect,折叠手势被取消(首测实测)。
        // 慢速上拖(100pt/s)79pt 后按住 1.5s(实测停留态进度 ≈ 0.7,网格约 30% 透明度,
        // 正好能看见选中周底部被收缩中的容器裁掉),松手 snap 到折叠;
        // 再下拉展开,拖 74pt 按住 1.5s 作第二停留点。进度换算:(位移 − 40 阈值) / 40 满量。
        let weekdayLabel = try XCTUnwrap(firstWeekdayLabel(zh), "星期行首列标签应存在")
        let start = weekdayLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        print("PROBE_DRAG start=\(weekdayLabel.frame)")
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -79)),
                    withVelocity: .slow, thenHoldForDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.5)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 1.5)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -74)),
                    withVelocity: .slow, thenHoldForDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.0)
        attachScreenshot("collapse-clip-probe-promax")
        app.terminate()
    }
}
