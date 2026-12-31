import XCTest

/// App 启动助手
/// 封装 XCUIApplication 启动，注入 --ui-testing 参数
class AppLaunchHelper {
    let app: XCUIApplication
    private let baseLaunchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_Hans"]
    private let defaultUITestArguments = ["--ui-testing", "--enable-accessibility-identifiers"]

    init() {
        app = XCUIApplication()
        // 强制中文渲染：S12 等用例断言中文界面文案，而文案有英文翻译；
        // 不固定语言时英文模拟器会渲染英文导致断言失败。参数在实例上持续，覆盖所有 launch* 变体。
        app.launchArguments = baseLaunchArguments
    }

    /// 启动 App 并注入 UI 测试参数
    func launch() {
        configureLaunchArguments(["--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并配置特定场景
    /// - Parameter scenario: 场景名称
    func launch(withScenario scenario: String) {
        configureLaunchArguments(["--scenario=\(scenario)", "--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并跳过引导（已授权状态）
    func launchWithCompletedOnboarding(scenario: String? = nil) {
        var arguments = ["--skip-onboarding", "--reset-user-data"]
        if let scenario {
            arguments.append("--scenario=\(scenario)")
        }
        configureLaunchArguments(arguments)
        app.launch()
    }

    /// 启动 App 并模拟网络断开
    func launchWithNetworkOff(scenario: String? = nil) {
        var arguments = ["--network-off", "--reset-user-data"]
        if let scenario {
            arguments.append("--scenario=\(scenario)")
        }
        configureLaunchArguments(arguments)
        app.launch()
    }

    /// 启动 App 并模拟麦克风权限被拒绝
    func launchWithMicPermissionDenied() {
        configureLaunchArguments(["--mic-permission-denied", "--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并模拟语音识别权限被拒绝
    func launchWithSpeechPermissionDenied() {
        configureLaunchArguments(["--speech-permission-denied", "--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并模拟日历权限被拒绝
    func launchWithCalendarPermissionDenied() {
        configureLaunchArguments(["--calendar-permission-denied", "--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并模拟:跳过 onboarding + 日历权限被拒 + 显式开启「首次带日期
    /// 待办后的一次性日历询问」(UI 测试默认抑制该询问,防既有场景断言被弹层
    /// 打断;专测该流程时用本入口)。--skip-onboarding 让 FirstVoiceTrial 保持
    /// notArmed,首次确认不会被 wow 条件吞掉。
    func launchWithCalendarAskDenied() {
        configureLaunchArguments(["--calendar-permission-denied", "--calendar-ask",
                                  "--skip-onboarding", "--reset-user-data"])
        app.launch()
    }

    /// 启动 App 并预置待办数据
    /// - Parameters:
    ///   - todos: 预置的待办数据
    ///   - resetUserData: 是否同时 `--reset-user-data`。预置任务只存在内存里,重启后要重新种;
    ///     验证「UserDefaults 里的状态跨启动保留」的用例重启时传 `false`(docs/overdue-sticky-note-task.md §5.2)。
    func launchWithPresetTodos(_ todos: [UITestTodoPayload], resetUserData: Bool = true) {
        var arguments = ["--preset-todos"]
        do {
            let data = try JSONEncoder().encode(todos)
            guard let jsonString = String(data: data, encoding: .utf8) else {
                XCTFail("预置待办数据无法转换为 UTF-8 JSON")
                return
            }
            arguments.append("--todos-data=\(jsonString)")
        } catch {
            XCTFail("预置待办数据编码失败: \(error)")
            return
        }
        arguments.append("--skip-onboarding")
        if resetUserData {
            arguments.append("--reset-user-data")
        }
        configureLaunchArguments(arguments)
        app.launch()
    }

    /// 重新启动 App，保留已有数据（不注入 --reset-user-data / --skip-onboarding）
    /// 用于验证 hasCompletedOnboarding 等持久化状态在重启后保持。
    func relaunchPreservingData() {
        configureLaunchArguments([])
        app.launch()
    }

    /// 等待 App 完全启动
    func waitForAppReady(timeout: TimeInterval = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts["今天"].exists
                || app.buttons["录音添加待办"].exists
                || app.otherElements["HomeRootView"].exists
                || app.otherElements["RootTabView"].exists
                || app.otherElements["MonthHomeView"].exists
                || app.tables["TodoList"].exists {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        XCTFail("首页根视图应该在规定时间内出现")
    }

    /// 重置 App 状态（清空数据库）
    func resetAppState() {
        // 通过菜单或按钮触发重置（需要 App 实现）
        // 或者直接 terminate 并重新 launch
        app.terminate()
        launch()
    }

    private func configureLaunchArguments(_ arguments: [String]) {
        app.launchArguments = baseLaunchArguments + defaultUITestArguments + arguments
    }
}

// MARK: - UI Element Helpers

extension AppLaunchHelper {
    /// 录音按钮
    var recordButton: XCUIElement {
        let identifiedButton = app.buttons["RecordFAB"]
        return identifiedButton.exists ? identifiedButton : app.buttons["录音添加待办"]
    }

    var homeHeader: XCUIElement {
        let identifiedButton = app.buttons["HomeSettingsButton"]
        return identifiedButton.exists ? identifiedButton : app.buttons["设置"]
    }

    var manualInputTextView: XCUIElement {
        let identifiedTextView = app.textViews["ManualInputTextView"]
        return identifiedTextView.exists ? identifiedTextView : app.textViews.firstMatch
    }

    var switchToKeyboardButton: XCUIElement {
        let identifiedButton = app.buttons["InputSwitchToKeyboard"]
        return identifiedButton.exists ? identifiedButton : app.buttons["改用键盘"]
    }

    var inputSendButton: XCUIElement {
        let identifiedButton = app.buttons["InputSendButton"]
        return identifiedButton.exists ? identifiedButton : app.buttons["生成"]
    }

    /// 确认弹窗
    var confirmSheet: XCUIElement {
        let identifiedSheet = app.otherElements["ConfirmSheet"]
        return identifiedSheet.exists ? identifiedSheet : cancelButton
    }

    /// 语音原文区域
    var transcriptArea: XCUIElement {
        app.staticTexts["TranscriptArea"]
    }

    /// 待办列表
    var todoList: XCUIElement {
        app.tables["TodoList"]
    }

    /// 确认添加按钮
    var confirmButton: XCUIElement {
        let identifiedButton = app.buttons["ConfirmAddButton"]
        if identifiedButton.exists { return identifiedButton }
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "添加 ")).firstMatch
    }

    var extractedTodoList: XCUIElement {
        confirmSheet.otherElements["ExtractedTodoList"]
    }

    /// 取消按钮
    var cancelButton: XCUIElement {
        let identifiedButton = app.buttons["CancelButton"]
        return identifiedButton.exists ? identifiedButton : app.buttons["取消"]
    }

    /// Toast 提示
    var toast: XCUIElement {
        app.otherElements["Toast"]
    }

    /// 空状态视图
    var emptyState: XCUIElement {
        app.otherElements["EmptyState"]
    }

    /// 引导视图
    var onboardingView: XCUIElement {
        app.otherElements["OnboardingView"]
    }

    /// AI 处理披露卡「同意并继续」按钮(onboarding 权限步未同意时渲染;
    /// identifier 由 AIConsentDisclosureCard 暴露,onboarding 内嵌与运行时
    /// gate sheet 共用同一标识)。
    var aiConsentAgreeButton: XCUIElement {
        app.buttons["AIConsentAgreeButton"]
    }

    /// onboarding 权限步先过 AI 披露同意:未同意时「下一步」禁用、权限卡
    /// 与 Skip 不渲染(2026-10-09 合规 gate)。返回按钮是否存在并点击。
    @discardableResult
    func agreeAIConsent(timeout: TimeInterval = 2.0) -> Bool {
        guard aiConsentAgreeButton.waitForExistence(timeout: timeout) else { return false }
        aiConsentAgreeButton.tap()
        return true
    }

    /// 下一步按钮（引导中）
    var nextButton: XCUIElement {
        let identifierMatch = app.buttons["NextButton"]
        if identifierMatch.exists {
            return identifierMatch
        }

        // 中间各步 label 统一「下一步」(onboarding.button.next)、Action Button 页是
        // 「知道了」、完成页是「去试一句」(onboarding.button.try_voice),都加入匹配集合。
        let labels = ["下一步", "跳过", "知道了", "去试一句", "继续", "Next", "Skip", "Got it", "Try a Sentence", "Continue"]
        return app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
    }

    /// 跳转设置按钮
    var openSettingsButton: XCUIElement {
        app.buttons["OpenSettingsButton"]
    }
}

// MARK: - Action Helpers

extension AppLaunchHelper {
    /// 点击录音按钮并等待录音状态
    func startRecording() {
        recordButton.tap()
        XCTAssertTrue(switchToKeyboardButton.waitForExistence(timeout: 2.0), "录音面板应该出现")
    }

    /// 按窗口坐标点击 FAB。
    ///
    /// FAB 的 a11y 元素受容器 identifier 污染会被撑成全屏帧,identifier/label 查询
    /// 命中的巨型元素 tap 落在屏幕中心而非按钮(走完 onboarding 后的 a11y 树尤其如此,
    /// 见 S18/S19)。FAB 视觉位置是确定的:底部中央,距底 padding 16 + 光晕下半外溢 16,
    /// 中心 y = 窗口 maxY - 68(今日 tab 72pt)。maxY - 52 距中心 16pt,仍在 36pt
    /// 半径内 → 命中(历史校准值,公式自始偏差 16pt,靠半径余量兜住)。
    /// 日历 tab 56pt(2026-12)中心 y = maxY - 60,距 maxY - 52 为 8pt,半径 28 内
    /// → 同一坐标仍命中。坐标按 SE 测试机型校准(无 home indicator 安全 inset)。
    func tapRecordFABByCoordinate() {
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        origin.withOffset(CGVector(dx: window.frame.midX, dy: window.frame.maxY - 52)).tap()
    }

    /// 停止录音。录音态按钮 label 是「停止录音」(a11y.stop_recording),
    /// 键盘态是「生成」——identifier 优先,两种 label 都兜底。
    func stopRecording() {
        let identified = app.buttons["InputSendButton"]
        let sendButton: XCUIElement
        if identified.waitForExistence(timeout: 2.0) {
            sendButton = identified
        } else {
            let byLabel = app.buttons.matching(
                // "Stop recording" 是 a11y.stop_recording 的实际 en 文案(小写 r),
                // "Stop Recording" 大写变体一并保留作兼容。
                NSPredicate(format: "label IN %@", ["停止录音", "生成", "Stop recording", "Stop Recording", "Generate"])
            ).firstMatch
            XCTAssertTrue(byLabel.waitForExistence(timeout: 2.0), "录音面板发送按钮应该出现")
            sendButton = byLabel
        }
        XCTAssertTrue(sendButton.waitUntilEnabled(timeout: 2.0), "录音面板发送按钮应该可用")
        sendButton.tap()
        // 等待录音指示器消失
        let recordingIndicator = app.otherElements["RecordingIndicator"]
        XCTAssertTrue(recordingIndicator.waitForNonExistence(timeout: 2.0), "录音指示器应该消失")
    }

    func submitKeyboardInput(_ text: String) {
        XCTAssertTrue(switchToKeyboardButton.waitForExistence(timeout: 2.0), "键盘切换按钮应该出现")
        switchToKeyboardButton.tap()

        XCTAssertTrue(manualInputTextView.waitForExistence(timeout: 2.0), "键盘输入框应该出现")
        manualInputTextView.tap()
        manualInputTextView.typeText(text)

        XCTAssertTrue(inputSendButton.waitUntilEnabled(timeout: 2.0), "键盘输入完成后发送按钮应该可用")
        inputSendButton.tap()
    }

    /// 等待确认弹窗出现
    func waitForConfirmSheet(timeout: TimeInterval = 5.0) {
        XCTAssertTrue(confirmSheet.waitForExistence(timeout: timeout), "确认弹窗应该在规定时间内出现")
    }

    /// 等待 Toast 出现
    func waitForToast(timeout: TimeInterval = 3.0) {
        XCTAssertTrue(toast.waitForExistence(timeout: timeout), "Toast 应该在规定时间内出现")
    }

    /// 等待 Toast 消失
    func waitForToastDismiss(timeout: TimeInterval = 3.0) {
        XCTAssertTrue(toast.waitForNonExistence(timeout: timeout), "Toast 应该在规定时间内消失")
    }

    /// 点击确认添加按钮
    func tapConfirmButton() {
        XCTAssertTrue(confirmButton.isEnabled, "确认按钮应该可用")
        confirmButton.tap()
    }

    func extractedTodoCount() -> Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'DeleteTodo_'")).count
    }

    /// 点击取消按钮
    func tapCancelButton() {
        cancelButton.tap()
    }

    /// 删除确认弹窗中的指定待办
    /// - Parameter index: 待办索引
    func deleteTodoInSheet(at index: Int) {
        let deleteButton = app.buttons["DeleteTodo_\(index)"]
        XCTAssertTrue(deleteButton.exists, "删除按钮应该存在")
        deleteButton.tap()

        // 等待删除动画完成
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: deleteButton
        )
        XCTWaiter().wait(for: [expectation], timeout: 1.0)
    }

    /// 编辑确认弹窗中的指定待办
    /// - Parameters:
    ///   - index: 待办索引
    ///   - newTitle: 新标题
    func editTodoInSheet(at index: Int, newTitle: String) {
        let titleText = app.staticTexts["TodoTitleText_\(index)"]
        XCTAssertTrue(titleText.exists, "待办标题应该存在")
        titleText.tap()

        let todoField = app.textFields["TodoTitle_\(index)"]
        XCTAssertTrue(todoField.exists, "待办文本框应该存在")

        todoField.tap()
        todoField.clearText()
        todoField.typeText(newTitle)
    }

    /// 在主界面勾选指定待办
    /// - Parameter index: 待办索引
    func toggleTodoCompletion(at index: Int) {
        let checkbox = todoList.buttons["TodoCheckbox_\(index)"]
        XCTAssertTrue(checkbox.exists, "勾选框应该存在")
        checkbox.tap()
    }

    /// 在主界面左滑删除指定待办
    /// - Parameter index: 待办索引
    func swipeDeleteTodo(at index: Int) {
        let cell = todoList.cells["TodoCell_\(index)"]
        XCTAssertTrue(cell.exists, "待办单元格应该存在")
        cell.swipeLeft()

        let deleteButton = cell.buttons["Delete"]
        XCTAssertTrue(deleteButton.exists, "删除按钮应该出现")
        deleteButton.tap()
    }
}

// MARK: - XCUIElement Extension

extension XCUIElement {
    /// 清空文本字段内容
    func clearText() {
        guard let stringValue = value as? String else { return }

        let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count)
        typeText(deleteString)
    }

    /// 等待元素不存在
    /// - Parameter timeout: 超时时间
    /// - Returns: 是否成功等待
    @discardableResult
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        return result == .completed
    }

    /// 等待元素变为可用
    /// - Parameter timeout: 超时时间
    /// - Returns: 是否成功等待
    @discardableResult
    func waitUntilEnabled(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        return result == .completed
    }
}
