import SwiftUI
import SwiftData
import UserNotifications

@main
struct VoiceTodoApp: App {
    // MARK: - SwiftData

    /// SwiftData ModelContainer
    let modelContainer: ModelContainer
    let startupStorageError: String?

    // MARK: - State

    @StateObject private var coordinator: AppCoordinator
    @StateObject private var todoStore: TodoStore
    @StateObject private var permissionManager = PermissionManager()
    @StateObject private var entitlementManager: EntitlementManager
    @StateObject private var quotaUsage: QuotaUsage
    @StateObject private var notificationSync: TodoNotificationSync
    @StateObject private var systemIndexSync: TodoSystemIndexSync
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showOnboarding = false

    /// Action Button / 快捷指令投递的「开始录音」请求。
    /// intent 的 perform 在 App 进程里跑但够不到 @StateObject，故经单例中转。
    @ObservedObject private var actionButtonSignal = ActionButtonLaunchSignal.shared
    /// 「打开待办」intent(聚焦搜索点击 / Siri / 快捷指令)投递的导航请求,同理经单例中转。
    @ObservedObject private var navigationSignal = IntentNavigationSignal.shared
    // MARK: - Environment

    @Environment(\.scenePhase) private var scenePhase

    // MARK: - Initialization

    init() {
        let appStart = Date()
        let uiTestOptions = UITestLaunchOptions.current
        print("🔍 [DIAG] app.init.start — 如果 Xcode console 看到这行说明 print 工作正常")
        VoiceTodoLog.app.info("app.init.start isUITesting=\(uiTestOptions.isUITesting) resetUserData=\(uiTestOptions.resetUserData) skipOnboarding=\(uiTestOptions.skipOnboarding)")

        if uiTestOptions.isUITesting, let presetTodosDecodeError = uiTestOptions.presetTodosDecodeError {
            VoiceTodoLog.app.critical("app.ui_test.preset_decode_failed error=\(VoiceTodoLog.errorSummary(presetTodosDecodeError), privacy: .public)")
            fatalError("Invalid UI test preset todo data: \(presetTodosDecodeError)")
        }

        if uiTestOptions.resetUserData {
            UserDefaults.standard.removeObject(forKey: "hasCompletedOnboarding")
            // 一次性迁移:v2 起 onboarding 内嵌付费墙,不再需要跨 modal 的 pending 标志。
            // 老版本残留的 true 不清除会让 onboarding 完成后多停留 600ms 等 dismiss 动画,
            // 但不会真正弹 paywall(代码已删)—— 清掉避免 plist 一直留着这个孤儿键。
            UserDefaults.standard.removeObject(forKey: "pendingPaywallAfterOnboarding")
            // 同步清引导标记:让 UI 测试每次重置后都能验证首次下拉引导动画。
            UserDefaults.standard.removeObject(forKey: "hasShownExpandMonthHint")
            // 首次语音试用状态一并清:重置后走完 onboarding 应重新 arm(§3.8a)。
            UserDefaults.standard.removeObject(forKey: FirstVoiceTrial.storageKey)
            // paywall 簿记一并清:数据容器跨测试运行保留,录音成功计数会累积到 5 次
            // 阈值,提前写冷却时间戳,把 first_wow 路径挡在 14 天冷却外(S18 的教训)。
            // 重置语义 = 全新安装,计数与冷却都应是零。
            UserDefaults.standard.removeObject(forKey: AppCoordinator.recordingSuccessCountKey)
            UserDefaults.standard.removeObject(forKey: AppCoordinator.lastPaywallAutoShownAtKey)
            // 日历延后询问的一次性 flag 一并清:重置语义 = 全新安装,flag 残留会让
            // 带 --calendar-ask 的场景(S16)在同一模拟器重跑时 sheet 永不弹出。
            UserDefaults.standard.removeObject(forKey: CalendarWriteMode.deferredAskShownKey)
            // AI 同意标志一并清:重置 = 全新安装,必须重新走披露同意。
            AppGroupConfig.setAIConsentGranted(false)
            // 入口卡手动关闭标记一并清:重置 = 全新安装,卡应回到常驻(未冷却)
            // 状态——上一轮测试点过的 × 若残留,回顾页入口卡在后续用例里 7 天
            // 不出现,依赖它的截图/流程用例会连环误红。
            UserDefaults.standard.removeObject(forKey: ReviewEntryDismissStore.dismissedAtKey)
            // 便利贴「今天收起」标记一并清:重置 = 全新安装,日历页便利贴不该被上一轮
            // 测试点过的 × 挡到第二天。
            UserDefaults.standard.removeObject(forKey: OverdueNoteView.hiddenDayKey)
            VoiceTodoLog.app.warning("app.init.reset_user_data")
        }

        if uiTestOptions.skipOnboarding {
            UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
            // 跳过 onboarding = 测试环境所有引导视为已完成,AI 同意同理预置,
            // 否则首次录音/键盘输入会被同意 gate 的 sheet 打断既有场景断言。
            AppGroupConfig.setAIConsentGranted(true)
        }

        let schema = VoiceTodoSchema.schema

        let sharedContainerAvailable = AppGroupConfig.sharedContainerURL != nil
        let shouldUseSharedContainer = !uiTestOptions.isUITesting && sharedContainerAvailable
        let shouldBlockForMissingSharedContainer = ModelContainerStartupPolicy.shouldBlockForMissingSharedContainer(
            isUITesting: uiTestOptions.isUITesting,
            sharedContainerAvailable: sharedContainerAvailable
        )

        // 配置 SwiftData ModelContainer。UI 测试和 DEBUG 无 entitlement 环境允许本地 fallback。
        // 显式关闭 iCloud 同步:现有 schema 含 .unique 等 CloudKit 不支持的约束,开同步前须先走 V2 迁移(见 docs/swiftdata-schema-v1-baseline.md)
        let container: ModelContainer
        let storageError: String?
        if shouldBlockForMissingSharedContainer {
            VoiceTodoLog.app.error("app.storage.shared_container_missing blocking=true isUITesting=\(uiTestOptions.isUITesting)")
            do {
                let configuration = ModelConfiguration(
                    schema: schema,
                    isStoredInMemoryOnly: true,
                    allowsSave: true,
                    cloudKitDatabase: .none
                )
                container = try ModelContainer(
                    for: schema,
                    configurations: configuration
                )
                storageError = ErrorMessages.sharedStorageUnavailable
            } catch {
                VoiceTodoLog.app.critical("app.storage.startup_error_container_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                fatalError("Failed to create startup error ModelContainer: \(error)")
            }
        } else {
            do {
                let configuration: ModelConfiguration
                if shouldUseSharedContainer {
                    configuration = ModelConfiguration(
                        schema: schema,
                        isStoredInMemoryOnly: false,
                        allowsSave: true,
                        groupContainer: .identifier(AppGroupConfig.identifier),
                        cloudKitDatabase: .none
                    )
                } else {
                    configuration = ModelConfiguration(
                        schema: schema,
                        isStoredInMemoryOnly: uiTestOptions.isUITesting,
                        allowsSave: true,
                        cloudKitDatabase: .none
                    )
                }
                container = try ModelContainer(
                    for: schema,
                    configurations: configuration
                )
                storageError = nil
                VoiceTodoLog.app.info("app.storage.container_created shared=\(shouldUseSharedContainer) inMemory=\(uiTestOptions.isUITesting)")
            } catch {
                let allowsFallback = ModelContainerStartupPolicy.allowsLocalFallback(
                    isUITesting: uiTestOptions.isUITesting,
                    attemptedSharedContainer: shouldUseSharedContainer,
                    sharedContainerAvailable: sharedContainerAvailable
                )
                VoiceTodoLog.app.error("app.storage.primary_container_failed shared=\(shouldUseSharedContainer) allowsFallback=\(allowsFallback) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                do {
                    let fallbackConfig = ModelConfiguration(
                        schema: schema,
                        isStoredInMemoryOnly: uiTestOptions.isUITesting || !allowsFallback,
                        cloudKitDatabase: .none
                    )
                    container = try ModelContainer(
                        for: schema,
                        configurations: fallbackConfig
                    )
                    storageError = allowsFallback ? nil : ErrorMessages.sharedStorageUnavailable
                    VoiceTodoLog.app.info("app.storage.fallback_container_created allowsFallback=\(allowsFallback) inMemory=\(uiTestOptions.isUITesting || !allowsFallback)")
                } catch {
                    VoiceTodoLog.app.critical("app.storage.fallback_container_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                    fatalError("Failed to create even in-memory ModelContainer: \(error)")
                }
            }
        }
        modelContainer = container
        startupStorageError = storageError

        let store = TodoStore(modelContext: container.mainContext)

        if uiTestOptions.resetUserData {
            do {
                try store.resetForUITests()
            } catch {
                VoiceTodoLog.app.error("app.ui_test.reset_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        if !uiTestOptions.presetTodos.isEmpty {
            do {
                try store.seedForUITests(uiTestOptions.presetTodos)
            } catch {
                VoiceTodoLog.app.error("app.ui_test.seed_failed count=\(uiTestOptions.presetTodos.count) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        // 复盘截图种子(v6):历史会话 + 上次置顶(--preset-review-data)。
        // 解码失败与 todos-data 同口径 fatalError——schema 漂移不允许静默空历史。
        if uiTestOptions.isUITesting, let seedError = uiTestOptions.presetReviewDataDecodeError {
            VoiceTodoLog.app.critical("app.ui_test.preset_review_decode_failed error=\(VoiceTodoLog.errorSummary(seedError), privacy: .public)")
            fatalError("Invalid UI test preset review data: \(seedError)")
        }
        if let reviewSeed = uiTestOptions.presetReviewData {
            // 先清空再播种:App Group UserDefaults 不随 --reset-user-data 清,
            // 不清空会跨启动累积(重复会话 + 数据串语言)。
            ReviewSessionStore.shared.resetForUITests()
            reviewSeed.sessions.forEach { ReviewSessionStore.shared.append($0) }
            ReviewPinningStore.shared.setPinned(Set(reviewSeed.pinnedIDs))
        }

        // 初始化依赖
        let entitlementManager = EntitlementManager()
        let quotaUsage = QuotaUsage()
        let voiceInput: any VoiceInputProtocol = uiTestOptions.isUITesting ? UITestVoiceInputManager(options: uiTestOptions) : VoiceInputManager()
        let extractor: any TodoExtractorProtocol
        // 拆小 sheet 的 AI 候选源(2026-08-23 拆小改版):生产环境与 extractor 同一个
        // TodoExtractorService 实例(三协议);UI 测试不注入 → sheet 手写降级。
        // reviewNoteAnalyzer(笔记语义对照)同源同实例。
        let reviewSplitter: (any TodoSplitterProtocol)?
        let reviewNoteAnalyzer: (any ReviewNoteAnalyzerProtocol)?
        let reviewDeepReader: (any DeepReadObservationProtocol)?
        if uiTestOptions.isUITesting {
            extractor = UITestTodoExtractor(options: uiTestOptions)
            reviewSplitter = nil
            reviewNoteAnalyzer = nil
            // UI 测试不注入深读:第 3 步无 AI 观察卡(确定性渲染,不依赖网络)。
            reviewDeepReader = nil
        } else {
            // NetworkClient 注入订阅 JWS provider 与额度模型（构造器注入，保持依赖反转）
            let networkClient = NetworkClient(
                subscriptionJWSProvider: entitlementManager.jwsProvider,
                quotaProvider: quotaUsage
            )
            let extractorService = TodoExtractorService(networkClient: networkClient)
            extractor = extractorService
            reviewSplitter = extractorService
            reviewNoteAnalyzer = extractorService
            // 深读观察(v5 T5)同源同实例(四协议)。
            reviewDeepReader = extractorService
        }

        // 独立持有 Store（同时共享给 Coordinator 和 HomeView）
        _todoStore = StateObject(wrappedValue: store)
        _entitlementManager = StateObject(wrappedValue: entitlementManager)
        _quotaUsage = StateObject(wrappedValue: quotaUsage)

        // 初始化 Coordinator
        let coordinator = AppCoordinator(
            voiceInput: voiceInput,
            extractor: extractor,
            store: store,
            entitlement: entitlementManager,
            quotaUsage: quotaUsage,
            reviewSplitter: reviewSplitter,
            reviewNoteAnalyzer: reviewNoteAnalyzer,
            reviewDeepReader: reviewDeepReader
        )
        _coordinator = StateObject(wrappedValue: coordinator)

        // 本地通知：调度器 + 对账同步。UI 测试用 no-op，避免弹权限/排程干扰测试。
        let notificationScheduler: NotificationScheduling
        if uiTestOptions.isUITesting {
            notificationScheduler = NoopNotificationScheduler()
        } else {
            let local = LocalNotificationScheduler()
            local.onOpenTodo = { [weak coordinator] todoID in
                Task { @MainActor in coordinator?.deepLinkTodoId = todoID }
            }
            local.onOpenReview = { [weak coordinator] in
                Task { @MainActor in coordinator?.showReviewFromNotification = true }
            }
            // 尽早设 delegate，以便前台展示 banner、并捕获从通知冷启动的点击。
            UNUserNotificationCenter.current().delegate = local
            notificationScheduler = local
        }
        _notificationSync = StateObject(wrappedValue: TodoNotificationSync(store: store, scheduler: notificationScheduler))

        // 聚焦索引 + Siri 短语参数(「完成 ${todo}」的取值)同步。UI 测试用 no-op,不碰系统索引。
        let todoIndexer: TodoEntityIndexing
        if uiTestOptions.isUITesting {
            todoIndexer = NoopTodoIndexer()
        } else {
            todoIndexer = SpotlightTodoIndexer()
        }
        TodoSystemIndex.indexer = todoIndexer
        // 在 autoclosure 外构造:保证启动即订阅(body 里不读这个对象)。
        let systemIndexSync = TodoSystemIndexSync(store: store, indexer: todoIndexer)
        _systemIndexSync = StateObject(wrappedValue: systemIndexSync)

        // BGTask 必须在 App 启动早期同步注册（before scene starts）
        TelemetryUploader.shared.registerBackgroundTask()
        TelemetryUploader.shared.scheduleNextRun()
        // MetricKit 崩溃/卡顿诊断:越早注册越好,崩溃 payload 在下次启动交付
        CrashDiagnosticsSubscriber.shared.start()
        VoiceTodoLog.app.info("app.init.finished durationMS=\(VoiceTodoLog.durationMS(since: appStart)) storageError=\(storageError != nil)")
        // app_launch 遥测：coldLaunch 区分靠 scenePhase（此处视为冷启动，热启动不重新 init）
        Telemetry.record(.appLaunch(coldLaunch: true, hasCompletedOnboarding: hasCompletedOnboarding))
    }

    // MARK: - Body

    var body: some Scene {
        WindowGroup {
            mainView
                .environmentObject(coordinator)
                .environmentObject(permissionManager)
                .environmentObject(entitlementManager)
                .environmentObject(quotaUsage)
                .sheet(isPresented: $coordinator.showPaywall, onDismiss: {
                    // sheet 收起后的成功判定/toast/继续原操作都收口在 coordinator:
                    // toast 挂在主视图上,此时 sheet 已收起不会被盖住(任务书条目 1.5)。
                    coordinator.handlePaywallDismissed()
                }) {
                    PaywallView()
                        .environmentObject(entitlementManager)
                        .environmentObject(quotaUsage)
                }
                // AI 处理同意披露卡(运行时 gate 的 sheet 形态)。onDismiss 是
                // 「系统方式收起(下拉)」的兜底出口:按钮路径已在
                // handleAIConsentDismissed 内 resume 挂起方,这里幂等再入只是保险。
                // 卡片构造收口在 `AIConsentSheet`(复盘 cover/拆小 sheet 内还有
                // 镜像挂载,见其注释)。
                .sheet(isPresented: $coordinator.showAIConsent, onDismiss: {
                    coordinator.handleAIConsentDismissed(granted: false)
                }) {
                    AIConsentSheet()
                        .environmentObject(coordinator)
                }
                .toast(
                    message: coordinator.toastMessage,
                    style: coordinator.toastStyle,
                    isPresented: $coordinator.showToast,
                    actionTitle: coordinator.toastActionTitle,
                    action: coordinator.toastAction
                )
                .onAppear {
                    handleAppLaunch()
                }
                .onChange(of: scenePhase) { oldPhase, newPhase in
                    handleScenePhaseChange(newPhase)
                }
                // 新订阅凭证(重新购买/恢复/续订)出现时清掉针对旧凭证的「被拒」判定。
                .onChange(of: entitlementManager.jwsString) { _, newJWS in
                    if newJWS != nil { quotaUsage.clearSubscriptionRejection() }
                }
                // ✅ 处理 URL Scheme（自建快捷指令 voicetodo://record、Widget 深链等）
                .onOpenURL { url in
                    handleOpenURL(url)
                }
                // ✅ StartRecordingIntent（Action Button）投递的录音请求。
                // 冷启动下 perform 可能早于 onAppear，故 onAppear 也消费一次（见 handleAppLaunch）。
                .onChange(of: actionButtonSignal.recordingRequestToken) { _, _ in
                    consumePendingRecordingRequest()
                }
                // ✅ OpenTodoIntent 投递的「打开某条待办」请求(冷启动同样由 onAppear 补消费)。
                .onChange(of: navigationSignal.requestToken) { _, _ in
                    consumePendingNavigation()
                }
                .sheet(isPresented: $showOnboarding) {
                    OnboardingView(
                        permissionManager: permissionManager,
                        hasCompletedOnboarding: $hasCompletedOnboarding
                    )
                        // sheet 不自动继承父视图的 environmentObject,显式注入 —— 与 PaywallView sheet 一致。
                        .environmentObject(entitlementManager)
                        .environmentObject(quotaUsage)
                        .interactiveDismissDisabled()
                }
                // 引导完成后关闭 sheet。Pro 付费墙已内嵌在 onboarding 第三屏,无需跨 modal 延迟弹 paywall。
                .onChange(of: hasCompletedOnboarding) { _, completed in
                    guard completed else { return }
                    showOnboarding = false
                }
        }
        .modelContainer(modelContainer)
    }

    // MARK: - Main View

    @ViewBuilder
    private var mainView: some View {
        if let startupStorageError {
            StartupStorageErrorView(message: startupStorageError)
                .accessibilityIdentifier("StartupStorageErrorView")
        } else if hasCompletedOnboarding {
            // 已完成引导，显示主界面
            // Intent (Spotlight/Action Button) 录音信号由 HomeView 自己消费
            // (coordinator.pendingIntentRecordingLaunch),展开 BottomInputPanel 后再调
            // coordinator.handleActionButtonLaunch —— 不再走 @State 中转。
            HomeView(store: todoStore, reviewStore: todoStore)
                // identifier 挂在本身不是 a11y 元素的容器上时,会下发覆盖所有子元素的 identifier
                // (首页子元素在 a11y 树里全变成 HomeRootView,UI 测试只能按坐标 / label 绕路)。
                // 先 .contain 让它自成 a11y 容器,identifier 只落在容器自己身上,子元素保留各自的。
                // 首页其余容器同理,见 docs/home-a11y-identifier-results.md。
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("HomeRootView")
        } else {
            // 未完成引导，显示占位（引导会通过 sheet 显示）
            Color.clear
                .accessibilityIdentifier("HomeView")
                .onAppear {
                    showOnboarding = true
                }
        }
    }

    // MARK: - Lifecycle Handling

    /// 处理 App 启动
    private func handleAppLaunch() {
        // Action Button 冷启动场景通过 .onOpenURL 检测
        // 此处仅处理需要启动时执行的逻辑
        VoiceTodoLog.app.info("app.launch hasCompletedOnboarding=\(hasCompletedOnboarding) startupStorageError=\(startupStorageError != nil)")
        guard startupStorageError == nil else { return }
        // 「到点提醒」总开关镜像灌入 App Group(兜住镜像机制上线前已拨 OFF 的老用户;
        // 每次启动同步,standard 是唯一事实源)。
        AppGroupConfig.syncNotificationsEnabledMirrorFromStandard()
        notificationSync.reconcileNow()
        Task { await entitlementManager.refresh() }
        Task { await ReviewNotificationScheduler.scheduleWeekly() }
        // 冷启动：StartRecordingIntent.perform 可能已在视图就绪前跑完，这里补消费。
        consumePendingRecordingRequest()
        // 同理:OpenTodoIntent.perform 可能早于视图就绪。
        consumePendingNavigation()
    }

    /// 消费 Action Button 投递的录音请求。
    /// 水位由 `ActionButtonLaunchSignal` 维护，onAppear 与 onChange 双路调用不会重复起录音。
    private func consumePendingRecordingRequest() {
        guard actionButtonSignal.consumePendingRecordingRequest() else { return }
        handleActionButtonLaunch()
    }

    /// 消费「打开待办」请求:交给与通知点击 / `voicetodo://todo/<id>` 深链相同的入口
    /// (`coordinator.deepLinkTodoId`,HomeView 负责查库并打开详情)。
    private func consumePendingNavigation() {
        guard let todoID = navigationSignal.consumePendingTodoID() else { return }
        guard startupStorageError == nil else {
            VoiceTodoLog.app.warning("app.intent_open.ignored reason=startup_storage_error")
            return
        }
        VoiceTodoLog.app.info("app.intent_open.todo todoID=\(todoID.uuidString, privacy: .public)")
        coordinator.deepLinkTodoId = todoID
    }

    /// 处理场景状态变化
    private func handleScenePhaseChange(_ phase: ScenePhase) {
        VoiceTodoLog.app.info("app.scene_phase.changed phase=\(String(describing: phase), privacy: .public) startupStorageError=\(startupStorageError != nil)")
        switch phase {
        case .active:
            guard startupStorageError == nil else { return }
            // App 进入前台，同步 Widget Extension 可能做的修改（如打勾完成）
            // force: false 让 refreshIfStale 的版本号门闩生效(Widget/AppIntent 写回会调
            // markExternalDataChanged 推进版本号)。force: true 会让每次回前台都全表 fetch,
            // 与 refreshTodos 窗口化冲突。详见 docs/completed-todos-performance.md Step 2。
            refreshStoreIfNeededFromExternalChanges(force: false)
            // 回前台补账本地通知（清过期、权限刚授予后补排、外部改动同步）
            notificationSync.reconcileNow()
            NetworkMonitor.shared.restartIfNeeded()
            // 回前台重读订阅权益:过期(沙盒加速/真实到期)后 isPro 若停留在 stale-true,
            // 二次购买成功时无 false→true 跳变,paywall 收起会漏。只读 currentEntitlements
            // (本地毫秒级),不调 refresh() 避免每次回前台都打 StoreKit 商品接口。
            Task { await entitlementManager.refreshEntitlements() }
            Task {
                await coordinator.handleAppForeground()
            }
        case .inactive:
            break
        case .background:
            // 录音进行中不取消(锁屏录音+Live Activity 是审核备注承诺行为),
            // 见 AppCoordinator.handleScenePhaseBackground 文档注释
            coordinator.handleScenePhaseBackground()
            // 冲掉去抖窗口内 pending 的 widget reload，防止进程挂起吞请求
            WidgetReloadCoalescer.flushPendingReloads()
            // 调度遥测批量上报（系统会在「充电 + 网络」满足时触发）
            TelemetryUploader.shared.scheduleNextRun()
            // M1(2026-11-26,行为漏斗规格事实核查 §6 步 0):进后台立刻补一次上报。
            // BGProcessingTask 只在充电+联网时触发,当场卸载的用户队列随 App 消失,
            // cohort 系统性偏活跃人群;这里用 beginBackgroundTask 的 ~30s 额度兜底
            // (分批发送、未发送事件始终留在持久层,详见 TelemetryUploader 注释)。
            TelemetryUploader.shared.uploadFromAppBackground()
        @unknown default:
            break
        }
    }

    private func refreshStoreIfNeededFromExternalChanges(force: Bool = false) {
        // P6: 失效逻辑统一收口到 TodoStore.refreshIfStale，App 仅触发
        todoStore.refreshIfStale(force: force)
    }

    // MARK: - URL Scheme Handling

    /// 处理 URL 打开（Action Button、Widget 深链等）
    private func handleOpenURL(_ url: URL) {
        VoiceTodoLog.app.info("app.open_url received scheme=\(url.scheme ?? "nil", privacy: .public) host=\(url.host ?? "nil", privacy: .public) path=\(url.path, privacy: .public)")
        guard startupStorageError == nil else {
            VoiceTodoLog.app.warning("app.open_url.ignored reason=startup_storage_error")
            return
        }
        guard url.scheme?.caseInsensitiveCompare("voicetodo") == .orderedSame else {
            VoiceTodoLog.app.warning("app.open_url.ignored reason=unsupported_scheme scheme=\(url.scheme ?? "nil", privacy: .public)")
            return
        }

        switch url.host?.lowercased() {
        case "record":
            VoiceTodoLog.app.info("app.open_url.record")
            handleActionButtonLaunch()
        case "todo":
            if let todoId = VoiceTodoDeepLink.parseTodoUUID(from: url) {
                coordinator.deepLinkTodoId = todoId
                VoiceTodoLog.app.info("app.open_url.todo todoID=\(todoId.uuidString, privacy: .public)")
            } else {
                VoiceTodoLog.app.warning("app.open_url.todo_invalid path=\(url.path, privacy: .public)")
            }
        case "home":
            // Siri 结果卡片跳转回 App 主页，数据同步由 scenePhase .active 处理
            VoiceTodoLog.app.info("app.open_url.home")
            break
        default:
            VoiceTodoLog.app.warning("app.open_url.ignored reason=unknown_host host=\(url.host ?? "nil", privacy: .public)")
            break
        }
    }

    // MARK: - Action Button Handling

    /// 处理 Action Button 启动
    private func handleActionButtonLaunch() {
        guard startupStorageError == nil else {
            VoiceTodoLog.app.warning("app.action_button.ignored reason=startup_storage_error")
            return
        }

        // 确保已完成引导
        guard hasCompletedOnboarding else {
            VoiceTodoLog.app.warning("app.action_button.ignored reason=onboarding_incomplete")
            coordinator.showToast(message: ErrorMessages.finishOnboardingFirst, style: .info)
            return
        }

        Task {
            let readiness = await permissionManager.ensureVoicePermissionsBeforeRecording()
            guard readiness == .granted else {
                VoiceTodoLog.app.warning("app.action_button.permission_blocked readiness=\(String(describing: readiness), privacy: .public)")
                coordinator.showVoicePermissionRequiredToast()
                return
            }

            // 通知 HomeView 展开 BottomInputPanel,展开完成后由 HomeView 调
            // coordinator.handleActionButtonLaunch 启动录音。
            // 用 DispatchQueue 延迟一帧,确保 HomeView 的 .onChange 已注册(冷启动场景)。
            DispatchQueue.main.async {
                VoiceTodoLog.app.info("app.action_button.ready_to_start")
                coordinator.pendingIntentRecordingLaunch = true
            }
        }
    }
}

enum ModelContainerStartupPolicy {
    static func allowsLocalFallback(
        isUITesting: Bool,
        attemptedSharedContainer: Bool,
        sharedContainerAvailable: Bool,
        isDebugBuild: Bool = defaultIsDebugBuild
    ) -> Bool {
        isUITesting || (!attemptedSharedContainer && !sharedContainerAvailable && isDebugBuild)
    }

    static func shouldBlockForMissingSharedContainer(
        isUITesting: Bool,
        sharedContainerAvailable: Bool,
        isDebugBuild: Bool = defaultIsDebugBuild
    ) -> Bool {
        !isUITesting && !sharedContainerAvailable && !isDebugBuild
    }

    static var defaultIsDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

private struct StartupStorageErrorView: View {
    let message: String

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 40, weight: .semibold))
                .foregroundColor(WarmTheme.warning)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(String(localized: "startup.storage_error.title"))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundColor(WarmTheme.textPrimary)
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.system(size: 15, weight: .regular, design: .rounded))
                    .foregroundColor(WarmTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WarmTheme.background.ignoresSafeArea())
    }
}

// MARK: - Deep Link Parsing

private enum VoiceTodoDeepLink {
    /// Resolves UUID from `voicetodo://todo/<uuid>` and tolerant variants (slashes, query `id=`).
    static func parseTodoUUID(from url: URL) -> UUID? {
        let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmedPath.isEmpty {
            if let id = UUID(uuidString: trimmedPath) { return id }
            for segment in trimmedPath.split(separator: "/") {
                if let id = UUID(uuidString: String(segment)) { return id }
            }
        }
        for component in url.pathComponents where component != "/" {
            if let id = UUID(uuidString: component) { return id }
        }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            for item in items where item.name.caseInsensitiveCompare("id") == .orderedSame {
                if let value = item.value, let id = UUID(uuidString: value) { return id }
            }
        }
        return nil
    }
}
