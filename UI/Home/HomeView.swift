import SwiftUI
import UIKit

private enum HomeKeyboardAnimation {
    /// 当通知 userInfo 缺失 duration 时的兜底值（iOS 默认键盘动画 0.25s）。
    static let fallbackDuration: TimeInterval = 0.25
    /// duration clamp 下限。硬件键盘场景可能给 0.0，SwiftUI 不接受 0 时长的 easeInOut。
    static let minDuration: TimeInterval = 0.05
}

@MainActor
/// 月历 occurrence 缓存的刷新键：当月锚点 / 当前 todos / occurrence 完成修订号任一变化即重算。
/// 用于 `.task(id:)` —— 规律任务 occurrence 完成切换不改 `store.todos`，必须靠 revision 触发刷新。
///
/// 性能取舍：用 `[TodoItemData]` 全数组做 Hashable，500 todos × ~20 字段 = μs 级比较，
/// 远小于 SwiftData fetch + 规则展开的耗时（后者才是 CLAUDE.md 性能表里的瓶颈）。
/// 派生 token（count + lastMutatedId）会漏掉对单条 todo 字段编辑的感知，不正确；
/// 用 `TodoStore.dataRevision` 全局自增能省掉这层比较，但需要 TodoStore 在所有写操作处 bump，
/// 工作量大且容易漏。当前方案是正确性优先。

private struct HomeViewActions<Store: HomeTodoStore> {
    let store: Store
    let coordinator: AppCoordinator
    let setProcessing: (Bool) -> Void
    let selectTodo: (TodoItemData) -> Void
    /// 通知视图：规律任务 occurrence 完成状态已写入（store.todos 不会变化），需要刷新月历缓存。
    let markCalendarDataChanged: () -> Void
    /// 完成正反馈分发(docs/todo-completion-feedback.md §2/§8):
    /// 落库成功后由 Actions 回调视图层——触感/爆花/清空检测都在视图层统筹。
    /// 参数:todo id(爆花锚点查表用)、勾选前是否已完成(定向)、当条分类(爆花配色)。
    let handleToggleFeedback: (_ todoID: UUID, _ wasCompleted: Bool, _ category: TodoCategory?) -> Void

    func cancelExtraction() {
        coordinator.cancelExtraction()
        updateProcessing(false)
    }

    /// 启动 deeplink 重试任务并返回 Task 句柄。
    /// 与 submitManualInput 同样需要调用方持有，视图销毁时 cancel。
    @discardableResult
    func navigateToDeepLinkedTodo(id: UUID) -> Task<Void, Never> {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项(Deep Link 可能指向任意 todo)
        if let todo = store.findTodo(by: id) {
            selectTodo(todo)
            coordinator.deepLinkTodoId = nil
            return Task { } // 同步命中，返回已完成 Task 保持签名一致
        }

        return Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, coordinator.deepLinkTodoId == id else { return }
            // 工作集窗口化后用 findTodo 查库,以命中窗口外的项(Deep Link 可能指向任意 todo)
            if let todo = store.findTodo(by: id) {
                selectTodo(todo)
            }
            coordinator.deepLinkTodoId = nil
        }
    }

    /// 启动「延时盖 overlay → 处理 → 关 overlay」任务并返回 Task 句柄，
    /// 由调用方持有以便在视图销毁时 cancel（防止访问已销毁的 @State）。
    @discardableResult
    func submitManualInput(_ text: String) -> Task<Void, Never> {
        return Task { @MainActor in
            print("🔍 [DIAG] home.manual_input.task_start text='\(text)'")
            // 等输入面板滑出动画结束（springSmooth ≈ 350ms）再盖 processing overlay，
            // 否则两层 overlay 同时淡入会撕裂。给 400ms 留余量。
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else {
                print("🔍 [DIAG] home.manual_input.task_cancelled reason=cancelled_during_sleep")
                return
            }
            print("🔍 [DIAG] home.manual_input.task_post_sleep calling_processManualInput")
            updateProcessing(true)
            await coordinator.processManualInput(text)
            // 处理期间用户可能退出 HomeView，再次校验避免访问已销毁状态。
            guard !Task.isCancelled else {
                print("🔍 [DIAG] home.manual_input.task_cancelled reason=cancelled_during_process")
                return
            }
            updateProcessing(false)
            print("🔍 [DIAG] home.manual_input.task_done")
        }
    }

    func toggleTodo(_ id: UUID) {
        // 方向先取:勾选前状态决定反馈档位(完成 = light 触感 + 爆花;取消 = 轻 selection)。
        let wasCompleted = store.findTodo(by: id)?.isCompleted ?? false
        var toggled = false
        withAnimation(WarmAnimation.springSmooth) {
            do {
                try store.toggleComplete(id)
                WidgetReloadCoalescer.scheduleReload()
                VoiceTodoLog.store.info("ui.home.toggle.success id=\(id.uuidString, privacy: .public)")
                toggled = true
            } catch {
                VoiceTodoLog.store.error("ui.home.toggle.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                coordinator.showToast(
                    message: ErrorMessages.storageError,
                    style: .warning
                )
            }
        }
        // 落库失败不给反馈(错误已由 toast 呈现)。
        guard toggled else { return }
        handleToggleFeedback(id, wasCompleted, store.findTodo(by: id)?.category)
    }

    func toggleOccurrence(_ occurrence: TodoOccurrenceData) {
        let wasCompleted = occurrence.isCompleted
        var toggled = false
        withAnimation(WarmAnimation.springSmooth) {
            do {
                try store.toggleOccurrenceComplete(occurrence.todo.id, on: occurrence.occurrenceDate)
                WidgetReloadCoalescer.scheduleReload()
                markCalendarDataChanged()
                VoiceTodoLog.store.info("ui.home.toggle_occurrence.success id=\(occurrence.todo.id.uuidString, privacy: .public) date=\(occurrence.occurrenceDate.ISO8601Format(), privacy: .public)")
                toggled = true
            } catch {
                VoiceTodoLog.store.error("ui.home.toggle_occurrence.failed id=\(occurrence.todo.id.uuidString, privacy: .public) date=\(occurrence.occurrenceDate.ISO8601Format(), privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                coordinator.showToast(
                    message: ErrorMessages.storageError,
                    style: .warning
                )
            }
        }
        guard toggled else { return }
        handleToggleFeedback(occurrence.todo.id, wasCompleted, occurrence.todo.category)
    }

    func deleteTodo(_ id: UUID) {
        withAnimation(WarmAnimation.springSmooth) {
            do {
                try coordinator.deleteTodo(id)
                VoiceTodoLog.store.info("ui.home.delete.success id=\(id.uuidString, privacy: .public)")
            } catch {
                VoiceTodoLog.store.error("ui.home.delete.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                coordinator.showToast(
                    message: ErrorMessages.storageError,
                    style: .warning
                )
            }
        }
    }

    /// 拖拽排序回调（「稍后」section 长按拖动后触发）。
    /// 走 coordinator.reorderTodos 做 store 层局部重排 + widget reload。
    func reorderTodos(_ ids: [UUID]) {
        do {
            try withAnimation(WarmAnimation.springSmooth) {
                try coordinator.reorderTodos(ids: ids)
                VoiceTodoLog.store.info("ui.home.reorder.success count=\(ids.count, privacy: .public)")
            }
        } catch {
            VoiceTodoLog.store.error("ui.home.reorder.failed count=\(ids.count, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(
                message: ErrorMessages.storageError,
                style: .warning
            )
        }
    }

    private func updateProcessing(_ isProcessing: Bool) {
        withAnimation(.easeInOut(duration: 0.3)) {
            setProcessing(isProcessing)
        }
    }
}


struct HomeView<Store: HomeTodoStore>: View {
    @ObservedObject var store: Store
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var permissionManager: PermissionManager
    /// 动态效果减弱开关。沿用 OnboardingView 的处理:动画用 motionAnim() 包一层,
    /// 开启时返回 nil 让 SwiftUI 直接跳终值,不播。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 退后台监听:hint trigger task 在非 active 时必须取消,避免 `Task.sleep` 在后台仍计时
    /// 导致回前台时 hint 已落盘却未展示。
    @Environment(\.scenePhase) private var scenePhase
    @State private var isProcessing = false
    @State private var showSettingsSheet = false
    /// 从日历导入事件(场景 3)。由 HomeSettingsSheet 的「从日历导入」按钮触发。
    /// reader 未注入(测试场景)时 calendarImportSheet 返回 EmptyView,不会真正弹出内容。
    @State private var showCalendarImport = false
    /// 用户在 onboarding 跳过权限后,首次按下录音时弹出的二次引导 sheet。
    /// 仅在 `permissionManager.hasSkippedInOnboarding == true` 且权限未拿到时触发。
    @State private var showVoicePermissionReprompt = false
    // 底部 Tab + FAB + 输入面板状态
    @State private var selectedBottomTab: BottomTab = .today
    @State private var showInputPanel = false
    @State private var isKeyboardMode = false
    /// 键盘模式是否由录音失败 fallback 触发（区别于未来可能的手动切换入口）。
    /// true 时 BottomInputPanelView 显示警告 banner + 「重新尝试语音」按钮。
    @State private var isFallbackMode = false
    @State private var panelInputText = ""
    /// 键盘当前高度（监听 UIResponder.keyboardWillShow/Hide 通知）。
    /// 用于把 BottomInputPanelView 整体上推到键盘之上——否则 .overlay(alignment: .bottom)
    /// 的内容会被键盘挡住（提交按钮看不到）。
    ///
    /// 残留兜底：`.onReceive` 订阅挂在 `inputPanelOverlay` 的 ZStack 上，当
    /// `showInputPanel=false` 时整个 overlay 会被移除，可能错过 `keyboardWillHide` 通知
    /// 导致 `keyboardHeight` 残留非零。body 末尾的 `onChange(of: showInputPanel)` 在面板
    /// 关闭时显式归零兜底，避免新增 close 路径漏改。
    @State private var keyboardHeight: CGFloat = 0
    /// 底部 safe area inset（home indicator 高度），由 `BottomSafeAreaReader` 同步过来。
    /// 用于 `inputPanelOverlay` 在键盘未弹起时给面板补 padding 避开 home indicator。
    /// 用 @State 让 SwiftUI 把 inset 作为视图依赖：横竖屏切换 / 分屏改变时自动 invalidate body。
    @State private var bottomSafeAreaInset: CGFloat = 0
    /// 两阶段关闭的过渡标志：键盘模式下第一次点遮罩只收键盘后置 true，
    /// 让第二次点无脑走 closeInputPanel 而不再依赖 keyboardHeight 是否归零。
    /// 解决两个竞态：
    ///   (1) dismissKeyboard 是 no-op（first responder 不是 FocusableUITextView）→
    ///       keyboardWillHide 不触发 → keyboardHeight 卡在 >0 → 用户永远进不了第二阶段
    ///   (2) 用户快速连点：keyboardWillHide 异步派发尚未把 keyboardHeight 改 0 时，
    ///       第二次点又被判定为「键盘弹起」再次 dismissKeyboard
    /// 重置时机：closeInputPanel 后 scheduleDeferredPanelStateReset 一并清，与
    /// panelInputText 同生命周期；openVoiceInputPanel / switchInputPanelMode 也复位。
    @State private var keyboardDismissStageTriggered: Bool = false
    /// dismissKeyboard 后的兜底 timer：若 N 毫秒后 keyboardHeight 仍 > 0，
    /// 说明 resignFirstResponder 没有真正触发 keyboardWillHide（no-op 场景），
    /// 此时把 keyboardDismissStageTriggered 强制设 true，让下一次 tap 直接 closeInputPanel。
    @State private var keyboardDismissFallbackTask: Task<Void, Never>?
    /// 输入面板会话 epoch：每次 openVoiceInputPanel 自增。所有键盘异步比对路径
    /// （scheduleKeyboardDismissFallback）快照时记录 epoch，比对时校验 epoch 未变，
    /// 彻底消除"会话切换恰好 keyboardHeight 相同"的 TOCTOU 假阳性。
    @State private var panelSessionEpoch: Int = 0
    @State private var inputPanelPermissionTask: Task<Void, Never>?
    @State private var inputPanelResetTask: Task<Void, Never>?
    /// 「录音模式发送」触发的 stop-and-process 任务。视图销毁时一并 cancel。
    @State private var stopAndProcessTask: Task<Void, Never>?
    /// 「键盘模式发送」触发的延时处理任务。与 stopAndProcessTask 同样需要在
    /// 视图销毁时 cancel，否则会在 await 后访问已销毁的 @State/coordinator。
    @State private var manualInputTask: Task<Void, Never>?
    /// Deeplink 重试任务（todos 尚未加载时延后重试）。同样需要 onDisappear cancel。
    @State private var deepLinkTask: Task<Void, Never>?
    /// Intent (Spotlight/Action Button) 触发录音时的 panel 展开 → 录音启动任务。
    /// 与 inputPanelPermissionTask 等同,需在视图销毁时 cancel,否则 450ms 后会在
    /// view 已销毁的前提下继续调 coordinator.handleActionButtonLaunch 启动静默录音。
    @State private var intentRecordingLaunchTask: Task<Void, Never>?
    /// 口径：选中日的**自然日 0 点**（月网格 / dayKey / visibleDays 的共同坐标系）。
    /// 初值用"语义今天"——晚睡用户凌晨打开 App，`startOfUserDay` 会先把 `Date()` 折算到
    /// 前一用户日（如 03:00 起），再取它的自然日 0 点，于是选中"昨天"——符合 DayClock 心智。
    /// `startHour = 0` 时 `startOfUserDay` 走 startOfDay 快路径，整表达式等价于 `Date()` 的自然日 0 点。
    @State private var selectedDate = Calendar.current.startOfDay(for: DayClock.startOfUserDay(for: Date()))
    @State private var visibleMonthAnchor = Calendar.current.startOfDay(for: Date())
    @State private var hasStartedEntranceAnimation = false
    /// 月历 occurrence 缓存：由后台 `queryActor` 异步加载，主线程不再做 SwiftData fetch/展开。
    /// `.task(id:)` 在 visibleMonthAnchor / store.todos / occurrenceRevision 变化时刷新。
    @State private var monthOccurrences: [String: [TodoOccurrenceData]] = [:]
    /// 已完成的无安排任务,按用户日 dayKey 分桶。两个消费方(同一份数据,同口径):
    /// 底部「已完成」分区查表(HomeCalendarState.completedUnscheduledTodos)+
    /// 月历格子完成态注入(init 内按完成日挂格,2026-10-16 起)。
    /// 由 `.task(id:)` 跟 `groupedCalendarOccurrences` 一起加载,覆盖整月范围(两端放宽 1 天,
    /// 防 `VoiceTodoDayStartHour > 0` 时边界天漏掉)。详见 docs/completed-todos-performance.md Step 3c。
    @State private var completedUnscheduledByDay: [String: [TodoItemData]] = [:]
    /// 月历两份缓存(`monthOccurrences` / `completedUnscheduledByDay`)是否处于「重查进行中」的过期态。
    /// `.task(id:)` 重启时置 true,新数据落地置 false。过期期间:
    /// - **列表继续用旧缓存渲染,不清空**。清空会让 Today/已完成分区瞬间塌缩,UICollectionView
    ///   把滚动偏移钳回 0 —— 条目多时表现为「勾完一条,列表滚回最上面」(2026-09-07 用户反馈)。
    /// - 统计读数(`selectedDayStats()`)见此标志走 store.todos 兜底,不吃旧值(保住 3280621
    ///   修的「删除当天唯一一条 todo,进度条卡 0/1」问题——那是当初清空缓存的动机,改由标志承担)。
    @State private var calendarCacheStale = false
    @State private var calendarLoadState: HomeCalendarLoadState = .loading
    /// 「稍后」里正在拆小的那一件。
    @State private var laterStepSession = LaterStepSession()
    /// 规律任务 occurrence 完成切换不会改 `store.todos`（完成记录在独立表），用此 revision 强制刷新。
    @State private var occurrenceRevision = 0
    @AppStorage(CalendarWriteMode.storageKey) private var calendarWriteModeRaw = CalendarWriteMode.appOnly.rawValue
    /// 「首次确认带日期待办后的一次性日历同步询问」是否已弹过(弹过一次永不复弹,
    /// 含下滑关闭;真正的开关在设置页)。触发与条件见 `maybePresentCalendarSyncAsk`。
    @AppStorage(CalendarWriteMode.deferredAskShownKey) private var calendarSyncAskShown = false
    /// 一次性日历同步询问 sheet 的 presentation 状态。
    @State private var showCalendarSyncAsk = false
    /// 网格折叠进度(0=展开满屏 6 行, 1=折叠到选中日所在周 1 行 + 任务列表)。
    /// 生命周期:与 HomeView 的 View identity 绑定。HomeView 在 App 级别长期存活,
    /// 切 tab 不会销毁重建 HomeView,因此 collapseProgress 在 tab 切换间自然保留。
    /// 切月 / jumpToToday 不重置:折叠是"视图密度偏好",与"看哪天/哪月"正交。
    @State private var collapseProgress: CGFloat = 0
    /// 手势起始时的 collapseProgress,首次 onChanged 时捕获。
    @State private var gestureAnchorProgress: CGFloat = 0
    /// 是否正在跟手(首次 onChanged=true, onEnded/onCancelled=false)。
    @State private var isCollapseGesturing = false
    /// WeekStripCard 实际渲染高度(由 WeekStripHeightKey 上报)。
    /// 折叠态容器 collapsedHeight 取 max(原固定值, 此值 + top padding),
    /// 确保图例换行(7 种类型全在一周)时卡片不被外层 .clipped() 裁切。
    @State private var weekStripHeight: CGFloat = 0

    // MARK: - 首次下拉展开引导(ExpandMonthHintView)
    /// 持久化"已展示过"——首次见过折叠态后落盘 true,永不重显。
    /// 跟随现有 `@AppStorage("hasCompletedOnboarding")` 模式,不引入新命名空间(项目无此惯例)。
    @AppStorage("hasShownExpandMonthHint") private var hasShownExpandMonthHint = false
    /// 运行时开关:受 `selectedBottomTab == .calendar && collapseProgress > 0.5 && !hasShownExpandMonthHint` 管控。
    @State private var showExpandHint = false
    /// 触发延迟任务:首次进入折叠态后等 0.5s 再显示 hint,让用户先感知"我在折叠态"。
    /// 切 tab / 离开折叠态时必须 cancel,避免 hint 在不该出现的场景迟到。
    @State private var hintTriggerTask: Task<Void, Never>?

    // MARK: - 首次语音试用引导(FirstVoiceTrialHintView)
    /// 持久化状态机:onboarding 结束时 arm,首次语音待办落库(revealConfirmedTodos)终结。
    @AppStorage(FirstVoiceTrial.storageKey)
    private var firstVoiceTrialRaw = FirstVoiceTrial.notArmed.rawValue
    /// 运行时开关:由 evaluateFirstTrialHintTrigger() 按 eligible 条件调度(§3.4d)。
    @State private var showFirstTrialHint = false
    /// 触发延迟任务:挂载/切 tab/关面板后等 0.4s 再显示,可取消——同 hintTriggerTask 模式,
    /// 不用 DispatchQueue.main.asyncAfter(不可取消,会迟到到不该出现的场景)。
    @State private var firstTrialHintTask: Task<Void, Never>?
    /// hint_shown 遥测的会话内去重闸门:触发集有 5 个入口,同一会话会多次展示,
    /// 不去重会让漏斗分母失真(§3.6 口径限制 1)。
    @State private var didRecordHintShownThisSession = false
    /// wow 后置 paywall 的延迟任务:等庆祝 toast 播完再弹(§3.5d,同步弹会盖住 wow)。
    @State private var firstWowPaywallTask: Task<Void, Never>?

    private let waveformHeights: [CGFloat] = [12, 24, 20, 32, 16]
    private let calendar = Calendar.current
    private var isInputEntryBlockedByProcessing: Bool {
        coordinator.isExtracting || isProcessing || coordinator.showConfirmSheet
    }

    private var isInputEntryDisabled: Bool {
        coordinator.isRecording || isInputEntryBlockedByProcessing
    }

    // MARK: - Initialization

    /// 复盘流程的 store 注入(阶段 3)。独立于泛型 `Store`:`HomeView` 的泛型约束
    /// 是 `HomeTodoStore`(preview/UITest 用 MockStore),而五步流程还需要
    /// `InsightContextReading` / `TodoSplitting`——把这两个要求并进泛型约束会迫使
    /// MockStore 补齐洞察查询实现。真实 App 传入 `TodoStore`(VoiceTodoApp),
    /// preview/UITest 不传(入口卡隐藏),保持 MockStore 零改动。
    private let reviewStore: (any ReviewFlowStore)?

    init(store: Store, reviewStore: (any ReviewFlowStore)? = nil) {
        self.store = store
        self.reviewStore = reviewStore
    }

    @State private var selectedTodo: TodoItemData?
    /// 月历事件条长按「选日期…」选中的任务(2026-12)。非 nil 时弹选日期 sheet,dismiss 自动置 nil。
    @State private var datePickingTodo: TodoItemData?
    /// 今日页过期横幅点开时的任务快照(2026-12)。非 nil 时弹逐张处理 sheet;快照在点开那一刻取,
    /// 处理过程中卡堆不随写库回流(与复盘卡堆同理)。
    @State private var overdueCatchUpTodos: [TodoItemData]?
    /// 「长按任务可以改期」一次性提示是否已出过(2026-12)。出过一次就永不再出。
    @AppStorage("hasShownMonthBarLongPressHint") private var monthBarLongPressHintShown = false
    /// 便利贴哪天收起的(点过 × 或移动过),"2026-12-31";空串 = 没有。只管当天,第二天自动再出现。
    @AppStorage(OverdueNoteView.hiddenDayKey) private var overdueNoteHiddenDay = ""
    /// 点开便利贴那一刻的任务快照。非 nil 时弹出清单。
    @State private var overduePick: OverduePick?
    /// 清单里点了移动的任务。等清单收起后再写库,提示才不会被清单挡住。
    @State private var overduePickedIDs: [UUID] = []
    /// 「没能识别」卡片「编辑原文」的编辑中条目。非 nil 时挂编辑 sheet
    /// (`.sheet(item:)` 与 selectedTodo 的 fullScreenCover 同模式,dismiss 自动置 nil)。
    @State private var editingUnparsedTodo: TodoItemData?
    /// 统计 pill 点击进入 ReviewView(原 NavigationLink push,移除 NavigationStack 后改 sheet)。
    @State private var showReviewFromStats = false

    // MARK: 完成正反馈状态(docs/todo-completion-feedback.md 分级制)
    // Reduce Motion(:177 已有 reduceMotion 环境量):爆花/彩带降级,触感不降级
    // (§9——系统触感总开关在系统设置,app 不二次拦截)。
    /// 进行中的爆花集合。多实例并存防连点互断(方案「实现要点」)。
    @State private var completionBursts: [CompletionBurst] = []
    /// checkbox 锚点表最新快照(`.onPreferenceChange` 维护)。排花时从中取
    /// 点击处锚点冻结进爆花实例——不渲染时实时查表,防爆花原点跟着行移入
    /// 页面底部的已完成分区(见 CompletionBurst.anchor 注释)。
    @State private var checkboxAnchors: [UUID: Anchor<CGRect>] = [:]
    /// 「原地保留」:完成后延迟归组的 todo id。集合内的已完成条目由
    /// HomeCalendarState 留在原分区渲染,反馈(勾号描画/弹跳/爆花)在原位
    /// 播完后由到点任务移出集合,行才动画进「已完成」(Reminders 式先反馈后归档)。
    @State private var deferredCompletionIDs: Set<UUID> = []
    /// 每条延迟归组的到点任务。0.75s 内「取消→再完成」时 cancel 旧任务重排,
    /// 防止旧计时器把重新完成的行提前送走。
    @State private var deferredDepartureTasks: [UUID: Task<Void, Never>] = [:]
    /// 进行中的全屏彩带(单实例:今日清空一瞬只有一个)。
    @State private var confettiShow: CompletionConfettiShow?
    /// 中央庆祝文案可见性。
    @State private var showCelebrationBanner = false
    /// 庆祝文案自动隐藏任务(重复触发时 cancel 重排,复用 ToastModifier token 同思路)。
    @State private var celebrationBannerTask: Task<Void, Never>?
    /// 今日清空检测任务:连点时取消旧检测、由最新一次落库后的状态定夺。
    @State private var clearCheckTask: Task<Void, Never>?
    /// 复盘「下周三件事」置顶的 todo id(阶段 3 拍板 6)。只读快照:
    /// 复盘流程落地置顶后回到首页时刷新(见 onChange showReviewFromNotification /
    /// showReviewFromStats 的 dismiss + onAppear)。HomeView 改动控制在最小——
    /// 只把它透传给 HomeSelectedDayListView 的排序层,不动任何 sortOrder。
    @State private var pinnedTodoIDs: Set<UUID> = []

    /// 列表可见性：录音 / 处理 / 抽取中 / 弹层升起时隐藏列表与底部渐隐遮罩。
    /// 集中此条件避免 Group 与遮罩两处重复判断漂移。
    /// 含 showConfirmSheet:弹层一旦升起,底层 loading overlay 立即消失,
    /// 避免「全屏 Sorting things out + 弹层内 Recognizing more」双转圈。
    private var isListVisible: Bool {
        !coordinator.isRecording && !isProcessing && !coordinator.isExtracting && !coordinator.showConfirmSheet
    }

    // 动画状态
    @State private var headerOffset: CGFloat = -50
    @State private var headerOpacity: Double = 0
    /// 入场动画偏移/透明度。只作用于 Today tab 的 List;Calendar tab 的网格/WeekStripCard
    /// 走 collapseProgress 驱动,不经过这两个 State。
    @State private var listOffset: CGFloat = 30
    @State private var listOpacity: Double = 0
    @State private var cardAppeared: Set<UUID> = []

    /// Calendar tab 下「未安排的」底部抽屉展开态。
    /// 默认折叠(unscheduled 多时视觉干净);Today tab 不用 drawer,此状态无意义。
    @State private var unscheduledDrawerExpanded: Bool = false

    /// ConfirmSheet 成功后底部 toast 局部状态。**不走 `coordinator.showToast`**:
    /// 根部 toast 是默认 `.top` 位置(`App/VoiceTodoApp.swift`),正好盖住我们要做
    /// pop 动画的 `Today x/y` 计数器。HomeView 局部 `.bottom` toast 是项目先例
    /// (`ConfirmSheetView` 流式点击反馈同样做法)。
    /// `addedToastToken` 递增用于连续添加时重置 dismiss 计时(ToastModifier 通过
    /// token 绕开 isPresented 同帧合并的去重)。
    @State private var addedToastVisible = false
    @State private var addedToastMessage = ""
    @State private var addedToastToken = 0
    /// 庆祝 toast 的可选 action(「去看看」跳别日)。nil = 无 action;时长翻倍逻辑见
    /// ToastView(scheduleDismiss:带 action 的 toast 显示 2×toastDuration)。
    @State private var addedToastActionTitle: String?
    @State private var addedToastAction: (() -> Void)?
    /// 进度条数字 pop 的驱动 token。仅在 `revealConfirmedTodos`(ConfirmSheet 成功后)
    /// 递增,避免原来用 `total` 做 trigger 时左右滑切日 total 变化也触发 pop。
    /// (today-card-layout-redesign 把右上角 pill 换成了标题行下方进度条行,
    /// trigger 跟着迁移到新位置,token 语义不变。)
    @State private var confirmPopToken = 0

    // MARK: - Overlay 组件(拆出巨型 body,给类型检查器留边界)
    //
    // 2026-08-23 合并 fupan 后 body 的链式表达式超过类型检查预算
    // (「unable to type-check this expression in reasonable time」)——
    // 两段最大的 overlay 抽成计算属性,行为零变化,纯类型检查减负。

    /// A2 自动学习建议 banner(top overlay 内容)。
    @ViewBuilder
    private var glossarySuggestionBanner: some View {
        if let suggestion = coordinator.glossarySuggestion {
            GlossarySuggestionBanner(
                suggestion: suggestion,
                onAccept: {
                    PersonalGlossaryStore.shared.add(PersonalGlossaryEntry(
                        type: .alias,
                        phrase: suggestion.correction.originalTitle,
                        expansion: suggestion.correction.confirmedTitle,
                        localeIdentifier: suggestion.correction.localeIdentifier
                    ))
                    CorrectionTracker.shared.remove(id: suggestion.correction.id)
                    withAnimation { coordinator.glossarySuggestion = nil }
                },
                onDismiss: {
                    CorrectionTracker.shared.remove(id: suggestion.correction.id)
                    withAnimation { coordinator.glossarySuggestion = nil }
                }
            )
            .padding(.horizontal, WarmSpacing.lg)
            .padding(.top, WarmSpacing.xs)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 悬浮 FAB(bottom overlay 内容)。
    /// 挂在 root ZStack 的 overlay 上,不再占 safeAreaInset,列表铺满至屏幕底,
    /// 卡片可从按钮背后穿过(配合上方渐隐带溶解)。overlay 挂载顺序——FAB 在前、
    /// hint/输入面板在后,后挂的更上层,所以输入面板出现时会盖住 FAB。
    /// VoiceFAB 自带 .padding(.bottom, WarmSpacing.md) 让按钮浮在 home indicator
    /// 上方,无需额外处理。(drawer 条件因 UnscheduledDrawer 当前为死代码恒为
    /// false,保留以防恢复。)
    @ViewBuilder
    private var voiceFABOverlay: some View {
        if !(showInputPanel || (selectedBottomTab == .calendar && unscheduledDrawerExpanded)) {
            VoiceFAB(
                isDisabled: isInputEntryDisabled,
                onTap: { openVoiceInputPanel() },
                // 日历 tab 网格是主体,按钮收小让位(2026-12 拍板 §0.3 第 3 条):
                // 72↔56 切换动画由 VoiceFAB 自带(底边不动,中心上移)。
                diameter: selectedBottomTab == .calendar ? WarmSize.fabCompact : WarmSize.fab
            )
            .transition(.opacity)
        }
    }

    /// 回顾页 sheet 内容(两个入口共用):dismiss 时重读置顶集合——
    /// 复盘流程在 sheet 内落地置顶后,回首页立即浮顶。
    private var reviewSheetContent: some View {
        NavigationStack {
            ReviewView(
                store: reviewStore,
                splitter: coordinator.reviewSplitter,
                voiceInput: coordinator.reviewVoiceInput,
                noteAnalyzer: coordinator.reviewNoteAnalyzer,
                deepReader: coordinator.reviewDeepReader,
                // 右上角 × 仅 sheet 语境渲染(设置深链是 push,有系统返回,不叠)。
                showsSheetCloseButton: true
            )
        }
        // 顶部拖动指示条(2026-10-24 收起可发现性):本 sheet 无 detents 也不带
        // grabber,下滑收起只能靠试错发现——补系统横条,与其他三个 sheet(权限
        // 引导/日历询问/原文编辑)对齐。纯视觉件,下滑手势判定不变;两入口共用
        // 本属性,单点生效(见 docs/review-sheet-dismiss-affordance.md)。
        .presentationDragIndicator(.visible)
        .onDisappear { reloadPinnedTodoIDs() }
    }

    /// 重新读置顶集合(复盘流程 dismiss 回首页 / 首次挂载时)。
    private func reloadPinnedTodoIDs() {
        pinnedTodoIDs = ReviewPinningStore.shared.pinnedIDs()
    }

    private var actions: HomeViewActions<Store> {
        HomeViewActions(
            store: store,
            coordinator: coordinator,
            setProcessing: { isProcessing = $0 },
            selectTodo: { selectedTodo = $0 },
            markCalendarDataChanged: { occurrenceRevision += 1 },
            handleToggleFeedback: { todoID, wasCompleted, category in
                handleToggleFeedback(todoID: todoID, wasCompleted: wasCompleted, category: category)
            }
        )
    }

    // MARK: - 完成正反馈(docs/todo-completion-feedback.md,含 2026-09-01 复核修订)

    /// toggle 落库成功后的反馈分发(§2/§8/修订 2):
    /// - 完成 = `light` 触感 + 原地保留(行延迟归组)+ 延时爆花 + 清空检测
    ///   (light 让位给大庆祝的 success,触感层同步分级);
    /// - 取消 = 轻 `selection`,无粒子(取消是修正不是成就,不稀释完成反馈对比度),
    ///   并立即清 deferral(防悬挂计时器干扰后续再完成)。
    private func handleToggleFeedback(todoID: UUID, wasCompleted: Bool, category: TodoCategory?) {
        if wasCompleted {
            HapticFeedback.selection()
            cancelDeferredDeparture(of: todoID)
            return
        }
        HapticFeedback.light()
        deferDeparture(of: todoID)
        scheduleCompletionBurst(todoID: todoID, category: category)
        scheduleTodayClearCelebrationCheck()
    }

    /// 「原地保留」:完成的行在原分区多留 deferredDepartureDelay(勾号描画 +
    /// 爆花播完),到点动画移出集合 → 分组重算,行才进「已完成」。
    /// 与落库同一同步调用栈插入集合 → 落库那一拍的分组重算就直接把行留在原位,
    /// 勾号 trim 描画得以在原行上播(此前行当拍被移除,描画/弹跳从未可见)。
    /// 不随 Reduce Motion 降级:归组时序与动效开关无关,勾号描画本身不降级。
    private func deferDeparture(of todoID: UUID) {
        deferredDepartureTasks[todoID]?.cancel()
        deferredCompletionIDs.insert(todoID)
        deferredDepartureTasks[todoID] = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(CompletionFeedbackMetrics.deferredDepartureDelay * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                return
            }
            withAnimation(WarmAnimation.springSmooth) {
                deferredCompletionIDs.remove(todoID)
            }
            deferredDepartureTasks[todoID] = nil
        }
    }

    /// 取消完成时立即清 deferral:行回到未完成态本就属于原分区,集合残留 +
    /// 悬挂计时器会在半路重排分组(如 0.75s 内再完成,旧计时器会把新窗口掐短)。
    private func cancelDeferredDeparture(of todoID: UUID) {
        guard deferredCompletionIDs.contains(todoID) || deferredDepartureTasks[todoID] != nil else { return }
        deferredDepartureTasks[todoID]?.cancel()
        deferredDepartureTasks[todoID] = nil
        withAnimation(WarmAnimation.springSmooth) {
            deferredCompletionIDs.remove(todoID)
        }
    }

    /// 排一次爆花:起播时刻 = 现在 + 接力延时(勾号描画进行大半时爆开,§4),
    /// 到点整实例自清理。粒子在创建时按确定性随机一次定死,渲染是纯时间函数。
    private func scheduleCompletionBurst(todoID: UUID, category: TodoCategory?) {
        // §9 Reduce Motion:爆花降级为仅触感。
        guard !reduceMotion else { return }
        // 冻结锚点:本方法与 toggle 落库同一同步调用栈、早于列表重渲染 tick,
        // 此刻锚点表里还是点击处位置。被点的行已完成布局上报,锚点必在;
        // 极端时序下缺失则本次不放粒子(纯视觉层,触感反馈不受影响),不做位置兜底。
        guard let anchor = checkboxAnchors[todoID] else { return }
        let colors: [Color] = [WarmTheme.success, WarmTheme.color(for: category ?? .other)]
        let burst = CompletionBurst(
            anchor: anchor,
            particles: CompletionBurstRenderer.particles(
                colors: colors,
                seed: SeededRandom.randomSeed()
            ),
            startsAt: Date().addingTimeInterval(CompletionFeedbackMetrics.burstRelayDelay)
        )
        completionBursts.append(burst)
        // 清理任务不存句柄:HomeView 是 app 根视图不销毁,无需防销毁后写 @State;
        // 连点多实例并行,逐实例句柄数组得不偿失(渲染层按 id 独立,互不打断)。
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(CompletionFeedbackMetrics.burstCleanupDelay * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                // 不可达:Task.sleep 只 throw CancellationError(与 NumberPopModifier 同理由,显式穷尽)。
                return
            }
            completionBursts.removeAll { $0.id == burst.id }
        }
    }

    /// 今日清空检测(§5 + 复核「四处必须钉死的口径」):
    /// 1. 真今天:`DayClock.isSameUserDay(selectedDate, Date())` —— 翻到历史日期补勾不庆祝;
    /// 2. 分母复用 `selectedDayStats()`,与顶部进度圆环同源,不另写一套(圆环满 = 彩带)。
    ///    2026-10-09 口径收紧:Later(稍后)/ Pick a date(待定日期)未清空时圆环不满,
    ///    不再出现「庆祝全做完但页面还躺着任务」的矛盾;
    /// 3. 只在 toggle 落库成功后检测 —— abandon/删除/Widget/详情页路径一律不放彩带;
    /// 4. 延时 250ms:等 `.task(id:)` 把缓存标记为 stale(calendarCacheStale),让 stats 走 store.todos 兜底读到新值。
    private func scheduleTodayClearCelebrationCheck() {
        clearCheckTask?.cancel()
        clearCheckTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(CompletionFeedbackMetrics.clearCheckDelay * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                return
            }
            guard DayClock.isSameUserDay(selectedDate, Date()) else { return }
            let stats = selectedDayStats()
            guard stats.total > 0, stats.completed >= stats.total else { return }
            celebrateTodayClear()
        }
    }

    /// 大庆祝(§6):success 触感 + 全屏彩带(1.5s,不挡交互)+ 中央庆祝文案(2s)。
    private func celebrateTodayClear() {
        HapticFeedback.success()
        withAnimation(WarmAnimation.springSmooth) {
            showCelebrationBanner = true
        }
        celebrationBannerTask?.cancel()
        celebrationBannerTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(CompletionFeedbackMetrics.celebrationBannerDuration * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                return
            }
            withAnimation(WarmAnimation.springStandard) {
                showCelebrationBanner = false
            }
        }
        // §9 Reduce Motion:彩带降级为仅文案 toast。
        guard !reduceMotion else { return }
        let show = CompletionConfettiShow(
            pieces: CompletionConfettiGenerator.pieces(
                seed: SeededRandom.randomSeed()
            ),
            startedAt: Date()
        )
        confettiShow = show
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(CompletionFeedbackMetrics.confettiCleanupDelay * 1_000_000_000))
            } catch is CancellationError {
                return
            } catch {
                return
            }
            if confettiShow?.id == show.id {
                confettiShow = nil
            }
        }
    }

    /// ZStack + 全部 sheet/overlay/toast 挂载。与 body 拆成两层:首次语音试用接线
    /// 增补 onChange 后,单条表达式让编译器类型检查超时,拆层是最小侵入的解法。
    private var homeRootAndOverlays: some View {
        ZStack {
            PaperTextureBackground()

            VStack(spacing: 0) {
                headerView

                // recordingOverlay 仅在弹层未升起时显示。弹层一旦出现,
                // 由弹层接管「识别中」反馈(底部三个点 blink),底层不再叠 loading。
                if (coordinator.isRecording || isProcessing || coordinator.isExtracting)
                    && !coordinator.showConfirmSheet {
                    recordingOverlay
                }

                Group {
                    if isListVisible {
                        monthHomeView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // isListVisible=false 时 Group 会退化为 EmptyView，不能再靠列表撑满高度。
            // 主容器始终占满并顶部对齐，避免 ConfirmSheet 出现后只剩 header 被 ZStack 居中。
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            // 底部渐隐遮罩：让列表内容淡出到 Tab 簇下方，而不是被硬切。
            // 只在列表可见时显示（录音态有全屏 overlay 不需要）。
            // allowsHitTesting(false) 确保不拦截列表滚动 / 点击。
            // 高度按 tab 取(2026-12 网格铺满改造):日历 tab 用 calendarBottomReserve(88),
            // 渐隐带顶边正好落在网格底边下方 8pt(gridBottomGap),不会盖住月历最后一行;
            // 今日 tab 仍用 bottomListFadeHeight(104,按钮 72pt 的让位)。
            if isListVisible {
                LinearGradient(
                    colors: [.clear, WarmTheme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: selectedBottomTab == .calendar
                    ? HomeLayoutMetrics.calendarBottomReserve
                    : HomeLayoutMetrics.bottomListFadeHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            startEntranceAnimation()
            // 首次语音试用 hint 的主触发路径:onboarding sheet 关闭 → HomeView 首挂。
            evaluateFirstTrialHintTrigger()
            // 复盘置顶浮顶:首次挂载读一次快照(阶段 3)。
            reloadPinnedTodoIDs()
            // 冷启动深链:通知点击 / 「打开待办」intent 可能在 HomeView 挂载前就写好了
            // deepLinkTodoId,而 onChange 不会对初始值触发——这里补消费一次。
            if let pendingTodoID = coordinator.deepLinkTodoId {
                deepLinkTask?.cancel()
                deepLinkTask = actions.navigateToDeepLinkedTodo(id: pendingTodoID)
            }
        }
        // 完成正反馈(分级制,docs/todo-completion-feedback.md):
        // 爆花层用排花时冻结的 checkbox 锚点定位原点(锚点不挂行内——List 行会裁掉粒子,复核 A;
        // 也不渲染时实时查表——完成后行移入已完成分区会让原点跟跑到列表底部,见 CompletionBurst 注释);
        // 彩带/庆祝文案为全屏纯视觉层,不挡交互、不进 a11y 树。
        // 层序在这些 overlay 之前的 glossary banner / FAB / 输入面板之下,弹层永远在最上。
        .onPreferenceChange(CompletionCheckboxAnchorKey.self) { anchors in
            checkboxAnchors = anchors
        }
        .overlay {
            CompletionBurstLayer(bursts: completionBursts)
        }
        .overlay {
            if let confettiShow {
                CompletionConfettiLayer(show: confettiShow)
            }
        }
        .overlay {
            if showCelebrationBanner {
                CelebrationBannerView(message: String(localized: "home.celebration.all_done"))
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .overlay {
            if coordinator.isRecording {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityIdentifier("RecordingIndicator")
            }
        }
        // A2 自动学习建议 banner
        .overlay(alignment: .top) {
            glossarySuggestionBanner
        }
        .overlay(alignment: .bottom) {
            voiceFABOverlay
        }
        // 首次语音试用 hint(§3.4b):独立 overlay,offset 抬到 FAB 上方。
        // 不能和 FAB 共用同一个 overlay——两个子视图会形成 TupleView 包装,
        // 改变 a11y 布局,把 FAB 的可点击区域撑成全屏(tap 命中屏幕中心而非按钮)。
        // 面板打开时 eligible 已含 !showInputPanel;且 inputPanelOverlay(后挂)
        // 层级更高,面板出现时天然盖住——无需额外处理。
        .overlay(alignment: .bottom) {
            if showFirstTrialHint {
                FirstVoiceTrialHintView(onDismiss: handleFirstTrialGotIt)
                    .offset(y: FirstVoiceTrialHintMetrics.overlayOffsetY)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        // 底部输入面板（从底部滑出 + 遮罩）
        .overlay(alignment: .bottom) {
            if showInputPanel {
                inputPanelOverlay
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            HomeSettingsSheet(
                calendarWriteModeRaw: $calendarWriteModeRaw,
                onUpgradePro: { coordinator.presentPaywall(source: .manual) },
                isPro: coordinator.isProSubscriber,
                onImportFromCalendar: {
                    showSettingsSheet = false
                    showCalendarImport = true
                },
                onRunDataDiagnostics: { runDataDiagnostics() },
                reviewStore: reviewStore
            )
        }
        // ConfirmSheet 挂在 HomeView 内部(与 HomeSettingsSheet/ReviewView 同层),
        // 避免「外部 sheet + presenting view 的 NavigationStack」触发 iOS 隐式
        // navigationBar 占位,把 headerView 推下移(问题 1:header 掉位)。
        .sheet(isPresented: $coordinator.showConfirmSheet, onDismiss: revealConfirmedTodos) {
            confirmSheetBody
        }
        // ConfirmSheet 关闭但未确认(反例 6 配套):取消路径下状态仍是 .pending,
        // sheet 消失后 hint 需重新评估出现。
        .onChange(of: coordinator.showConfirmSheet) { _, _ in
            evaluateFirstTrialHintTrigger()
        }
        // F1 修复:isInputEntryDisabled 的组成信号(isExtracting/isProcessing)
        // 没有其它触发点观察——取消 ConfirmSheet 时若 extraction 尚未收敛,
        // 上面那条 onChange 评估时仍不 eligible,之后 extraction 收敛也没有事件
        // 再触发评估,hint 会卡在隐藏态直到用户切 tab/退后台。这里观察聚合值
        // 本身(计算属性,SwiftUI onChange 支持 Equatable 计算值)补上缺口。
        .onChange(of: isInputEntryDisabled) { _, _ in
            evaluateFirstTrialHintTrigger()
        }
        // 成功添加底部 toast:position=.bottom,不遮顶部 Today 计数器(pill 在做 pop)。
        // addedToastVisible/Token 由 presentAddedToast(for:) 控制;revealConfirmedTodos
        // 调用 presentAddedToast。Token 递增用于连续添加时重置 dismiss 计时。
        .toast(
            message: addedToastMessage,
            style: .success,
            isPresented: $addedToastVisible,
            position: .bottom,
            presentationToken: addedToastToken,
            // 避让悬浮 VoiceFAB:FAB 占高是 WarmSize.fabOverlayHeight(120:光晕直径
            // 参与布局 + 底部 padding,不能只按按钮 72 算),再加 WarmSpacing.sm(12)
            // 呼吸距离,让 toast 完整浮在 FAB 光晕之上。
            bottomPadding: WarmSize.fabOverlayHeight + WarmSpacing.sm,
            actionTitle: addedToastActionTitle,
            action: addedToastAction
        )
        // 场景 3:从系统日历导入事件。reader 未注入时返回 EmptyView,UI 无感知。
        .sheet(isPresented: $showCalendarImport) {
            calendarImportSheet
        }
        // B3 通知深链:回顾通知点击后弹出 ReviewView
        .sheet(isPresented: Binding(
            get: { coordinator.showReviewFromNotification },
            set: { coordinator.showReviewFromNotification = $0 }
        )) {
            reviewSheetContent
        }
        .sheet(isPresented: $showReviewFromStats) {
            reviewSheetContent
        }
        // 用户在 onboarding 跳过权限后的二次引导:点录音按钮时拦截,
        // 弹更详细的说明 sheet,再走系统权限弹窗。
        .sheet(isPresented: $showVoicePermissionReprompt) {
            VoicePermissionRepromptSheet(
                onAllow: handleRepromptAllow,
                onDismiss: handleRepromptDismiss
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        // 一次性日历同步询问:首次确认带日期待办后弹(2026-08-23 决策,
        // 取代已删除的 onboarding 日历页)。条件见 maybePresentCalendarSyncAsk。
        .sheet(isPresented: $showCalendarSyncAsk) {
            CalendarSyncAskSheet(
                permissionManager: permissionManager,
                calendarWriteModeRaw: $calendarWriteModeRaw,
                onDismissRequest: { showCalendarSyncAsk = false }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        // 「没能识别」卡片「编辑原文」sheet:保存 = 新文本先落库再自动重解析
        // (2026-10 用户决策)。dismiss 先于解析触发——收键盘后卡片随即进入
        // reextracting 态(reextractingTodoIDs 驱动按钮禁用 + ProgressView)。
        .sheet(item: $editingUnparsedTodo) { todo in
            UnparsedTranscriptEditSheet(
                todo: todo,
                onSave: { newText in
                    editingUnparsedTodo = nil
                    coordinator.editTranscriptAndReextract(todoID: todo.id, newTranscript: newText)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $datePickingTodo) { todo in
            MonthGridDatePickerSheet(initialDate: todo.dueDate ?? semanticToday) { date in
                datePickingTodo = nil
                moveTodo(todo.id, toDay: date, toast: .pickedDate)
            }
            .presentationDetents([.height(520), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(
            get: { overdueCatchUpTodos != nil },
            set: { if !$0 { overdueCatchUpTodos = nil } }
        )) {
            if let reviewStore {
                OverdueCatchUpSheet(
                    todos: overdueCatchUpTodos ?? [],
                    store: reviewStore,
                    splitter: coordinator.reviewSplitter,
                    voiceInput: coordinator.reviewVoiceInput
                )
                .environmentObject(coordinator)
                .presentationDragIndicator(.visible)
                // 卡堆里「今天就做 / 排下周 / 不做了」都改了日期或状态,回来让月历缓存重查。
                .onDisappear { occurrenceRevision += 1 }
            }
        }
        .fullScreenCover(item: $selectedTodo) { todo in
            NavigationStack {
                TodoDetailView(store: store, todo: todo)
                    .environmentObject(coordinator)
            }
        }
    }

    /// onChange 生命周期处理器链(见 homeRootAndOverlays 的拆层说明)。
    var body: some View {
        homeRootAndOverlays
            .onChange(of: coordinator.deepLinkTodoId) { _, todoId in
                guard let todoId else { return }
                deepLinkTask?.cancel()
                deepLinkTask = actions.navigateToDeepLinkedTodo(id: todoId)
            }
            .onChange(of: store.todos.count) { _, _ in
                let currentIds: Set<UUID> = Set(store.todos.map(\.id))
                cardAppeared = cardAppeared.intersection(currentIds)
            }
            .onChange(of: selectedBottomTab) { _, tab in
                if tab == .today {
                    jumpToToday()
                }
                // 反例 8:切走隐藏 hint,切回 today 重新评估出现。
                evaluateFirstTrialHintTrigger()
            }
            // 面板关闭时显式归零 keyboardHeight 作为兜底——onReceive 订阅挂在 inputPanelOverlay
            // 的 ZStack 上，showInputPanel=false 后整个 overlay 会被移除，可能错过
            // keyboardWillHide 通知导致 keyboardHeight 残留非零。集中在此处理比每个 close/send
            // 路径内联归零更可靠（不会因新增路径漏改）。
            .onChange(of: showInputPanel) { _, isVisible in
                // 反例 6:面板取消(录音后不确认)后 hint 要重新出现——
                // 现有钩子只清 keyboardHeight,hint 的重现靠这里的显式评估。
                evaluateFirstTrialHintTrigger()
                if !isVisible {
                    // 面板关闭：归零 keyboardHeight 兜底（避免非正常退出残留）
                    if keyboardHeight != 0 {
                        keyboardHeight = 0
                    }
                    // 取消两阶段 fallback timer：closeInputPanel 通常已 cancel，
                    // 但 onChange 路径兜底外部将 showInputPanel 置 false 的场景（生命周期/路由切换）。
                    keyboardDismissFallbackTask?.cancel()
                }
            }
            .onChange(of: coordinator.voiceInputFallbackToKeyboard) { oldValue, shouldFallback in
                // 识别器初始化失败（模拟器缺 Siri asset / 真机罕见故障）时，
                // coordinator 信号 → 自动切键盘模式，避免用户被困在录音模式看 toast。
                // 仅在面板打开、且未已处于键盘模式时响应；面板没开就没必要切。
                // 用 rising edge (oldValue=false, newValue=true) 过滤掉复位产生的额外触发，
                // 也避免 handleError 被并发调用多次时键盘模式闪两次。
                // 并发安全：handleError 同步连续调用多次时，SwiftUI 会合并变更通知，
                // 最终值仍为 true，observer 至少触发一次，isFallbackMode 会被正确置 true。
                guard !oldValue, shouldFallback, showInputPanel, !isKeyboardMode else { return }
                coordinator.voiceInputFallbackToKeyboard = false
                print("🔍 [DIAG] home.fallback_to_keyboard reason=recognizer_unavailable")
                isFallbackMode = true
                switchInputPanelMode(toKeyboard: true)
            }
            .onChange(of: coordinator.didAutoFinishDueToSilence) { oldValue, didAutoFinish in
                // 静音自动提交：用户说完话 1.5s 后自动触发 Send 流程，
                // 等效于用户手动点"Done"按钮——复用 handlePanelSend 走同一条处理路径。
                // 若 isRecording 已为 false（看门狗超时已收敛），静音信号到达太晚——
                // 此时调 handlePanelSend 会走 else 分支弹"录音未活跃"误导 toast，静默丢弃。
                guard !oldValue, didAutoFinish, showInputPanel, !isKeyboardMode, coordinator.isRecording else { return }
                coordinator.didAutoFinishDueToSilence = false
                handlePanelSend(text: "")
            }
            .onChange(of: coordinator.pendingIntentRecordingLaunch) { _, newValue in
                // Intent (Spotlight/Action Button) 触发录音:VoiceTodoApp 已做完权限检查,
                // 这里负责展开 BottomInputPanel,等展开动画完成后再启动录音。
                // 与圆形按钮路径(openVoiceInputPanel)的差异:不走 isInputEntryDisabled 守卫,
                // 也不做二次权限检查 —— intent 是用户主动行为,VoiceTodoApp 已处理。
                guard newValue else { return }
                coordinator.pendingIntentRecordingLaunch = false
                expandPanelForIntentRecording()
            }
            .onDisappear {
                // 视图销毁时主动收尾异步 Task，避免它们继续访问已销毁的 @State。
                // cancel 后统一 nil 清空，让 ARC 尽早回收（与已 nil 的 task 一致）。
                inputPanelPermissionTask?.cancel()
                inputPanelPermissionTask = nil
                inputPanelResetTask?.cancel()
                inputPanelResetTask = nil
                keyboardDismissFallbackTask?.cancel()
                keyboardDismissFallbackTask = nil
                stopAndProcessTask?.cancel()
                stopAndProcessTask = nil
                manualInputTask?.cancel()
                manualInputTask = nil
                deepLinkTask?.cancel()
                deepLinkTask = nil
                intentRecordingLaunchTask?.cancel()
                intentRecordingLaunchTask = nil
                firstTrialHintTask?.cancel()
                firstTrialHintTask = nil
                firstWowPaywallTask?.cancel()
                firstWowPaywallTask = nil
                // 复位两阶段标志 + fallback 标志：scheduleDeferredPanelStateReset 只在 closeInputPanel
                // 后 400ms 触发，若 view 在此之前销毁（tab 切换 / sheet dismiss），复位就漏了。
                // 与 openVoiceInputPanel 已做的复位动作对齐，保证"销毁→重建"与"open→close"状态等价。
                keyboardDismissStageTriggered = false
                isFallbackMode = false
            }
            // .contain:容器 identifier 不覆盖子元素的(同 VoiceTodoApp HomeRootView 处说明)。
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("HomeView")
    }

    // MARK: - Header View

    /// 确认弹窗内容单独提取——把 ConfirmSheetView 调用从 .sheet 闭包挪到 computed property,
    /// 避免在 body 主链上叠太多参数让 SwiftUI type-check 超时。
    private var confirmSheetBody: some View {
        ConfirmSheetView(
            transcript: coordinator.confirmSheetTranscript,
            todos: $coordinator.extractedTodos,
            isStreaming: coordinator.isExtracting,
            conflictWarnings: coordinator.conflictWarnings,
            onConfirm: { coordinator.confirmTodos($0) },
            onCancel: { coordinator.cancelTodos() }
        )
    }

    /// 日历导入 sheet。reader 未注入(测试场景)时返回空视图——按钮触发但 sheet 无内容,
    /// 不会崩。第一版本不在按钮层做 enabled 判断,保持简单。
    @ViewBuilder
    private var calendarImportSheet: some View {
        if let reader = coordinator.importReader {
            CalendarImportView(
                calendarReader: reader,
                onImport: { coordinator.importCalendarEvents($0) }
            )
        }
    }

    private var headerView: some View {
        // 单次计算当日统计,避免 statsHidden / progressBarRow 各调一遍。
        let dayStats = selectedDayStats()
        let statsHidden = store.todos.isEmpty || dayStats.total == 0 || calendarLoadState == .error
        let overdueNote = overdueNoteGroups   // 便利贴数据,每次重绘只算一次
        // 两行化(2026-12):上 8 + 标题行 44 + 间 8 + 切换行 32 + 下 8 = 100pt。
        // 统计入口并进切换行右侧后,statsHidden 翻转只淡入淡出,头部高度恒定,
        // 月历网格不再因选中日有无任务而整块重排(原独立进度行会 ±44pt)。
        return VStack(alignment: .leading, spacing: WarmSpacing.xs) {
            // 左右分布（对齐 HTML 设计稿）：左=标题组，中=日历页便利贴(有剩余宽度才画)，右=额度胶囊+设置齿轮。
            // 拖拽时整行向上滑出 + 淡出(导航类,与当下排程动作无关)。
            HStack(alignment: .center, spacing: WarmSpacing.md) {
                if selectedBottomTab == .today {
                    // 今日 tab：星期几（主，大字）+ 日期（副，小灰字）。
                    // 横排优先,AX 级最大字号或英文长串("Thursday"/"July 23")下 HStack 会超宽——
                    // 此时 ViewThatFits 自动回退到竖排(日期挪到星期下方),避免星期被截断/日期换行。
                    // layoutPriority(1) 让标题组优先于右侧进度环+齿轮拿到所需宽度,
                    // 与下面日历 tab 分支的 monthTitleText 处理保持一致。
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: WarmSpacing.sm) {
                            todayWeekdayText
                            todayDateText
                        }

                        VStack(alignment: .leading, spacing: WarmSpacing.xs) {
                            todayWeekdayText
                            todayDateText
                        }
                    }
                    .layoutPriority(1)
                } else {
                    // 日历 tab：月份标题；浏览月/周 ≠ 当前时，标题后挂一个小回退箭头，
                    // 整个「标题 + 箭头」作为一个 Button 跳回今天。
                    //
                    // 设计取舍：原先用"回到今天"文字胶囊——英文"Back to today"较长，
                    // 叠上长月份名（"September"）+ Grid 按钮 + 齿轮，一整行会超宽，
                    // 月份名被挤到几乎 0 宽、向左滑月份时直接"消失"。改成 chevron 后
                    // 占用宽度从 ~100pt 压到 ~16pt，月份名恒定拿到所需空间。
                    //
                    // monthTitleText 是「当前月 Text」与「backToTodayTitleButton 内 Text」
                    // 的共享样式来源——避免两处字号/颜色/scaleFactor 分叉。
                    //
                    // layoutPriority(1) 保护月份标题优先于便利贴 / 额度胶囊 / 齿轮拿到
                    // 所需宽度，避免再次触发月份名被挤到 0 宽（不论当前/非当前月分支均需要）。
                    // 便利贴只在日历页出现,layoutPriority 0.5:标题先拿够,再轮到它;
                    // 放不下(窄屏 / 大字号)就整张不画,月份和右侧两组宽度照旧。
                    if isViewingCurrentPeriod {
                        monthTitleText
                            .frame(minHeight: WarmSize.touch, alignment: .center)
                            .layoutPriority(1)
                    } else {
                        backToTodayTitleButton
                            .layoutPriority(1)
                    }
                }

                // 日历页便利贴(docs/overdue-sticky-note-task.md):有剩余宽度才画(ViewThatFits),
                // 标题 1 > 便利贴 0.5 > 右侧两组 0。
                if let overdueNote {
                    overdueNoteSlot(overdueNote)
                }

                HStack(spacing: WarmSpacing.md) {
                    // Spacer 只在没有便利贴时出现:
                    // - 没有便利贴时要有它。标题、胶囊、齿轮分到的宽度才和改之前一样,今日页才不会变。
                    // - 有便利贴时不能有它。它会和胶囊平分剩下的宽度,大屏手机上胶囊也会缩成「Pro」。
                    if overdueNote == nil { Spacer() }

                    // 额度胶囊是独立视图(HomeQuotaPillView)、自己订阅订阅状态与用量——
                    // 不让这两个高频变化的 ObservableObject 挂在 HomeView 上整页重算。
                    HomeQuotaPillView()
                    settingsButton
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .animation(motionAnim(WarmAnimation.springStandard), value: overdueNote != nil)

            // 统计入口(细进度条 + X / Y)2026-12 从独立行并进切换行右侧:
            // 标题行已有额度胶囊和齿轮,不再往里加东西(日历页的便利贴除外——它有剩余
            // 宽度才画,放不下就整张不画);并进切换行后 statsHidden
            // 翻转只影响本行内容淡入淡出,头部总高恒 100pt(见 viewSwitcher)。
            viewSwitcher(total: dayStats.total, completed: dayStats.completed, statsHidden: statsHidden)
                // minHeight(不裁切)而非固定 height+clipped:WarmFont 用 relativeTo: 跟随
                // 动态字号,固定高度加裁切会在大字号下切掉 tab 文字(文本截断零容忍)。
                // 默认字号下行高由 viewSwitcherRowHeight(32) 兜底,内容超出时自然撑高。
                .frame(minHeight: HomeLayoutMetrics.viewSwitcherRowHeight)
        }
        .animation(motionAnim(.easeOut(duration: 0.3)), value: statsHidden)
        // 横向 padding 与任务卡 listRowInsets 统一 lg(20pt),标题与任务卡左右边缘齐平。
        // 原 xl(24pt) 让标题独占一段缩进,与任务卡错位 4pt;用户 2026-07-26 反馈视觉不齐。
        // (2026-09-19 起周条不再参与这层对齐——它已去卡片框、改为与月网格同宽的
        // 4pt 边距,「标题/任务卡 20pt、日历区 4pt」两组层次,同 HTML 参考稿。)
        // 影响:header 内容总宽 +8pt,ViewThatFits 竖排回退 / minimumScaleFactor 缩字
        // 触发阈值均降低(更长英文月份名/星期名才能触发),长文本场景只会更宽松。
        .padding(.horizontal, WarmSpacing.lg)
        .padding(.top, WarmSpacing.xs)
        .padding(.bottom, WarmSpacing.xs)
        .background(
            WarmTheme.background.opacity(0.9)
                .shadow(color: WarmTheme.shadowLight, radius: 1, y: 1)
        )
        .offset(y: headerOffset)
        .opacity(headerOpacity)
        // .contain:容器 identifier 不覆盖子元素的(同 VoiceTodoApp HomeRootView 处说明)。
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("HomeHeader")
        // 便利贴清单:挂在 headerView 上(homeRootAndOverlays / body 那串修饰符已贴着类型检查上限),
        // 不挂在便利贴上——便利贴一收起,清单会跟着没。收起后才写库(moveOverduePicks)。
        .sheet(item: $overduePick, onDismiss: moveOverduePicks) { pick in
            OverduePickSheet(groups: pick.groups, calendar: calendar, today: pick.today) { ids in
                overduePickedIDs = ids
                overduePick = nil
            }
        }
    }

    // MARK: - View Switcher

    /// 切换行:左「今日/日历」tab,右统计入口(细进度条 + X / Y)。
    /// 改成函数以接收 headerView 单次算好的 dayStats / statsHidden,避免各算一遍。
    private func viewSwitcher(total: Int, completed: Int, statsHidden: Bool) -> some View {
        HStack(spacing: WarmSpacing.lg) {
            switcherTab(label: String(localized: "tab.today"), tab: .today)
            switcherTab(label: String(localized: "tab.calendar"), tab: .calendar)
            Spacer()
            if !statsHidden {
                progressBarRow(total: total, completed: completed)
                    .transition(.opacity)
            }
        }
    }

    private func switcherTab(label: String, tab: BottomTab) -> some View {
        let isSelected = selectedBottomTab == tab
        return Button {
            withAnimation(WarmAnimation.springFast) {
                selectedBottomTab = tab
                // 切到 Today tab 时 drawer 状态无意义,reset 避免下次切回 Calendar 突然展开。
                if tab != .calendar {
                    unscheduledDrawerExpanded = false
                }
            }
        } label: {
            VStack(spacing: 3) {
                Text(label)
                    .font(WarmFont.headline(14))
                    .foregroundColor(isSelected ? WarmTheme.textPrimary : WarmTheme.textMuted)
                    // 头部两行化(2026-12)后统计入口(固定 48pt 条 + 缩字文本)与 tab 同行:
                    // AX4/AX5 或 SE+AX3+日文下行宽不够,未约束的 Text 会词中断行。
                    // lineLimit+缩字(项目文本布局规则 1)让 tab 宽度不足时缩字而非换行——
                    // 默认字号下行宽充裕,不触发缩放,零视觉变化。
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Capsule()
                    // tab 下划线用 textPrimary 而非 primary:视觉改版后 primary 收回
                    // 只用于"当前日期高亮圆 + 麦克风按钮",tab 导航属次要元素。
                    .fill(isSelected ? WarmTheme.textPrimary : Color.clear)
                    .frame(width: 20, height: 2)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityIdentifier(tab.accessibilityIdentifier)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Calendar tab 的大标题：当前可见月份（"9月" / "Sep"，对齐设计稿的紧凑数字月份）。
    /// 跨年浏览时带上年份（"2027年1月" / "Jan 2027"）——单独的年份小字行已按设计稿删除。
    private var calendarMonthTitle: String {
        // 月份恒用 `.abbreviated`:英文 "September" → "Sep"(字符减半),
        // 中文 "9月" 不变(中文月份本就是数字)。
        // 起因:英文长月份名 + 进度环 + 齿轮并排时会撑爆标题行,触发 ViewThatFits 竖排回退,
        // 用户明确反对竖排(视觉重量不对称)。缩写是 Apple Calendar/Reminders 的标准做法。
        if calendar.isDate(visibleMonthAnchor, equalTo: Date(), toGranularity: .year) {
            return visibleMonthAnchor.formatted(.dateTime.month(.abbreviated))
        }
        return visibleMonthAnchor.formatted(.dateTime.year().month(.abbreviated))
    }

    /// 当前浏览的时段是否就是今天所在的时段。
    /// 折叠成周条时按「周」判断，展开成月网格时按「月」判断——
    /// 两种形态下都不看选中的具体某天。判断逻辑见
    /// `HomeCalendarState.isViewingCurrentPeriod`（纯函数，可单测）。
    private var isViewingCurrentPeriod: Bool {
        HomeCalendarState.isViewingCurrentPeriod(
            selectedDate: selectedDate,
            visibleMonthAnchor: visibleMonthAnchor,
            isWeekStrip: isWeekStripActive,
            today: semanticToday,
            calendar: calendar
        )
    }

    /// 「语义今天」的自然日 0 点：`startHour > 0` 时凌晨归前一用户日。
    /// `selectedDate` 初值（见 @State 声明）/ `startEntranceAnimation` /
    /// `jumpToToday` / `isViewingCurrentPeriod` 共用同一口径。
    private var semanticToday: Date {
        calendar.startOfDay(for: DayClock.startOfUserDay(for: Date(), calendar: calendar))
    }

    /// 日历区当前是否呈现为周条（而非整月网格）。
    /// 0.5 阈值是本文件既有约定：命中层切换（月网格 / 周条 `allowsHitTesting`）
    /// 与首次下拉引导的触发条件都用它。
    private var isWeekStripActive: Bool {
        selectedBottomTab == .calendar && collapseProgress > 0.5
    }

    /// 日历 tab 月份标题的共享样式（当前月 Text 与 `backToTodayTitleButton` 内的 Text 共用）。
    /// 提取为单一来源避免两处 font/color/scaleFactor 分叉。
    private var monthTitleText: some View {
        Text(calendarMonthTitle)
            .font(WarmFont.serifDisplay(24))
            .foregroundColor(WarmTheme.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }

    /// 「回到今天」标题按钮：月份名 + 小回退箭头（chevron.left），整个区域可点。
    /// 仅当浏览月/周 ≠ 今天所在月/周时渲染；点击跳回今天并选中今天。
    ///
    /// 取代原"回到今天"文字胶囊——胶囊宽度（~100pt）在英文 locale + 长月份名下
    /// 会挤占月份标题，导致向左滑月份时月份名被压成 0 宽消失。chevron 仅占 ~16pt，
    /// 让月份名恒定拿到完整宽度。
    ///
    /// 设计约束：
    /// - `monthTitleText` 复用月份标题样式，保证与当前月分支视觉一致。
    /// - `frame(minHeight: WarmSize.touch)` 把整个 HStack 撑到 ≥ 44pt 以满足 HIG 点击目标，
    ///   与当前月分支 frame 对齐避免切月时标题位置跳动。
    private var backToTodayTitleButton: some View {
        Button(action: jumpToToday) {
            HStack(spacing: 4) {
                monthTitleText

                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(WarmTheme.primary)
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .frame(minHeight: WarmSize.touch, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("TodayMonthButton")
        .accessibilityLabel(
            isWeekStripActive
                ? String(localized: "a11y.today_week")
                : String(localized: "a11y.today_month")
        )
    }

    private var todayWeekdayTitle: String {
        // 星期恒用 `.abbreviated`:英文 "Thursday" → "Thu"(标准缩写,Apple Calendar 同款),
        // 中文 "星期四" → "周四"。起因同 calendarMonthTitle:避免英文长串在 HStack 撑爆触发竖排。
        return Date().formatted(.dateTime.weekday(.abbreviated))
    }

    /// 今日大标题"星期几"。`todayWeekdayTitle` 已用 `.abbreviated`,
    /// 配合外层 ViewThatFits 的横→竖回退,绝大多数情况下能保持原字号显示。
    /// `minimumScaleFactor(0.65)` 仅作为极端兜底,与 `monthTitleText` 保持一致。
    private var todayWeekdayText: some View {
        Text(todayWeekdayTitle)
            .font(WarmFont.serifDisplay(24))
            .foregroundColor(WarmTheme.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }

    /// 今日副标题。月份恒用 `.abbreviated`:英文 "July 24" → "Jul 24",中文 "7月24日" 不变。
    /// `.lineLimit(1)` 杜绝换行,`minimumScaleFactor(0.7)` 副标题字号小允许微缩。
    private var todayDateText: some View {
        Text(Date().formatted(.dateTime.month(.abbreviated).day()))
            .font(WarmFont.caption(14))
            .foregroundColor(WarmTheme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// 计算 selectedDate 当天的完成度统计。
    /// 优先用 `monthOccurrences` 缓存（已通过 .task(id:) 异步算好）；
    /// 缓存未就绪（冷启动/跨月切换）**或已过期**（`calendarCacheStale`，任一 todos/occurrence
    /// 修订后的重查窗口期）时同步从 `store.todos` 过滤兜底，避免 statsBadge 闪现 "0/0"
    /// 或吃到旧值。
    ///
    /// 已知瞬态：走 fallback 的窗口期（冷启动缓存未就绪 / 跨月切换旧月缓存对新选中日
    /// miss / 任一修订后的 stale 重查期），fallback 只覆盖原始 dueDate 命中（保守，
    /// 不计 recurrenceRule 重复展开），数字会从"含重复任务的真实计数"暂时回落到
    /// "仅原始 dueDate 计数"，几十 ms 后缓存加载完成即恢复。这是可接受的瞬态——
    /// 比闪 "0/0" 更友好（用户至少能看到当天有任务）。
    ///
    /// 口径:除了有日期的 occurrence,还要算上「今日完成的无日期任务」
    /// (dueDate==nil && recurrenceRule==nil && isCompleted && completedAt 命中今天)。
    /// 否则用户在「稍后 / 待定日期 / 没能识别」勾掉一条,圆环不动,
    /// 但底部「已完成」分区里会出现该条 → 列表-圆环口径分裂。本修复合上这条缝。
    /// 口径与 `HomeCalendarState.completedUnscheduledTodos` 同源(用 DayClock.isSameUserDay),
    /// 所以圆环里 +1 与「已完成」section 里多出来那一行是同一条任务。
    /// 详见 docs/completed-unscheduled-todo-placement.md 文末「附带记录」。
    private func selectedDayStats() -> (total: Int, completed: Int) {
        let hiddenIDs = hiddenLaterStepIDs
        let todos = HomeCalendarState.removing(hiddenIDs, from: store.todos)
        let dayKey = TodoOccurrenceData.dayKey(for: selectedDate, calendar: calendar)
        var total: Int
        var completed: Int
        if !calendarCacheStale, let cached = monthOccurrences[dayKey]?.filter({ !hiddenIDs.contains($0.todo.id) }) {
            completed = cached.filter { $0.isCompleted }.count
            total = cached.count
        } else {
            // 兜底：直接遍历 store.todos，覆盖 dueDate 命中 selectedDate 的非重复任务。
            // 重复任务在 monthOccurrences 加载前先不计入（保守，避免重复渲染高估）。
            // 跨天事件用 TodoSpan.covers 判断当天是否落在覆盖区间,
            // 中间日也被计入(与缓存命中分支同源,见 docs/multi-day-span-events.md Step 4)。
            let onDay = todos.filter { todo in
                guard let due = todo.dueDate else { return false }
                return TodoSpan.covers(day: selectedDate, dueDate: due, eventEndDate: todo.eventEndDate, calendar: calendar)
            }
            completed = onDay.filter { $0.isCompleted }.count
            total = onDay.count
        }
        // 「稍后」(Later) + 「待定日期」(Pick a date)两组未完成条目计入进度条
        // (2026-10-09 拍板):进度条口径 = 列表可见条目——这两个分区在任意选中日都渲染,
        // 统计恒计入(与「已完成无日期任务按选中日计入」对称);unparsed 不计入。
        // 两组直接从 store.todos 现算:分组只依赖条目自身字段,与月历缓存无关,
        // 不随 calendarCacheStale 分叉(勾选/取消即时反映到圆环)。
        // 谓词与 HomeCalendarState init 分组共用(isLaterActiveTodo),单一来源防漂移。
        let laterCounts = HomeCalendarState.laterActiveCounts(
            todos: todos,
            deferredCompletionIDs: deferredCompletionIDs
        )
        total += laterCounts.total
        completed += laterCounts.completed

        // 「选中日完成的无日期任务」也计入(变量名沿用 Today;基准是 selectedDate 折算的
        // 用户日,翻历史日时统计跟随历史日)。口径与 HomeCalendarState.completedUnscheduledTodos
        // 同源(同一个 DayClock.isSameUserDay 判断),所以圆环 +1 与「已完成」section 里多出来
        // 的那一条是同一个 todo。total 和 completed 同步 +1,避免 completed > total 的负进度。
        // **排除 deferredCompletionIDs**:原地保留(0.75s)期间的条目已在上面的
        // laterActiveCounts 里同时计入 total 与 completed,这里再计会双计;
        // 归档(移出集合)后由本段接上,计数平滑交接。
        let completedDayStart = DayClock.userDayStart(onNaturalDay: selectedDate, calendar: calendar)
        let completedUnscheduledToday: Int
        if calendarCacheStale {
            // stale 窗口期 completedUnscheduledByDay 也是旧值(如刚勾/刚取消的无日期任务
            // 还躺在旧桶里或还没进桶),与上面 occurrences 一样走 store.todos 兜底。
            // 口径 = HomeCalendarState.completedUnscheduledTodos 的 fallback filter
            // (谓词上移至 HomeCalendarState.isCompletedUnscheduled,单一来源防漂移)。
            completedUnscheduledToday = store.todos.filter {
                HomeCalendarState.isCompletedUnscheduled($0, onUserDay: completedDayStart, calendar: calendar)
                    && !deferredCompletionIDs.contains($0.id)
            }.count
        } else {
            // 查表(O(1)),字面上就是 HomeCalendarState.completedUnscheduledTodos 的同源数据
            // (init 查表分支同样排除 deferred),不再是两处各自维护的等价判断。
            // 详见 docs/completed-todos-performance.md Step 3e。
            let completedDayKey = TodoOccurrenceData.dayKey(for: completedDayStart, calendar: calendar)
            completedUnscheduledToday = (completedUnscheduledByDay[completedDayKey] ?? [])
                .filter { !deferredCompletionIDs.contains($0.id) }
                .count
        }
        total += completedUnscheduledToday
        completed += completedUnscheduledToday
        return (total, completed)
    }

    /// ConfirmSheet dismiss 后统一揭晓新加的待办条目。
    /// 由 `.sheet(..., onDismiss:)` 触发,从 coordinator 拿到有序 reveal 队列,
    /// 按 rank 0/1/2/3... 依次 insert 到 `cardAppeared`,触发 HomeSelectedDayListView
    /// 内 `todoRow` / `occurrenceRow` 的 opacity 数据变化(0→1)走 spring 动画。
    /// stagger delay 步长与既有内联入场一致(0.06s),封顶 8 防止长批次拖尾过久。
    ///
    /// 为什么不在 row 的 `.onAppear` 自动入场:`store.addBatch` 在 `confirmAction` 内
    /// 同步执行 → 新行 `.onAppear` 立即触发 → 此时 sheet 还盖着 → 动画在背后播完,
    /// 用户看到一堆静止的行。本函数在 sheet `onDismiss` 后才执行,动画时机正确。
    /// `HomeSelectedDayListView` 内的 guard `!pendingRevealIDs.contains(id)` 负责抑制
    /// 自动入场,等本函数外部驱动。
    ///
    /// **分帧驱动 stagger**:先前用紧凑同步循环 `withAnimation(...delay)` N 次改同一个
    /// @State Set,SwiftUI 可能在同一 runloop tick 内合并成一次更新,届时每档 .delay 是否
    /// 各自生效无法保证(塌了就是齐刷刷淡入而非瀑布)。改用 Task.sleep 把每次 insert 强行
    /// 分散到不同 tick,保证 stagger 一定瀑布展开。
    ///
    /// **可见性过滤**:跨天条目(有 dueDate 但落在别日)当前不渲染,提前 insert 到
    /// `cardAppeared` 会让用户日后翻到那天时该行已在 set 中 → 直接 opacity 1 显示,丢掉
    /// 入场动画。这里只对当前可见的 id(onDay + unscheduled)做主动入场,跨天 id
    /// 留给 row 的 `.onAppear` 自然播(consumePendingReveal 已清空队列,guard 不会再拦)。
    ///
    /// **切日竞态守卫**:Task.sleep 醒来后比对 `selectedDate == triggerDay`,
    /// 防止用户 confirm 后立即切日时把旧日 id 写入共享的 `cardAppeared`(会导致
    /// 切回旧日时丢入场动画)。cardAppeared 是 HomeView @State,跨日共享同一实例。
    private func revealConfirmedTodos() {
        let ids = coordinator.consumePendingReveal()
        guard !ids.isEmpty else { return }

        // 首次语音试用完成钩子(§3.4f):pending → completed(wow 发生)。
        // 口径 1:不区分语音/键盘——键盘完成也算通过引导,遥测侧靠
        //   todo_saved(source:) 时序关联还原真实语音激活率。
        // 口径 2:离线恢复旁路(PendingRecoveryFlow)同样走到这里,判定为可接受。
        let wasFirstTrial = (firstVoiceTrialRaw == FirstVoiceTrial.pending.rawValue)
        if wasFirstTrial {
            firstVoiceTrialRaw = FirstVoiceTrial.nextState(
                current: FirstVoiceTrial(rawValue: firstVoiceTrialRaw) ?? .notArmed,
                didConfirmTodos: true // 函数开头的 guard 已保证 ids 非空
            ).rawValue
            Telemetry.record(.firstVoiceTrial(stage: FirstVoiceTrialStage.completed))
            // 状态终结后立即收起 hint。`onChange(showConfirmSheet)` 的评估发生在
            // dismiss 起始(状态仍为 pending,eligible 为真),状态推进后没有后续
            // onChange 会再触发 evaluate——不主动收起的话 hint 会永久残留。
            firstTrialHintTask?.cancel()
            firstTrialHintTask = nil
            if showFirstTrialHint {
                withAnimation(WarmAnimation.springFast) {
                    showFirstTrialHint = false
                }
            }
        }

        let dayStart = DayClock.userDayStart(onNaturalDay: selectedDate, calendar: calendar)
        // 一次性按 id 查找 todo,避免 visibleIds / hasOnDayItem / presentAddedToast 各遍历一次。
        // 找不到的 id(已被删除等)在后续 filter 中被各分类的 guard 隐式排除,不单独归类。
        let todosById: [UUID: TodoItemData] = Dictionary(
            uniqueKeysWithValues: ids.compactMap { id in
                guard let todo = store.todos.first(where: { $0.id == id }) else { return nil }
                return (id, todo)
            }
        )
        // 分类口径(三处共用同一份,避免 visibleIds 与 hasOnDayItem 对"无日期"判断不一致):
        // - onDay:有 dueDate 且落在 selectedDate 当天 → stagger 入场 + pill pop
        // - unscheduled:无 dueDate → 「稍后」分区同屏可见 → stagger 入场,但不进 pill total
        // - elsewhere:有 dueDate 但落别日 → 不在本日视图,留给别日 row 的 .onAppear 自然播
        let onDayIds: [UUID] = ids.filter { id in
            guard let todo = todosById[id], let due = todo.dueDate else { return false }
            return DayClock.isSameUserDay(due, dayStart, calendar: calendar)
        }
        let unscheduledIds: [UUID] = ids.filter { id in
            guard let todo = todosById[id] else { return false }
            return todo.dueDate == nil
        }
        let visibleIds = onDayIds + unscheduledIds
        let triggerDay = selectedDate // 捕获当前 selectedDate,sleep 醒来后比对防切日竞态

        for (rank, id) in visibleIds.enumerated() {
            let delayNs = UInt64(min(rank, 8)) * 60_000_000 // 0.06s 步长,封顶 rank 8
            Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: delayNs)
                } catch is CancellationError {
                    return
                } catch {
                    return // 不可达:Task.sleep 只 throw CancellationError
                }
                // 切日竞态守卫:Task.sleep 期间用户可能切到别日,此时把旧日 id
                // insert 到共享的 cardAppeared 会让用户切回时丢入场动画。
                // @State 的存储位置由 SwiftUI 管理,Task 闭包通过 @State 的 location
                // box 间接读取,醒来时拿到的是当前最新值(非捕获时的快照)。
                guard selectedDate == triggerDay else { return }
                withAnimation(motionAnim(WarmAnimation.springCard)) {
                    _ = cardAppeared.insert(id)
                }
            }
        }

        presentAddedToast(for: ids, todosById: todosById, dayStart: dayStart, celebrate: wasFirstTrial)
        // wow 后置 paywall:必须在 presentAddedToast 之后调度——延迟时长取决于
        // 本次 toast 是否带 action(「去看看」),而 action 是刚刚才设置的(§3.5d)。
        if wasFirstTrial {
            scheduleFirstWowPaywall()
        }

        // 仅当确实有落在 selectedDay 的条目(进度条 total 真正增加)才递增 token 触发 pop,
        // 避免纯跨天 / 纯无日期批次误弹(无日期 / 跨天条目都不进 total)。
        if !onDayIds.isEmpty {
            confirmPopToken += 1
        }

        maybePresentCalendarSyncAsk(todosById: todosById, wasFirstTrial: wasFirstTrial)
    }

    /// 一次性日历同步询问的触发判定(2026-08-23 决策:删 onboarding 日历页,
    /// 在用户刚看到日期被识别出来的那一刻请求价值)。
    ///
    /// 条件全部满足才弹:
    /// - 从未弹过(`deferredAskShownKey`,弹过一次永不复弹)
    /// - 本次确认批次里有带日期的待办(无日期批次与日历无关,问「要同步吗」突兀)
    /// - 写模式仍是 .appOnly(用户没在设置里主动开/关过)
    /// - 不是首次语音 wow(wow 时刻 paywall 已排队,不叠第二层打断)
    /// - 非 UI 测试或显式 `--calendar-ask` 注入(防既有场景测试被意外弹层打断)
    ///
    /// 已被拒的用户**不排除**在外:sheet 的被拒分支自带「去设置开启」出口,
    /// 而「不再打扰」由一次性 flag 保证——拒过的人也值得拿到那一次出口。
    ///
    /// 注意:触发本询问的这批待办是在询问**之前**落库的,不会回填进系统日历;
    /// 开启后从下一条带日期待办开始同步(文案按此事实表述,不承诺回填)。
    private func maybePresentCalendarSyncAsk(todosById: [UUID: TodoItemData], wasFirstTrial: Bool) {
        let uiTestOptions = UITestLaunchOptions.current
        guard !calendarSyncAskShown,
              !wasFirstTrial,
              calendarWriteModeRaw == CalendarWriteMode.appOnly.rawValue,
              todosById.values.contains(where: { $0.dueDate != nil }),
              !uiTestOptions.isUITesting || uiTestOptions.calendarAskEnabled
        else { return }
        // 先落「已弹过」再弹:下滑关闭也算问过,不给二次打扰留口子
        calendarSyncAskShown = true
        showCalendarSyncAsk = true
    }

    /// 成功添加后的底部 toast。统计落别处的条目数,按去向分布分流文案:
    ///
    /// | 条件 | 常规文案 | 首次 wow 文案 | action |
    /// |---|---|---|---|
    /// | 整批全别日·同一天 | `all_elsewhere_named`(点名日期) | `first_trial_all_elsewhere_named` | 「去看看」跳该日 |
    /// | 整批全别日·分布多天 | `all_elsewhere_multi` | `first_trial_all_elsewhere_multi` | 「去看看」跳首条 |
    /// | 混合批次·别处全同一天 | `elsewhere_named`(点名日期) | `first_trial_elsewhere` | 常规无 / wow「去看看」 |
    /// | 混合批次·别处分布多天 | `elsewhere` | `first_trial_elsewhere` | 常规无 / wow「去看看」 |
    /// | 无别日、含无日期条目 | `added_toast` | `first_trial_generic`(不点名「今天」) | 无 |
    /// | 全部落当前日 | `added_toast` | `first_trial`(纯庆祝) | 无 |
    ///
    /// 「整批全别日」(`onSelectedDay == 0`)是用户最容易受惊的场景:当前列表不会有
    /// 任何揭晓动画,页面看起来「什么都没发生」,旧文案还会显示「已添加 0 条」——
    /// 所以点名具体去向(TodoRelativeDateFormatter,与 ConfirmSheet 分组标题同源)
    /// 并给「去看看」出口。混合批次部分条目在眼前可见,不弹按钮避免打扰。
    ///
    /// 无日期条目计入 `onSelectedDay`(沿用现有口径),但庆祝文案一旦点名「今天」
    /// 对它们就说不通(它们落「稍后」分区)——所以单独给 generic 分支。
    /// - Parameter todosById: 由 `revealConfirmedTodos` 预先构造的 id→todo 映射,
    ///   避免本函数再遍历 `store.todos`(N=ids.count 小数据,但保持单一数据源)。
    private func presentAddedToast(
        for ids: [UUID],
        todosById: [UUID: TodoItemData],
        dayStart: Date,
        celebrate: Bool = false
    ) {
        // 「别处」= 有 dueDate 但落在别日的条目。
        // 无 dueDate 的条目(「稍后」「待定日期」)不计入别处:它们在 Today tab 同屏可见,
        // 说成"在其他日期"既不准确也误导(全无日期批次会显示"已添加 0 条")。
        let elsewhereIds = ids.filter { id in
            guard let todo = todosById[id], let due = todo.dueDate else { return false }
            return !DayClock.isSameUserDay(due, dayStart, calendar: calendar)
        }
        let elsewhere = elsewhereIds.count
        let hasUnscheduled = ids.contains { id in
            guard let todo = todosById[id] else { return false }
            return todo.dueDate == nil
        }
        let onSelectedDay = ids.count - elsewhere
        // 别处条目按用户日去重得到去向日期集:恰好一天可点名,多天才退回「N 个日期」。
        let elsewhereDayStarts = Set(elsewhereIds.compactMap { id in
            todosById[id]?.dueDate.map { calendar.startOfDay(for: $0) }
        })
        let singleElsewhereDayName: String? = elsewhereDayStarts.count == 1
            ? elsewhereDayStarts.first.map { TodoRelativeDateFormatter.format($0) }
            : nil
        // 「去看看」的跳转目标:第一条落别日的 dueDate(selectDay 会归一到当天零点)。
        let firstElsewhereDueDate = elsewhereIds.compactMap { todosById[$0]?.dueDate }.first
        // 整批都不在当前查看日:当前列表零揭晓动画,必须点名去向 + 给出口。
        let allElsewhere = onSelectedDay == 0 && elsewhere > 0

        if celebrate {
            if allElsewhere {
                if let dayName = singleElsewhereDayName {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.first_trial_all_elsewhere_named %lld %@"),
                        elsewhere, dayName
                    )
                } else {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.first_trial_all_elsewhere_multi %lld %lld"),
                        elsewhere, elsewhereDayStarts.count
                    )
                }
                attachGoLookAction(to: firstElsewhereDueDate)
            } else if elsewhere > 0 {
                addedToastMessage = String(
                    format: String(localized: "home.added_toast.first_trial_elsewhere %lld %lld"),
                    onSelectedDay, elsewhere
                )
                attachGoLookAction(to: firstElsewhereDueDate)
            } else if hasUnscheduled {
                addedToastMessage = String(localized: "home.added_toast.first_trial_generic")
                addedToastActionTitle = nil
                addedToastAction = nil
            } else {
                addedToastMessage = String(localized: "home.added_toast.first_trial")
                addedToastActionTitle = nil
                addedToastAction = nil
            }
        } else {
            if allElsewhere {
                if let dayName = singleElsewhereDayName {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.all_elsewhere_named %lld %@"),
                        elsewhere, dayName
                    )
                } else {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.all_elsewhere_multi %lld %lld"),
                        elsewhere, elsewhereDayStarts.count
                    )
                }
                attachGoLookAction(to: firstElsewhereDueDate)
            } else if elsewhere > 0 {
                addedToastActionTitle = nil
                addedToastAction = nil
                if let dayName = singleElsewhereDayName {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.elsewhere_named %lld %lld %@"),
                        onSelectedDay, elsewhere, dayName
                    )
                } else {
                    addedToastMessage = String(
                        format: String(localized: "home.added_toast.elsewhere %lld %lld"),
                        onSelectedDay, elsewhere
                    )
                }
            } else {
                addedToastActionTitle = nil
                addedToastAction = nil
                addedToastMessage = String(
                    format: String(localized: "home.added_toast %lld"),
                    ids.count
                )
            }
        }
        // 递增 token 让 ToastModifier 重置 dismiss 计时,连续添加时每条都享完整 duration。
        addedToastToken += 1
        addedToastVisible = true
    }

    /// 给添加成功 toast 挂「去看看」按钮:点按跳到 `jumpTarget` 那天。
    /// 必须切到 calendar tab:today tab 的 onChange 会 jumpToToday()
    /// 把日期拽回今天,跨日跳转在 today tab 站不住。
    /// `jumpTarget == nil` 时不挂按钮(调用方保证整批全别日时必有非 nil 目标,
    /// 此 nil 分支仅为防御 elsewhereIds 与 dueDate 解析不一致的意外态)。
    private func attachGoLookAction(to jumpTarget: Date?) {
        guard let jumpTarget else {
            addedToastActionTitle = nil
            addedToastAction = nil
            return
        }
        addedToastActionTitle = String(localized: "home.added_toast.go_look")
        addedToastAction = {
            // 与手点 tab(switcherTab 的 withAnimation springFast)同事务曲线:
            // 渐隐带高度按 tab 取(104↔88),裸赋值会让带瞬跳而 FAB 缩放走 0.25s
            // spring,两者短暂不同步;包上动画后同一 spring 驱动,观感一致。
            withAnimation(WarmAnimation.springFast) {
                selectedBottomTab = .calendar
            }
            selectDay(jumpTarget)
        }
    }

    /// 切换行右侧统计入口:点击进 ReviewView(替代老右上角胶囊)。
    /// 视觉按 HTML 设计稿 topbar.progress:[3pt 横条(固定宽 48)] X / Y。
    /// 进度条本身就是进度的形状,不再需要 ring + capsule + chevron 三件套;
    /// 2026-12 头部两行化后从独立行并进切换行,固定宽只占行尾一小块,
    /// tab 文字与「X / Y」各自按需取宽,互不挤压。
    /// 隐藏由 statsHidden 控制(切换行内淡入淡出,行高不变)。
    /// 3pt bar 不达 HIG 44pt 最小 hit target,用 frame(minHeight: 32) + contentShape(Rectangle())
    /// 把整组抬到 32pt 可点区(同老 capsule 高度)。
    private func progressBarRow(total: Int, completed: Int) -> some View {
        let progress = total > 0 ? Double(completed) / Double(total) : 0
        return Button {
            showReviewFromStats = true
        } label: {
            HStack(spacing: WarmSpacing.sm) {
                ZStack(alignment: .leading) {
                    // 轨道:浅灰,沿用项目 hairline 惯例(同老 capsule 描边 sketch.opacity(0.3))
                    Capsule().fill(WarmTheme.sketch.opacity(0.25))
                    // 填充:深墨色(对应 HTML --ink → textPrimary #1E2A3A)
                    Capsule()
                        .fill(WarmTheme.textPrimary)
                        .frame(width: max(0, HomeLayoutMetrics.headerProgressBarWidth * progress))
                }
                .frame(width: HomeLayoutMetrics.headerProgressBarWidth, height: 3)
                .animation(motionAnim(.easeInOut(duration: 0.45)), value: progress)

                // HTML .progress em:12px muted tabular-nums。
                // numberPop trigger 用 confirmPopToken(只在 revealConfirmedTodos 递增),
                // 不再用 total —— 左右滑切日 total 也变,会让日常导航弹出假反馈。
                Text(verbatim: "\(completed) / \(total)")
                    .font(WarmFont.caption(12))
                    .monospacedDigit()
                    .foregroundStyle(WarmTheme.textMuted)
                    .numberPop(trigger: confirmPopToken)
                    // 头部两行化(2026-12)后与 tab 同行:原 fixedSize(独占整行时代防换行)
                    // 让文本零弹性,AX5+SE 下会把已缩到 0.7 地板的 tab 挤出「…」。
                    // 改 lineLimit+缩字(项目文本布局规则 1)获得弹性——动态字体 +
                    // 自由布局 HStack,不触发 DesignSystem 记载的 AX 布局补偿陷阱,
                    // fixedSize 例外条款适用。默认字号下 Spacer>0 无压缩,零视觉变化。
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: String(localized: "home.stats %lld %lld"), completed, total))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("HomeStatsBadge")
    }

    private var settingsButton: some View {
        // 去玻璃 + 缩小：原 .buttonStyle(.glass) + .glassEffect(.regular) 会让 44×44 的圆形
        // 玻璃背板在 header 里视觉过重。设置是低频次要入口，去掉背板改用 .plain。
        // 视觉占 36×36（WarmSize.secondaryHit），但外层 frame 撑到 WarmSize.touch(44)
        // 保证 HIG 最小 hit target——不靠 .plain 的默认行为，hit target 在此显式声明。
        Button {
            showSettingsSheet = true
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WarmTheme.textSecondary)
                .frame(width: WarmSize.secondaryHit, height: WarmSize.secondaryHit)
                .frame(width: WarmSize.touch, height: WarmSize.touch)
                // Rectangle 对齐外层 44pt frame——整个 HIG 最小 hit target 都可点击，
                // 不能用 Circle()（会只让内层 36pt 圆区可点）。
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("HomeSettingsButton")
        .accessibilityLabel(String(localized: "settings.title"))
    }

    // MARK: - Recording Overlay

    private var recordingOverlay: some View {
        ZStack {
            WarmTheme.background.opacity(0.85)
                .ignoresSafeArea()

            VStack(spacing: WarmSpacing.xl) {
                Spacer()

                if isProcessing || coordinator.isExtracting {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: WarmTheme.primary))
                        .scaleEffect(1.5)

                    Text(String(localized: "home.processing"))
                        .font(WarmFont.displayLight(20))
                        .foregroundColor(WarmTheme.textSecondary)

                    if coordinator.isExtracting {
                        Button(action: {
                            actions.cancelExtraction()
                        }) {
                            Text(String(localized: "home.cancel_extraction"))
                                .font(WarmFont.body(15))
                                .foregroundColor(WarmTheme.textSecondary)
                                .padding(.horizontal, WarmSpacing.lg)
                                .padding(.vertical, WarmSpacing.xs)
                                .background(
                                    Capsule()
                                        .stroke(WarmTheme.textMuted, lineWidth: 1)
                                )
                        }
                        .accessibilityIdentifier("CancelExtractionButton")
                    }
                } else {
                    ZStack {
                        Circle()
                            .fill(WarmTheme.primary.opacity(0.08))
                            .frame(width: WarmSize.mega, height: WarmSize.mega)

                        Circle()
                            .fill(WarmTheme.primary.opacity(0.15))
                            .frame(width: WarmSize.hero, height: WarmSize.hero)

                        HStack(spacing: WarmSpacing.xxs) {
                            ForEach(Array(waveformHeights.enumerated()), id: \.offset) { i, h in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(WarmTheme.primary)
                                    .frame(width: 4, height: h)
                                    .animation(
                                        .easeInOut(duration: 0.5)
                                            .repeatForever(autoreverses: true)
                                            .delay(Double(i) * 0.12),
                                        value: coordinator.isRecording
                                    )
                            }
                        }
                    }

                    Text(String(localized: "home.listening"))
                        .font(WarmFont.display(22))
                        .foregroundColor(WarmTheme.textPrimary)
                }

                if !coordinator.transcript.isEmpty {
                    Text(coordinator.transcript)
                        .font(WarmFont.body(15))
                        .foregroundColor(WarmTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(.horizontal, WarmSpacing.xxl)
                        .padding(.vertical, WarmSpacing.md)
                        .background(
                            RoundedRectangle(cornerRadius: WarmRadius.section)
                                .fill(WarmTheme.cardBackground.opacity(0.8))
                                .shadow(color: WarmTheme.shadowLight, radius: 4, y: 2)
                        )
                        .padding(.horizontal, WarmSpacing.xl)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .animation(.easeOut(duration: 0.2), value: coordinator.transcript)
                }

                Spacer()
            }
        }
        .transition(.opacity)
    }

    // MARK: - Month Home View

    /// 渲染日历内容视图(月历网格)。`rowHeightBasis` 是"用于算行高的基准高度",
    /// 通常是展开态满高度(fullHeight)——折叠过程不改行高,只靠外层 frame + offset 动作。
    /// 外层 `.frame(height: calendarHeight)` + `.clipped()` 封顶(见 monthHomeView)。
    @ViewBuilder
    private func calendarContentView(state: HomeCalendarState, rowHeightBasis: CGFloat) -> some View {
        HomeMonthHeaderView(
            state: state,
            onSelectDay: selectDay,
            onDropTodo: { todoId, date in moveTodo(todoId, toDay: date, toast: .pickedDate) },
            onShiftPeriod: { shiftPeriod(by: $0) },
            onOpenTodo: { selectedTodo = $0 },
            barActions: monthGridBarActions,
            availableHeight: rowHeightBasis
        )
        // id 带上事件条总数:冷启动时缓存可能晚到,数据落地后要再判一次。
        .task(id: "\(state.visibleMonthAnchor.timeIntervalSince1970)-\(state.occurrencesByDay.count)") {
            await showMonthBarLongPressHintIfNeeded(state: state)
        }
    }

    /// 长按不容易被发现(2026-12 用户拍板加提示):月历上**第一次**出现可改期的过期任务时,
    /// 轻提示一次「长按任务可以改期,或者不做了」,之后永不再出。
    /// - 只看本月网格里今天之前、未完成、非重复的事件条(与长按菜单能改期的口径一致)。
    /// - 等 1 秒再出:刚切到日历 tab 时让用户先看清网格;期间切走 / 已有别的提示就不出、下次再判。
    private func showMonthBarLongPressHintIfNeeded(state: HomeCalendarState) async {
        guard !monthBarLongPressHintShown else { return }
        let today = semanticToday
        let hasMovableOverdue = state.occurrencesByDay.values.contains { occurrences in
            occurrences.contains { $0.occurrenceDate < today && HomeMonthGridButton.canMove($0) }
        }
        guard hasMovableOverdue else { return }
        try? await Task.sleep(for: .seconds(1))
        // 便利贴在时不出:两个叠在一起看不清。没出成的,下次进日历页会再判断。
        guard !Task.isCancelled,
              !monthBarLongPressHintShown,
              selectedBottomTab == .calendar,
              overdueNoteGroups == nil,
              !coordinator.showToast else { return }
        monthBarLongPressHintShown = true
        coordinator.showToast(message: String(localized: "home.hint.month_bar_long_press"), style: .info)
    }

    /// 月历事件条长按菜单与拖动的回调(2026-12)。「明天」= 语义今天 + 1,与列表卡片
    /// 「移到明天」(相对选中日)不同,原因见 `MonthGridBarActions.moveToTomorrow`。
    private var monthGridBarActions: MonthGridBarActions {
        let today = semanticToday
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        return MonthGridBarActions(
            today: today,
            moveToToday: { moveTodo($0, toDay: today, toast: .today) },
            moveToTomorrow: { moveTodo($0, toDay: tomorrow, toast: .tomorrow) },
            pickDate: { datePickingTodo = $0 },
            toggleComplete: { actions.toggleOccurrence($0) },
            abandon: reviewStore == nil ? nil : { abandonTodo($0) }
        )
    }

    /// 今日页过期汇总的数据(2026-12)。只在今日 tab 且选中日是今天时给;其余情况空数组 = 不显示横幅。
    /// 没注入复盘 store 时也不显示:横幅点开的逐张处理卡堆靠它写库。
    private var overdueTodosForList: [TodoItemData] {
        let today = semanticToday
        guard reviewStore != nil,
              selectedBottomTab == .today,
              calendar.isDate(selectedDate, inSameDayAs: today) else { return [] }
        // 没做完的步骤第二天自动收回稍后,不算过期。
        let visibleTodos = HomeCalendarState.removing(hiddenLaterStepIDs, from: store.todos)
        return HomeCalendarState.overdueTodos(from: visibleTodos, today: today, calendar: calendar)
    }

    /// 日历页便利贴的数据(docs/overdue-sticky-note-task.md);nil = 现在不该出现。
    /// 便宜的条件放前面:折叠手势期间头部每帧都会重算。
    /// 只在看本月(收成周条时是本周)、列表可见、日历没在报错、今天没收起过时出现;
    /// 只剩更早的也不出现——便利贴只数最近 7 天的件数(任务书 §1.2 第 5 条)。
    private var overdueNoteGroups: HomeCalendarState.OverdueGroups? {
        guard selectedBottomTab == .calendar, isListVisible,
              calendarLoadState != .error, isViewingCurrentPeriod else { return nil }
        let today = semanticToday
        guard !HomeCalendarState.isOverdueNoteHidden(
            hiddenDay: overdueNoteHiddenDay, today: today, calendar: calendar
        ) else { return nil }
        let visibleTodos = HomeCalendarState.removing(hiddenLaterStepIDs, from: store.todos)
        let groups = HomeCalendarState.overdueGroups(from: visibleTodos, today: today, calendar: calendar)
        return groups.recent.isEmpty ? nil : groups
    }

    /// 便利贴在标题行里的位置。布局上只占 44pt 高,默认字号下头部总高仍是 100pt;
    /// 便利贴本身约 50pt,上下各多画 3pt。贴纸的字号上限锁在默认档(见 OverdueNoteView),
    /// 任何系统字号下都是这个尺寸;头部本身仍随 Dynamic Type 变高,与便利贴无关。
    private func overdueNoteSlot(_ groups: HomeCalendarState.OverdueGroups) -> some View {
        ViewThatFits(in: .horizontal) {
            OverdueNoteView(
                count: groups.recent.count,
                onOpen: {
                    HapticFeedback.light()
                    overduePickedIDs = []
                    // 「今天」和任务一样取打开那一刻的快照:清单跨过 0 点也不会把年份判错。
                    overduePick = OverduePick(groups: groups, today: semanticToday)
                },
                onDismiss: {
                    overdueNoteHiddenDay = TodoOccurrenceData.dayKey(for: semanticToday, calendar: calendar)
                }
            )
            // 放不下就不画。不能写 EmptyView:它不算子视图,会退回去硬画便利贴。
            Color.clear.frame(width: 0, height: 0)
        }
        .frame(height: WarmSize.touch)
        .layoutPriority(0.5)   // 标题 1 > 便利贴 0.5 > 胶囊和齿轮 0
        .zIndex(1)             // × 的点击区压过旁边的胶囊
        .transition(.offset(y: -10).combined(with: .opacity))
    }

    /// `monthHomeView` 容器的 a11y identifier。只含一个 a11y 子元素的 `.contain` 容器会被 SwiftUI
    /// 并入该子元素,容器 identifier 盖掉子元素自己的(实测列表的 TodoList 被换成 MonthHomeView)。
    /// 今日 tab 下不渲染月网格,容器只有「列表」或「错误态视图」这一个 a11y 子元素,所以这两种
    /// 情况沿用子元素自己的 identifier;其余情况容器有多个子元素、不会并入(日历 tab 的
    /// 网格/周条 + 列表或状态视图;今日 tab 的加载态是转圈 + 文案两个子元素),才是 MonthHomeView。
    private var monthHomeContainerAccessibilityIdentifier: String {
        guard selectedBottomTab == .today else { return "MonthHomeView" }
        switch calendarLoadState {
        case .success, .empty:
            return HomeSelectedDayListView.listAccessibilityIdentifier
        case .error:
            return HomeCalendarErrorView.errorStateAccessibilityIdentifier
        case .loading:
            return "MonthHomeView"
        }
    }

    private var monthHomeView: some View {
        let state = HomeCalendarState.make(
            store: store,
            selectedDate: selectedDate,
            visibleMonthAnchor: visibleMonthAnchor,
            occurrencesByDay: monthOccurrences,
            completedUnscheduledByDay: completedUnscheduledByDay,
            calendar: calendar,
            deferredCompletionIDs: deferredCompletionIDs,
            hiddenIDs: hiddenLaterStepIDs
        )
        // 选中日在 42 格里的行索引(0-5),折叠时把选中周推到顶部。
        // 提到 GeometryReader 外:只依赖 visibleMonthAnchor / selectedDate,与 proxy.size 无关,
        // 避免 60fps 跟手时每帧重做 42 次 isDate(inSameDayAs:) 调用(NSCalendar 桥接,有开销)。
        // firstIndex 找不到时退回 0(选中日不在当月网格内,折叠 offset=0 等价于"不动")。
        // 此情况只在 visibleMonthAnchor 与 selectedDate 不同步时发生——
        // 正常路径(shiftPeriod / jumpToToday)会同时更新两者,保持同步。
        let selectedRowIndex = CGFloat(
            min((state.visibleDays.firstIndex { calendar.isDate($0, inSameDayAs: selectedDate) } ?? 0) / 7, 5)
        )

        return GeometryReader { proxy in
            let fullHeight = HomeLayoutMetrics.calendarExpandedHeight(
                availableHeight: proxy.size.height,
                selectedTab: selectedBottomTab
            )
            // 行高固定用展开态(fullHeight)算:折叠时只靠外层 frame+offset 动作,不改每行 intrinsic 高度。
            // 若用动态 calendarHeight 算,折叠过程每帧 relayout 42 格会掉帧。
            let actualRowHeight = HomeLayoutMetrics.dayRowHeight(availableHeight: fullHeight)
            // rowStride 必须与 HomeMonthHeaderView 内 VStack 的 spacing 一致(gridRowSpacing=8),
            // 否则折叠 offset 会偏移过多/过少,选中周被推出视口。
            let rowStride = actualRowHeight + HomeLayoutMetrics.gridRowSpacing
            // 折叠态高度走 collapsedCalendarHeight(2026-12 用户拍板 §0.3 第 4 条):
            // 行高部分固定用 gridMonthMinRowHeight(80),不跟随 actualRowHeight——改前所有
            // iPhone 机型的 dayRowHeight 都被钳在 80(Pro Max 也只有 78.75),固定 80 让收起后
            // 周条/列表位置与改前逐机型一致;网格铺满变高后 Plus/Pro Max 的 actualRowHeight
            // 会到 92-96,若跟随它,收起后周条与列表之间会多出 12-16pt 空白。
            // 接受的代价(用户知情):收起动画进行中,选中靠下的周时,那一周底部最多多被裁掉
            // actualRowHeight − 80(Pro Max 约 16pt),网格同时在淡出;任务多的周本来行高
            // 就比平均值高,改前同样会被裁。weekStripHeight 项作用照旧:图例 FlowLayout
            // 换行(7 种类型)时不裁周条;首次布局前为 0,PreferenceKey 上报后修正。
            let collapsedHeight = HomeLayoutMetrics.collapsedCalendarHeight(weekStripHeight: weekStripHeight)
            // today tab 不渲染月网格(if selectedBottomTab == .calendar 守卫),
            // calendarHeight 必须恒为 0——否则 calendar tab 折叠后切回 today 时
            // collapseProgress 残留(=1)会让 calendarHeight 算成 96pt,List 被压缩,
            // VStack alignment: .top 导致 List 下方出现 96pt 空白,叠加 LinearGradient
            // 渐隐带后视觉上"底部遮罩变高"。
            // collapseProgress 在 tab 切换间保留是 by design(视图密度偏好),但 today tab
            // 不消费这个状态,所以这里显式归零,不修改 @State(切回 calendar 仍保持折叠)。
            let effectiveCollapseProgress: CGFloat = selectedBottomTab == .calendar ? collapseProgress : 0
            let calendarHeight = fullHeight + (collapsedHeight - fullHeight) * effectiveCollapseProgress
            let gridOffset = selectedRowIndex * rowStride * effectiveCollapseProgress

            VStack(spacing: 0) {
                if selectedBottomTab == .calendar {
                    ZStack(alignment: .top) {
                        // 展开态:完整月网格(淡出)
                        // allowsHitTesting 与 WeekStripCard 共用 0.5 阈值:progress > 0.5 时网格
                        // 已淡到 < 50%,关掉命中避免与 WeekStripCard 形成双层响应;progress <= 0.5 时
                        // WeekStripCard 关命中,网格独占。两层在任意 progress 下有且仅有一个可点击。
                        calendarContentView(state: state, rowHeightBasis: fullHeight)
                            .frame(height: calendarHeight, alignment: .top)
                            .offset(y: -gridOffset)
                            .clipped()
                            .opacity(1 - collapseProgress)
                            .allowsHitTesting(collapseProgress <= 0.5)

                        // 折叠态:周条(淡入) + 首次下拉引导动画
                        ZStack(alignment: .top) {
                            WeekStripCard(
                                state: state,
                                onSelectDay: selectDay,
                                onExpand: {
                                    withAnimation(WarmAnimation.springStandard) {
                                        collapseProgress = 0
                                    }
                                },
                                onShiftWeek: { shiftWeek(by: $0) }
                            )
                            // 横向 padding 与月网格共用 monthGridPaddingHorizontal(4pt):
                            // 周/月两视图同宽同列,折叠/展开切换时日期不横向跳。
                            // 原两侧边距合计 56pt(外层 lg 20pt + 卡片内部 8pt,各 ×2)比月网格
                            // (合计 8pt)的内容宽窄 48pt,且列距 4pt ≠ 2pt 导致七列中心线错位
                            // ——用户 2026-09-19 反馈两视图宽度对不上不美观。
                            // 下方任务卡的 20pt 边距不动:HTML 参考稿同样是「日历铺满、列表内缩」层次。
                            .padding(.horizontal, HomeLayoutMetrics.monthGridPaddingHorizontal)
                            .padding(.top, WarmSpacing.xxs)
                            // 接收周条实测高度。切周导致图例行数变化时,容器高度跟随平滑过渡,
                            // 避免 collapsedHeight 跳变让周条/列表抖一下。
                            // 手势进行中(isCollapseGesturing=true)不套动画:此时 collapseProgress
                            // 正随手势逐帧驱动,withAnimation 会与手势帧叠加导致高度抢帧弹跳。
                            // 首次上报(weekStripHeight==0→实际值)也不套动画:避免首屏可见一次
                            // 从占位高度到实测高度的过渡动画(视觉抖动)。
                            .onPreferenceChange(WeekStripHeightKey.self) { newValue in
                                if isCollapseGesturing || weekStripHeight == 0 {
                                    weekStripHeight = newValue
                                } else {
                                    withAnimation(WarmAnimation.springStandard) {
                                        weekStripHeight = newValue
                                    }
                                }
                            }

                            // 首次下拉引导:浮在周条上方,手指下拉动画提示可下拉展开。
                            // 触发条件由 onChange + hintTriggerTask 管控;maxDisplayDuration 后自动消失(ExpandMonthHintView 内部超时)。
                            if showExpandHint {
                                ExpandMonthHintView {
                                    withAnimation(WarmAnimation.springFast) {
                                        showExpandHint = false
                                    }
                                }
                                // 引导胶囊底边贴卡片顶边,手指指向卡片"按下"。
                                .offset(y: ExpandHintMetrics.overlayOffsetY)
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                        .opacity(collapseProgress)
                        .allowsHitTesting(collapseProgress > 0.5)
                    }
                    .frame(height: calendarHeight, alignment: .top)
                    .clipped()
                }

                switch calendarLoadState {
                case .loading:
                    HomeCalendarLoadingView()
                case .error:
                    HomeCalendarErrorView(onRetry: retryCalendarLoad)
                case .empty, .success:
                    // Today tab: 列表占整屏(月网格不渲染,calendarHeight=0 → listHeight=proxy.size.height);
                    // Calendar tab 展开态(collapseProgress=0):网格占满 95% 高度已显示事件概览,
                    // 下方仅 5% 余量不足以放列表 → 不渲染列表,用户下滑折叠后才出现列表。
                    // Calendar tab 折叠态(collapseProgress > collapseListVisibleThreshold=0.3):
                    // 网格收成 WeekStripCard,下方腾出空间渲染任务列表,随 progress 淡入并可点击。
                    let listHeight = max(0, proxy.size.height - calendarHeight)
                    let isCalendarList = selectedBottomTab == .calendar
                    // 列表渲染阈值 0.3:progress 超过此值才挂载列表,提前挂载让 opacity 有时间渐入。
                    // 命中阈值 0.5:对齐网格 allowsHitTesting(progress<=0.5) + WeekStripCard (>0.5),
                    // 任意 progress 下有且仅有一层可点击,避免双层响应。
                    // opacity 跟随 progress 渐变,0.3→0.5 之间列表淡入但不可点击(网格仍独占交互)。
                    let listInteractive = !isCalendarList || collapseProgress > HomeLayoutMetrics.collapseListVisibleThreshold
                    if listInteractive {
                        HomeSelectedDayListView(
                            state: state,
                            selectedBottomTab: selectedBottomTab,
                            cardAppeared: $cardAppeared,
                            onToggleTodo: { actions.toggleTodo($0) },
                            onToggleOccurrence: { actions.toggleOccurrence($0) },
                            onDeleteTodo: { actions.deleteTodo($0) },
                            onOpenTodo: { selectedTodo = $0 },
                            onMoveToBucket: { id, bucket in assignTodoToBucket(id, bucket: bucket) },
                            // selectedDate 是自然日 0 点（新口径）；shifter 内部会调 startOfUserDay，
                            // 必须先用 userDayStart(onNaturalDay:) 抬到用户日坐标系，否则 startHour>0
                            // 时会再次折算到前一个用户日 → "移到明天"原地不动（缺陷 1）。
                            onMoveToTomorrow: { id in moveTodoToTomorrow(id, baseDate: DayClock.userDayStart(onNaturalDay: selectedDate, calendar: calendar)) },
                            onMoveToLater: { id in moveTodoToLater(id) },
                            onChangeTime: { id, date in
                                changeTodoTime(id: id, date: date)
                            },
                            onPickDate: { id, date in pickTodoDate(id: id, date: date) },
                            onReextract: { id in coordinator.reextract(todoID: id) },
                            onEditTranscript: { editingUnparsedTodo = $0 },
                            onReorder: { ids in actions.reorderTodos(ids) },
                            reextractingTodoIDs: coordinator.reextractingTodoIDs,
                            pinnedTodoIDs: pinnedTodoIDs,
                            pendingRevealIDs: Set(coordinator.pendingRevealTodoIDs),
                            overdueTodos: overdueTodosForList,
                            onOpenOverdueCatchUp: { overdueCatchUpTodos = overdueTodosForList },
                            laterSteps: laterStepActions
                        )
                        .frame(height: listHeight)
                        .opacity(isCalendarList ? collapseProgress : 1)
                        .allowsHitTesting(!isCalendarList || collapseProgress > 0.5)
                        .clipped()
                    }
                }
            }
            // 上下滑手势:驱动网格折叠/展开。连续跟手,松手 snap。
            // 左右滑翻月在 HomeMonthHeaderView 内部处理(方向判定互斥)。
            .gesture(
                SimultaneousDragGesture(
                    minimumDistance: HomeLayoutMetrics.collapseDragThreshold,
                    direction: .vertical,
                    onChanged: { drag in
                        let vertical = abs(drag.translation.height)
                        let horizontal = abs(drag.translation.width)
                        guard vertical > horizontal else { return }
                        if !isCollapseGesturing {
                            isCollapseGesturing = true
                            gestureAnchorProgress = collapseProgress
                        }
                        // delta 计算扣掉 collapseDragThreshold:UIKit 派发首帧 onChanged 时
                        // translation.height 可能已 = ±40pt(minimumDistance 拦掉前 40pt),
                        // 不扣阈值会让 delta 瞬时跳 ±0.5,视觉上折叠动画"瞬移半屏"。
                        // 扣阈值后首帧 delta=0,后续位移按 (travelDistance - threshold) 满量算 progress。
                        let effective = abs(drag.translation.height) - HomeLayoutMetrics.collapseDragThreshold
                        let travel = HomeLayoutMetrics.collapseTravelDistance - HomeLayoutMetrics.collapseDragThreshold
                        // travel 必须为正:collapseTravelDistance 必须 > collapseDragThreshold(见 HomeLayoutMetrics 注释)。
                        // 若常量被误改导致 travel <= 0,除以零/负数会产生 NaN/infinity,破坏 collapseProgress。
                        // guard 兜底:travel 不合法时复位 isCollapseGesturing(否则 onEnded 读陈旧 anchor),
                        // 并 snap 到展开稳态 0,避免 NaN 污染 UI 状态。
                        guard travel > 0 else {
                            isCollapseGesturing = false
                            withAnimation(WarmAnimation.springStandard) {
                                collapseProgress = 0
                            }
                            return
                        }
                        let magnitude = max(0, effective) / travel
                        let delta = drag.translation.height < 0 ? magnitude : -magnitude
                        collapseProgress = max(0, min(1, gestureAnchorProgress + delta))
                    },
                    onEnded: { drag in
                        guard isCollapseGesturing else { return }
                        isCollapseGesturing = false
                        // 不再按 vertical > horizontal 门控:onChanged 已确认手势起始方向为垂直,
                        // 即使 onEnded 时累计位移因弧形滑动翻成水平主导,也必须 snap 到稳态,
                        // 否则 collapseProgress 卡在中间值(半折叠 + 列表半透明)无动画回收。
                        let target: CGFloat
                        if abs(drag.velocity.dy) > HomeLayoutMetrics.collapseFlickVelocity {
                            target = drag.velocity.dy < 0 ? 1 : 0
                        } else {
                            target = collapseProgress > 0.5 ? 1 : 0
                        }
                        withAnimation(WarmAnimation.springStandard) {
                            collapseProgress = target
                        }
                    },
                    onCancelled: {
                        // 手势被系统中断(.cancelled / .failed):不复位 isCollapseGesturing 会让
                        // 下次手势的 anchor 捕获落到 `if !isCollapseGesturing` 的 else 分支,
                        // 基于陈旧 gestureAnchorProgress 累加 delta,产生视觉跳跃。
                        // snap 到最近稳态(0 或 1):中断时 progress 停在中间态会让列表半透明
                        // 且 allowsHitTesting=true,与半折叠的网格形成未定义交互态。
                        guard isCollapseGesturing else { return }
                        isCollapseGesturing = false
                        let target: CGFloat = collapseProgress > 0.5 ? 1 : 0
                        withAnimation(WarmAnimation.springStandard) {
                            collapseProgress = target
                        }
                    },
                    // 折叠态下「List 已到顶 + 用户下滑」时,允许外层折叠手势与 List pan 共存,
                    // 让"在 List 区域下拉"也能展开月网格(原仅周条区域下拉可触发)。
                    // 纯 predicate:不 mutate ScrollView,Coordinator 在返回 true 时同步
                    // disable bounces + 杀 in-flight bounce/decel 动画,gesture 结束时恢复。
                    //
                    // 判定:
                    //   1. atTop:contentOffset.y ≤ 0.5(0.5pt 容差)。
                    //      SwiftUI List 视觉顶部恒等于 contentOffset.y == 0,不论 List 自身
                    //      contentInset / 父视图 safe area 如何 —— List 被 headerView + 周条
                    //      推到 safe area 之外时 adjustedContentInset.top 可能是 0,但 contentOffset.y
                    //      仍以 0 为「看到第一条」的零点。容差覆盖 List 在 bounce/rubber-band
                    //      瞬态(此时 contentOffset.y < 0)以及浮点抖动。
                    //      不用 adjustedContentInset 判定:它在 List 不占 safe area 顶部时为 0,
                    //      用它做阈值会误判永远到不了顶(实测 bug,曾导致功能完全失效)。
                    //   2. 方向:translation.y ≥ 0 或 velocity.y ≥ 0(下滑或静止)。
                    //      只有明显上滑(看下方内容)才拒绝,让 List 正常往下滚。
                    //
                    // 关键:不看位移/速度阈值。shouldRecognizeSimultaneouslyWith 首次被 UIKit
                    // 调用时(两个 gesture 都还在 .possible,或 ScrollView pan 刚 .began),
                    // translation 可能仍 ≈ 0、velocity 也未稳定 —— 加阈值会让首次返回 false,
                    // UIKit 随即让 List pan 独占,外层 SimultaneousDragGesture 进入 .failed,
                    // 后续位移再大也救不回来(本 gesture 已死)。这就是「List 可滚动时即使到顶
                    // 下滑手势也不生效」的根因;「无滚轮(contentSize ≤ bounds)时生效」是因为
                    // List pan 根本不会 began,没有 simultaneous 询问,外层无竞争者直接接管。
                    //
                    // 真正的「下滑幅度」把关交给 SimultaneousDragGesture 自身的 minimumDistance
                    // (= collapseDragThreshold = 40pt):用户慢速下滑位移不足 40pt 时 onChanged
                    // 不派发,collapseProgress 不变,手势被视为未激活,List 仍可继续滚动。
                    //
                    // 不读 collapseProgress:List 仅在 collapseProgress > collapseListVisibleThreshold(0.3)
                    // 时挂载(见上方 listInteractive 判定),闭包只在 List 已挂载时才会被调用 ——
                    // 避免闭包捕获 SwiftUI state 的时序问题。
                    allowSimultaneousWithScrollViewPan: { scrollView, pan in
                        guard scrollView.contentOffset.y <= 0.5 else { return false }
                        let t = pan.translation(in: scrollView)
                        let v = pan.velocity(in: scrollView)
                        return t.y >= 0 || v.y >= 0
                    }
                )
            )
            .accessibilityActions {
                if selectedBottomTab == .calendar {
                    if isWeekStripActive {
                        Button(String(localized: "a11y.previous_week")) {
                            shiftWeek(by: -1)
                        }
                        Button(String(localized: "a11y.next_week")) {
                            shiftWeek(by: 1)
                        }
                        if !isViewingCurrentPeriod {
                            Button(String(localized: "a11y.today_week")) {
                                jumpToToday()
                            }
                        }
                    } else {
                        Button(String(localized: "a11y.previous_month")) {
                            shiftPeriod(by: -1)
                        }
                        Button(String(localized: "a11y.next_month")) {
                            shiftPeriod(by: 1)
                        }
                    }
                }
            }
            .onChange(of: collapseProgress) { _, _ in
                evaluateExpandHintTrigger()
            }
            .onChange(of: selectedBottomTab) { _, _ in
                evaluateExpandHintTrigger()
            }
            .onChange(of: scenePhase) { _, newPhase in
                // 退后台/ inactive 时立即取消挂起的触发任务:`Task.sleep` 在后台仍计时,
                // 否则用户回到前台时 hint 已落盘却看不到动画,且永久不再显示。
                if newPhase != .active {
                    hintTriggerTask?.cancel()
                    hintTriggerTask = nil
                    if showExpandHint {
                        withAnimation(WarmAnimation.springFast) {
                            showExpandHint = false
                        }
                    }
                    // 首次语音试用 hint 同样取消;区别在它**不在展示时落盘**
                    // (§3.4d),回前台重新评估即可重现,与 ExpandHint 的
                    // 「展示即永久消失」语义不同。
                    firstTrialHintTask?.cancel()
                    firstTrialHintTask = nil
                    if showFirstTrialHint {
                        withAnimation(WarmAnimation.springFast) {
                            showFirstTrialHint = false
                        }
                    }
                } else {
                    // 回前台:反例 9,hint 重现。
                    evaluateFirstTrialHintTrigger()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .offset(y: listOffset)
        .opacity(listOpacity)
        // .contain:容器 identifier 不覆盖子元素的(同 VoiceTodoApp HomeRootView 处说明)。
        // 必须排在上面 .accessibilityActions 之后:写在 .contain 之前的 a11y 修饰符照旧下发给
        // 每个子元素(格子上才有「上个月/下个月」),写到之后只会落在容器上、子元素丢动作。
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(monthHomeContainerAccessibilityIdentifier)
        .task(id: CalendarRefreshKey(anchor: visibleMonthAnchor, todosRevision: store.todosRevision, revision: occurrenceRevision)) {
            // id 变化(todosRevision / occurrenceRevision / anchor 任一)→ 旧缓存已过期,标记 stale。
            // **不清空缓存**:列表在重查落回前继续用旧数据渲染,保住滚动位置、行不闪没
            // (清空的代价:Today/已完成分区瞬间塌缩 → 滚动偏移被钳回顶部,详见 calendarCacheStale 声明处)。
            // 统计读数由 `selectedDayStats()` 见 stale 标志走 store.todos 兜底分支读最新值,
            // 不吃旧数据(3280621 修的「删除当天唯一一条 todo,进度条卡 0/1;task 被取消则永久卡死」
            // 由标志位继续承担,不再牺牲列表连续性)。
            // task 被取消时本标志不会悬挂:false 只在新数据落地处写;取消意味着 id 又变了一次,
            // 重启本 task 的新实例已同步把它重新置 true。
            calendarCacheStale = true

            let startedAt = Date()
            if calendarLoadState == .error {
                calendarLoadState = .loading
            }
            let rangeDays = HomeCalendarState.monthDays(for: visibleMonthAnchor, calendar: calendar)
            guard let firstDay = rangeDays.first, let lastDay = rangeDays.last else {
                monthOccurrences = [:]
                completedUnscheduledByDay = [:]
                // 空缓存即本(退化)锚点的最终值,解除过期标记。
                calendarCacheStale = false
                calendarLoadState = store.todos.isEmpty ? .empty : .success
                VoiceTodoLog.store.warning("home.month_occurrences.load_skipped reason=no_month_days anchor=\(visibleMonthAnchor.ISO8601Format(), privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")
                return
            }
            do {
                let groupedOccurrences = try await store.groupedCalendarOccurrences(
                    from: firstDay,
                    to: lastDay,
                    calendar: calendar
                )
                guard !Task.isCancelled else {
                    VoiceTodoLog.store.debug("home.month_occurrences.load_cancelled start=\(firstDay.ISO8601Format(), privacy: .public) end=\(lastDay.ISO8601Format(), privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")
                    return
                }
                monthOccurrences = groupedOccurrences
                // 同时加载窗口外(完成于近 90 天之外)的已完成无安排任务,按用户日 dayKey 分桶。
                // 与 monthOccurrences 独立查询,失败只降级为空,不阻断月历渲染(详见
                // docs/completed-todos-performance.md Step 3c)。
                // 范围比月网格 firstDay..lastDay 两端各放宽 1 天,防 VoiceTodoDayStartHour > 0
                // 时用户日跨自然日导致边界天漏掉。
                let completedRangeStart = firstDay.addingTimeInterval(-86_400)
                let completedRangeEnd = lastDay.addingTimeInterval(86_400 * 2)
                do {
                    let completed = try await store.completedUnscheduled(
                        from: completedRangeStart,
                        to: completedRangeEnd
                    )
                    if Task.isCancelled { throw CancellationError() }
                    // dayKey 折算与 HomeCalendarState 完成态注入 fallback 共用单一来源
                    // (completedUnscheduledDayKey),防两处分桶口径各自漂移。
                    completedUnscheduledByDay = Dictionary(grouping: completed) { todo in
                        HomeCalendarState.completedUnscheduledDayKey(for: todo, calendar: calendar)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    VoiceTodoLog.store.error("home.completed_unscheduled.load_failed range_start=\(completedRangeStart.ISO8601Format(), privacy: .public) range_end=\(completedRangeEnd.ISO8601Format(), privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt)) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                    // 真实错误撞上取消(id 又变了一次):降级写 [:] 及其后的 stale=false/success
                    // 会写穿新 id 实例刚置好的 calendarCacheStale=true、清掉列表正在渲染的旧缓存,
                    // 按取消处理,状态交由重启后的新实例落定(保住 calendarCacheStale 声明处的不变量)。
                    if Task.isCancelled { throw CancellationError() }
                    completedUnscheduledByDay = [:]
                }
                // 两份缓存都已落到本 revision 的最新值(completedUnscheduled 失败的降级空表也算定型),
                // 解除过期标记。错误路径(calendarLoadState = .error)不清:列表已被错误视图替换,
                // 统计保持兜底读 store.todos 更安全。
                calendarCacheStale = false
                calendarLoadState = (store.todos.isEmpty && completedUnscheduledByDay.isEmpty) ? .empty : .success
                VoiceTodoLog.store.debug("home.month_occurrences.load_success start=\(firstDay.ISO8601Format(), privacy: .public) end=\(lastDay.ISO8601Format(), privacy: .public) dayBuckets=\(monthOccurrences.count) completedBuckets=\(completedUnscheduledByDay.count) todoCount=\(store.todos.count) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")
            } catch is CancellationError {
                VoiceTodoLog.store.debug("home.month_occurrences.load_cancelled start=\(firstDay.ISO8601Format(), privacy: .public) end=\(lastDay.ISO8601Format(), privacy: .public) durationMS=\(VoiceTodoLog.durationMS(since: startedAt))")
            } catch {
                calendarLoadState = .error
                VoiceTodoLog.store.error("home.month_occurrences.load_failed start=\(firstDay.ISO8601Format(), privacy: .public) end=\(lastDay.ISO8601Format(), privacy: .public) todoCount=\(store.todos.count) durationMS=\(VoiceTodoLog.durationMS(since: startedAt)) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
    }

    private func retryCalendarLoad() {
        occurrenceRevision += 1
    }

    // MARK: - Expand Month Hint(首次下拉展开引导)

    /// 评估下拉引导触发条件。
    ///
    /// 触发条件全部满足:calendar tab + collapseProgress > 0.5 + !hasShownExpandMonthHint
    /// → 等待 0.5s(让用户先感知折叠态)后显示 hint,同步标记 hasShownExpandMonthHint=true,永不重显。
    ///
    /// 条件不满足(切 tab / 离开折叠态):立即取消挂起任务,隐藏 hint。
    ///
    /// **为什么用 Task 而非 DispatchQueue.main.asyncAfter**:Task 可存入 @State 显式 cancel,
    /// 切 tab 时能立即停止调度;asyncAfter 不可取消,会延迟触发到不该出现的场景。
    ///
    /// **Task 内读 @State 语义**:本方法由 SwiftUI `.onChange` 触发,运行于 MainActor。
    /// 不带 `detached` 的 `Task { ... }` 继承当前 actor → 整个 Task 都在 MainActor,
    /// 因此 await 之后对 `selectedBottomTab` / `collapseProgress` / `hasShownExpandMonthHint` 的读取
    /// 是直接的主线程同步访问,无跨 actor 跳转。`@State` 的 wrappedValue 在 View 重 evaluate 时更新,
    /// Task 闭包捕获的是最新值——但仍需 `stillEligible` 二次确认,因为 0.5s sleep 窗口内可能已经发生
    /// 切 tab / 离开折叠态 / 退后台,这些会先 cancel Task(若 cancel 来得及)。
    private func evaluateExpandHintTrigger() {
        if isExpandHintEligible {
            // 已挂起或已显示:不重复调度
            guard hintTriggerTask == nil, !showExpandHint else { return }
            hintTriggerTask = Task {
                try? await Task.sleep(nanoseconds: ExpandHintMetrics.triggerDelayNano)
                // 切 tab / 离开折叠态 / 退后台都会 cancel 此 Task。
                if Task.isCancelled { return }
                // 二次防护:0.5s 窗口内可能已切 tab / 离开折叠态 / 退后台。
                // cancel 不保证立即中断 sleep,醒来后必须再次确认所有触发条件,
                // 否则会出现"切走 tab 后 hint 错误显示并永久落盘"。
                guard isExpandHintEligible else { return }
                hasShownExpandMonthHint = true
                withAnimation(WarmAnimation.springFast) {
                    showExpandHint = true
                }
                hintTriggerTask = nil
            }
        } else {
            // 离开触发态:取消挂起 + 隐藏已显示
            hintTriggerTask?.cancel()
            hintTriggerTask = nil
            if showExpandHint {
                withAnimation(WarmAnimation.springFast) {
                    showExpandHint = false
                }
            }
        }
    }

    /// hint 触发条件:calendar tab + 折叠态 + 未展示过。集中此处避免 evaluateExpandHintTrigger 内重复。
    private var isExpandHintEligible: Bool {
        selectedBottomTab == .calendar
            && collapseProgress > 0.5
            && !hasShownExpandMonthHint
    }

    // MARK: - First Voice Trial Hint(首次语音试用引导)

    /// hint 触发条件(§3.4c):pending 状态 + today tab + 无面板/弹层 + 输入入口可用。
    /// 注:`!coordinator.showConfirmSheet` 已被 `!isInputEntryDisabled` 覆盖
    /// (`isInputEntryBlockedByProcessing` 含 showConfirmSheet),显式保留是为可读性。
    private var isFirstTrialHintEligible: Bool {
        firstVoiceTrialRaw == FirstVoiceTrial.pending.rawValue
            && selectedBottomTab == .today
            && !showInputPanel
            && !coordinator.showConfirmSheet
            && !isInputEntryDisabled
    }

    /// 评估首次语音试用 hint 触发(§3.4d)。结构同 evaluateExpandHintTrigger:
    /// 可取消 Task + 延迟后二次 guard。触发入口共 6 个,缺一条就有对应失效场景:
    /// `.onAppear`(主路径:onboarding sheet 关闭后 HomeView 首挂)/
    /// `onChange(selectedBottomTab)`(反例 8)/ `onChange(showInputPanel)`(反例 6)/
    /// `onChange(showConfirmSheet)`(确认 sheet 关闭但未确认)/
    /// `onChange(isInputEntryDisabled)`(取消 ConfirmSheet 时 extraction
    /// 尚未收敛的场景,见挂载处 F1 注释)/
    /// `onChange(scenePhase)` 回前台(反例 9)。
    ///
    /// 与 ExpandHint 的关键差异:**不在展示时落盘**——落盘只发生在「完成」
    /// (revealConfirmedTodos)或「知道了」(handleFirstTrialGotIt)两个终点,
    /// 所以离开触发态只是隐藏,条件回来自动重现。
    private func evaluateFirstTrialHintTrigger() {
        if isFirstTrialHintEligible {
            // 已挂起或已显示:不重复调度
            guard firstTrialHintTask == nil, !showFirstTrialHint else { return }
            firstTrialHintTask = Task {
                try? await Task.sleep(nanoseconds: FirstVoiceTrialHintMetrics.triggerDelayNano)
                if Task.isCancelled { return }
                // 二次防护:0.4s 窗口内可能已切 tab / 开面板 / 起弹层 / 开始录音。
                guard isFirstTrialHintEligible else {
                    firstTrialHintTask = nil
                    return
                }
                withAnimation(WarmAnimation.springFast) {
                    showFirstTrialHint = true
                }
                firstTrialHintTask = nil
                // 会话级去重:5 入口会反复展示,漏斗分母只要会话级曝光(§3.6 口径 1)。
                if !didRecordHintShownThisSession {
                    didRecordHintShownThisSession = true
                    Telemetry.record(.firstVoiceTrial(stage: FirstVoiceTrialStage.hintShown))
                }
            }
        } else {
            // 离开触发态:取消挂起 + 隐藏已显示(不落盘,条件回来会重现)
            firstTrialHintTask?.cancel()
            firstTrialHintTask = nil
            if showFirstTrialHint {
                withAnimation(WarmAnimation.springFast) {
                    showFirstTrialHint = false
                }
            }
        }
    }

    /// 「知道了」:写 `.dismissed` 终态(永不重显)并收起 hint。
    private func handleFirstTrialGotIt() {
        firstVoiceTrialRaw = FirstVoiceTrial.dismissed.rawValue
        Telemetry.record(.firstVoiceTrial(stage: FirstVoiceTrialStage.dismissed))
        withAnimation(WarmAnimation.springFast) {
            showFirstTrialHint = false
        }
    }

    /// wow 后置 paywall(§3.5d):等庆祝 toast **播完**再弹。
    ///
    /// 延迟从 `UIConfig.toastDuration` 推导,不硬编码——带 action(「去看看」)的
    /// toast 时长翻倍(`ToastView.scheduleDismiss`),硬编码 2.0s 会在第 2 秒盖掉
    /// toast,用户根本来不及点「去看看」。必须在 `presentAddedToast` **之后**调用:
    /// `addedToastAction` 是那边才设置的。
    private func scheduleFirstWowPaywall() {
        firstWowPaywallTask?.cancel()
        let toastDuration = UIConfig.toastDuration * (addedToastAction != nil ? 2 : 1)
        let delaySeconds = toastDuration + 0.3
        firstWowPaywallTask = Task { @MainActor in
            // 同 evaluateFirstTrialHintTrigger 的惯用写法:try? 吞掉的只可能是
            // CancellationError,由下一行 isCancelled 显式处理。
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            if Task.isCancelled { return }
            // 二次守卫:延迟期间用户可能已点进详情页 / 重新开面板 / 再起 ConfirmSheet。
            guard !showInputPanel, !coordinator.showConfirmSheet, selectedTodo == nil else { return }
            coordinator.showPaywallAfterFirstWow()
        }
    }

    private func selectDay(_ day: Date) {
        let normalizedDay = calendar.startOfDay(for: day)
        withAnimation(WarmAnimation.springStandard) {
            selectedDate = normalizedDay
            visibleMonthAnchor = normalizedDay
            // 切日时折叠 unscheduled drawer:新日期的 unscheduled 列表不同,
            // 保持展开会让用户先看到旧列表动画切换,视觉跳跃;统一回到折叠态。
            unscheduledDrawerExpanded = false
        }
    }

    // MARK: - Input Panel

    /// 面板底部 padding 的单一来源：键盘弹起时推到键盘顶（keyboardHeight），
    /// 键盘未弹起时补一段 safe area inset 避开 home indicator。
    /// 合并成单一计算属性避免两个连续 .padding(.bottom, ...) 隐式互斥的阅读负担。
    private var panelBottomPadding: CGFloat {
        keyboardHeight + (keyboardHeight == 0 ? bottomSafeAreaInset : 0)
    }

    private var inputPanelOverlay: some View {
        ZStack(alignment: .bottom) {
            // 遮罩
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    // 两阶段关闭（键盘模式下）：
                    //   - 键盘弹起时第一次点：只收键盘，面板变矮但仍可见，输入内容保留
                    //   - 键盘已收起时再点：关面板
                    // 这样兼顾两种意图：
                    //   (1) 用户瞄准 send 按钮 tap 偏到遮罩——只丢键盘不丢内容，能继续找 send
                    //   (2) 用户明确放弃输入——连点两次外面就全收起来
                    // 录音模式没有键盘可收，直接关面板。
                    if isKeyboardMode {
                        if keyboardDismissStageTriggered {
                            // 已经触发过第一阶段（或兜底 timer 强制置位）→ 第二次点直接关面板
                            print("🔍 [DIAG] home.panel.mask_tapped action=close_panel (键盘模式：第二阶段关面板)")
                            closeInputPanel()
                        } else if keyboardHeight > 0 {
                            // 第一阶段：收键盘，置标志位防止后续 tap 再次走 dismissKeyboard 路径
                            print("🔍 [DIAG] home.panel.mask_tapped action=dismiss_keyboard (键盘弹起：第一阶段收键盘)")
                            keyboardDismissStageTriggered = true
                            dismissKeyboard()
                            scheduleKeyboardDismissFallback()
                        } else {
                            // 键盘本来就没弹（hardware keyboard / Stage Manager 等），直接关
                            print("🔍 [DIAG] home.panel.mask_tapped action=close_panel (键盘未弹起：直接关面板)")
                            closeInputPanel()
                        }
                    } else {
                        print("🔍 [DIAG] home.panel.mask_tapped action=close_panel (录音模式：关面板)")
                        closeInputPanel()
                    }
                }
                .transition(.opacity)

            // 面板：用 .padding(.bottom, keyboardHeight) 让其整体跟随键盘推上，
            // 否则 .overlay(alignment: .bottom) 的内容会被键盘挡住（提交按钮看不到）。
            BottomInputPanelView(
                isKeyboardMode: $isKeyboardMode,
                inputText: $panelInputText,
                isRecording: coordinator.isRecording,
                transcript: coordinator.transcript,
                isFallbackMode: isFallbackMode,
                onClose: { closeInputPanel() },
                onModeChange: { switchInputPanelMode(toKeyboard: $0) },
                onSendText: { text in handlePanelSend(text: text) },
                onStopRecordingForProcessing: { handlePanelSend(text: "") }
            )
            // 强制按内容大小（垂直方向），不被 ZStack 里的 Color.black.ignoresSafeArea
            // 反向撑大。没有这行，BottomInputPanelView 会跟 ZStack 同高（=屏幕全屏），
            // 加上 padding 后超出屏幕飞到顶部。
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, panelBottomPadding)
            // 诊断：用 iOS 17+ onGeometryChange（不通过 GeometryReader，不影响 layout）
            // 跟踪面板 frame，定位"超出屏幕"问题。
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                #if DEBUG
                print("🔍 [DIAG] panel.frame_global minY=\(newFrame.minY) height=\(newFrame.height) maxY=\(newFrame.maxY) keyboardHeight=\(keyboardHeight) panelBottomPadding=\(panelBottomPadding)")
                #endif
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        // 必须忽略所有 safe area region（包括 .keyboard），让 ZStack 在键盘弹起时也不缩小：
        //   - 若只忽略 .container（home indicator）不忽略 .keyboard：键盘弹起时 ZStack 底部
        //     被推到键盘顶（如 539），同时 .padding(.bottom, keyboardHeight=335) 又把 view
        //     再推 335pt，view 顶部跑到屏幕外（minY=-147），面板和键盘之间出现 335pt 空白间隙。
        //   - 忽略 .all（含 .keyboard）：ZStack 底部始终对齐屏幕底（874），padding 推 view
        //     上去 keyboardHeight 让 BottomInputPanelView 底部贴键盘顶，无间隙也不飞屏。
        // .ignoresSafeArea(edges: .bottom) 等同于 .ignoresSafeArea(.all, edges: .bottom)。
        //
        // 副作用补偿：键盘未弹（keyboardHeight=0）时 ZStack 贴屏幕底，BottomInputPanelView
        // 内部的 panelInternalBottomPadding（22pt）不足以避开 home indicator（≈34pt），面板内容会侵入。
        // 此时通过 panelBottomPadding（见上）额外补一段 safe area 高度的 padding；
        // 键盘弹起后由 keyboardHeight 推上去，无需补偿。
        //
        // 顺序契约：`.background` modifier 应用在 `.ignoresSafeArea` 之前，
        // 意味着 background 内的 GeometryReader 读到的是 ignore 之前的 safeAreaInsets（含 home indicator）。
        // SwiftUI modifier 是链式后置包装，`.background` 的内容位于链中「未 ignore」的视图上下文中。
        // 这是一个隐式契约——若未来 iOS 版本改变 modifier 应用语义，需重新验证。
        // iPad 等无 home indicator 设备天然返回 0，SwiftUI 对 @State 相等赋值不会触发额外渲染。
        .background(
            BottomSafeAreaReader { inset in
                bottomSafeAreaInset = inset
            }
        )
        .ignoresSafeArea(edges: .bottom)
        .zIndex(100)
        // 监听键盘事件：弹起时记录高度推面板上移；收回时清零。
        // 用 willShow/willHide（不是 did）让动画与系统键盘同步，避免滞后感。
        // 动画 duration/curve 优先读取通知 userInfo 中的系统值，缺省时退回默认（键盘动画兜底）。
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
                VoiceTodoLog.ui.warning("home.keyboard.will_show missing frame userInfo")
                return
            }
            // 诊断：iOS 26 模拟器疑似返回异常 frame（如整屏高度），让 panelBottomPadding 过大
            // 把面板推到屏幕顶端。打印 frame 实际值 + 屏幕高度对比，定位是 keyboard通知 bug
            // 还是 padding 计算 bug。
            // 注意： UIScreen.main 在 iOS 16+ 已弃用，用 connectedScenes 取 window scene 的屏高。
            // 多 window 场景（iPad / Stage Manager）下取所有 foregroundActive scene 的最大屏高
            // 作为 clamp 上限基准——clamp 只用作异常 frame 兜底，取最大值保证不会把正常键盘误 clamp 矮。
            // 真实单 window 设备（iPhone）只有一个 foregroundActive scene，等价原行为。
            let activeScenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
            let screenHeight = activeScenes.map { $0.screen.bounds.height }.max() ?? frame.height
            #if DEBUG
            print("🔍 [DIAG] home.keyboard.will_show frame=\(frame) screenHeight=\(screenHeight) frame.height=\(frame.height) origin.y=\(frame.origin.y)")
            #endif
            // 保底 clamp：键盘高度不可能超过屏幕高度的 70%。超过说明是异常值
            // （iOS 26 模拟器某些版本返回整个 UIWindow 的 frame）。用 origin.y 反推真实高度：
            // 键盘顶部 = 屏幕底 - 键盘高度 = origin.y（在屏幕坐标系下）。
            let resolvedHeight = (frame.origin.y > 0 && frame.origin.y < screenHeight)
                ? (screenHeight - frame.origin.y)
                : min(frame.height, screenHeight * 0.7)
            withAnimation(keyboardAnimation(from: note)) {
                keyboardHeight = resolvedHeight
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            // 收到 keyboardWillHide → dismissKeyboard 已成功生效，作废兜底 timer 避免竞态窗口误触发
            keyboardDismissFallbackTask?.cancel()
            withAnimation(keyboardAnimation(from: note)) {
                keyboardHeight = 0
            }
        }
    }

    private func openVoiceInputPanel() {
        guard !isInputEntryDisabled else { return }
        inputPanelResetTask?.cancel()
        keyboardDismissFallbackTask?.cancel()
        // 自增 epoch：让上一会话残留的异步比对 task（fallback timer）即使 cancel 信号未及时送达，
        // 比对时也能识别"已进入新会话"而短路退出。
        // 用 += 而非 &+=：Int 在 app 生命周期内不可能溢出（每次 open +1，需 9×10^18 次才溢出），
        // 万一溢出应 trap 而非静默回绕（项目原则：错误显式传播）。
        panelSessionEpoch += 1
        panelInputText = ""
        // 复位两阶段标志 + fallback 信号：上次会话残留的 true 会让本次首点直接关面板
        keyboardDismissStageTriggered = false
        // 复位 keyboardHeight：上次会话非正常退出（后台挂起后回来 / overlay 销毁错过
        // keyboardWillHide）可能残留 >0，让本次首点误走「键盘弹起」分支浪费一次 tap。
        // onChange(of: showInputPanel) 只在关闭时归零，打开时这里显式重置。
        keyboardHeight = 0
        // 复位 fallback 标志：本次是主动打开录音，不是 fallback 触发的键盘模式。
        isFallbackMode = false
        // 复位录音失败 fallback 信号（注意与 keyboardDismissStageTriggered 不同对象）：
        // 上次 Action Button / 面板外识别失败可能留下陈旧的 true，若不复位，
        // onChange 不会再次触发（值未变化），本次录音失败时无法自动切键盘。
        coordinator.voiceInputFallbackToKeyboard = false
        withAnimation(WarmAnimation.springSmooth) {
            showInputPanel = true
            isKeyboardMode = false
        }
        startRecordingForInputPanel()
    }

    /// Intent (Spotlight/Action Button) 触发录音时的 panel 展开 + 录音启动。
    ///
    /// 与 `openVoiceInputPanel`(圆形按钮路径)的差异:
    /// - 不调 `startRecordingForInputPanel` 的二次权限检查(VoiceTodoApp.handleActionButtonLaunch 已检查过)
    /// - 不走 `isInputEntryDisabled` 守卫(intent 是用户主动行为,不应被 processing 状态阻塞)
    /// - 等 panel 展开动画完成后再调 coordinator.handleActionButtonLaunch,
    ///   避免录音 UI 抖动(BottomInputPanel 还在展开过程中就开始录音,会让波形/停止按钮闪现)
    ///
    /// coordinator.handleActionButtonLaunch 内部的保护:
    /// - ConfirmSheet 已开时不重启录音(`guard !showConfirmSheet`)
    /// - 60 秒静默录音全程 await,期间用户手动点停止会令 isAutoProcessing=false,
    ///   `handleActionButtonLaunch` 在 await 完成后据此早退。
    /// - 权限在 ~466ms 窗口内被撤销(VoiceTodoApp 已检查过 → 这里 sleep → 这里再调):
    ///   `coordinator.startRecording` 会捕获 `voiceInput.startRecording()` 抛出的错误并返回 false,
    ///   `handleActionButtonLaunch` 据 `didStart == false` 早退,不会静默吞失败。
    ///
    /// 本方法的 Task 存入 `intentRecordingLaunchTask`,在 onDisappear / 重新触发时 cancel,
    /// 防止 view 销毁后仍启动录音(对齐 inputPanelPermissionTask 等其他 Task 的生命周期)。
    private func expandPanelForIntentRecording() {
        // 取消上一次未完成的 intent 启动 Task(连续两次 Action Button 触发的竞态)。
        intentRecordingLaunchTask?.cancel()
        // 复位动作与 openVoiceInputPanel 完全对齐,确保「销毁→重建」与「open→close」状态等价。
        inputPanelResetTask?.cancel()
        keyboardDismissFallbackTask?.cancel()
        // 自增 epoch:让上一会话残留的 fallback 比对 task 识别「已进入新会话」并短路退出。
        panelSessionEpoch += 1
        panelInputText = ""
        // 复位两阶段标志 + keyboardHeight:上次会话非正常退出可能残留非零值,
        // 让本次首点误走「键盘弹起」分支浪费一次 tap。
        keyboardDismissStageTriggered = false
        keyboardHeight = 0
        // 复位 fallback 标志 + 录音失败 fallback 信号,与 openVoiceInputPanel 完全一致。
        isFallbackMode = false
        coordinator.voiceInputFallbackToKeyboard = false
        withAnimation(WarmAnimation.springSmooth) {
            showInputPanel = true
            isKeyboardMode = false
        }
        intentRecordingLaunchTask = Task { @MainActor in
            // Spring 动画 ≈ 350ms,留 450ms 余量保证 BottomInputPanel 完全展开后再起录音。
            // 此 Task 存到 intentRecordingLaunchTask,被 cancel 时(进入新会话 / 页面离场)
            // Task.sleep 抛 CancellationError,直接退出,不再调 handleActionButtonLaunch。
            do {
                try await Task.sleep(nanoseconds: 450_000_000)
            } catch {
                VoiceTodoLog.ui.warning("home.intent_panel_expand.cancelled")
                return
            }
            // sleep 后再次校验 view 仍可见且 panel 仍是展开的语音模式,
            // 防止极端场景(用户在 450ms 内手动关面板 / 切到键盘模式)下仍启动录音。
            // 用 info 而非 warning —— 用户主动切换键盘属于正常操作,不是异常。
            guard !Task.isCancelled, showInputPanel, !isKeyboardMode else {
                VoiceTodoLog.ui.info("home.intent_panel_expand.aborted reason=panel_state_changed")
                return
            }
            await coordinator.handleActionButtonLaunch()
        }
    }

    private func startRecordingForInputPanel() {
        // 拦截:用户在 onboarding 跳过权限且未拿到授权 → 弹二次引导 sheet。
        // 不直接抛 toast —— Onboarding 的 Skip 是低门槛出口,这里再给一次挽回机会。
        if permissionManager.hasSkippedInOnboarding && !permissionManager.allPermissionsGranted {
            showVoicePermissionReprompt = true
            return
        }
        performRecordingWithPermissionCheck()
    }

    /// `startRecordingForInputPanel` 和 `handleRepromptAllow` 共用的权限检查 + 录音启动流程。
    /// 抽出来避免两处复制大段 task body。
    private func performRecordingWithPermissionCheck() {
        inputPanelPermissionTask?.cancel()
        inputPanelPermissionTask = Task { @MainActor in
            let readiness = await permissionManager.ensureVoicePermissionsBeforeRecording()
            guard !Task.isCancelled, showInputPanel, !isKeyboardMode else { return }

            if readiness == .granted {
                guard !isInputEntryDisabled else {
                    withAnimation(WarmAnimation.springSmooth) {
                        showInputPanel = false
                    }
                    scheduleDeferredPanelStateReset()
                    return
                }
                // 用返回值判断录音是否真正起来——不要读 coordinator.isRecording，
                // 那是 Combine 绑定 (.receive(on: .main))，await 后还在 pending，
                // 会把已起来的录音误判成 no_op 并切键盘（日志里的 fallback=keyboard）。
                let didStart = await coordinator.startRecording()
                guard !Task.isCancelled, showInputPanel else { return }
                guard didStart else {
                    // startRecording 没抛但录音未真正起来（音频会话/识别器边界场景，
                    // 例如模拟器缺 Siri asset）。回退到键盘模式让用户继续输入。
                    VoiceTodoLog.ui.warning("home.input_panel.start_recording_no_op fallback=keyboard")
                    // no_op 路径属于 fallback 触发：置位 isFallbackMode 显示 banner + retry 按钮。
                    // 否则 isFallbackMode 残留上一轮值（手动切键盘后被关掉仍是 false / 旧 fallback 残留 true），
                    // 误导用户「麦克风坏了」或反之不显示 retry。
                    isFallbackMode = true
                    withAnimation(WarmAnimation.springSmooth) {
                        isKeyboardMode = true
                    }
                    return
                }
                guard !Task.isCancelled, showInputPanel, !isKeyboardMode, !isInputEntryBlockedByProcessing else {
                    // didStart=true 表示录音已起来过。这里无条件 cancelRecording，
                    // coordinator.cancelRecording 内部 guard 读同步 voiceInput.isRecording
                    // （非 Combine 绑定的 coordinator.isRecording），不会误 cancel 已停止的录音。
                    coordinator.cancelRecording()
                    return
                }
            } else {
                // 权限未授予也属于 fallback 触发：置位 isFallbackMode 与 no_op 路径保持一致，
                // 让 banner 解释麦克风不可用并提供 retry。
                isFallbackMode = true
                isKeyboardMode = true
                coordinator.showVoicePermissionRequiredToast()
            }
        }
    }

    /// 用户在二次引导 sheet 点「Allow Access」→ 关 sheet,重走权限检查流程。
    /// `ensureVoicePermissionsBeforeRecording` 会触发系统权限弹窗;成功后自动清掉
    /// `hasSkippedInOnboarding`,所以不会再次进入 reprompt 分支。
    private func handleRepromptAllow() {
        showVoicePermissionReprompt = false
        performRecordingWithPermissionCheck()
    }

    /// 用户在二次引导 sheet 点「Not now」→ 关 sheet,切键盘 fallback + 显示 toast。
    /// 行为与系统权限被拒绝的路径保持一致。
    private func handleRepromptDismiss() {
        showVoicePermissionReprompt = false
        isFallbackMode = true
        withAnimation(WarmAnimation.springSmooth) {
            isKeyboardMode = true
        }
        coordinator.showVoicePermissionRequiredToast()
    }

    private func switchInputPanelMode(toKeyboard keyboardMode: Bool) {
        inputPanelResetTask?.cancel()
        keyboardDismissFallbackTask?.cancel()
        keyboardDismissStageTriggered = false
        if keyboardMode {
            inputPanelPermissionTask?.cancel()
            // 外层 if 不是冗余：cancelRecording 内部 guard 会生成 flowID/打日志，
            // 键盘模式正常情况下录音未启动，避免每次切换都触发无意义调用。
            if coordinator.isRecording {
                coordinator.cancelRecording()
            }
            withAnimation(WarmAnimation.springSmooth) {
                isKeyboardMode = true
            }
        } else {
            panelInputText = ""
            // 切回录音模式 = 用户主动放弃键盘输入，复位 fallback 标志。
            // 若本次录音再次失败，coordinator 会重新触发 fallback 并置 true。
            isFallbackMode = false
            // 切回录音模式时主动收键盘（同 closeInputPanel 的根因）。
            dismissKeyboard()
            withAnimation(WarmAnimation.springSmooth) {
                isKeyboardMode = false
            }
            startRecordingForInputPanel()
        }
    }

    private func closeInputPanel() {
        inputPanelPermissionTask?.cancel()
        inputPanelPermissionTask = nil
        keyboardDismissFallbackTask?.cancel()
        // 外层 if 不是冗余：cancelRecording 内部 guard 会生成 flowID/打日志，
        // 关闭时若录音未启动（权限被拒等），避免触发无意义调用。
        if coordinator.isRecording {
            coordinator.cancelRecording()
        }
        // 主动收键盘：UIKit UITextView 的 firstResponder 不响应 SwiftUI @State 变化，
        // 必须显式 endEditing，否则键盘会停留在已关闭的面板上。
        dismissKeyboard()
        // keyboardHeight 与 showInputPanel 在同一 withAnimation 内一起动画，
        // 避免 padding 瞬变 + 面板缓动造成的「跳一下」错位。
        // onChange(of: showInputPanel) 兜底归零，此处不必显式置零。
        withAnimation(WarmAnimation.springSmooth) {
            showInputPanel = false
        }
        scheduleDeferredPanelStateReset()
    }

    private func handlePanelSend(text: String) {
        // 诊断日志（print 保证 Xcode console 100% 看到，OSLog info 默认会被过滤）：
        // 用户反馈"输入后提交信息消失"，需确认 text/isKeyboardMode 是否真的进入此函数。
        print("🔍 [DIAG] home.panel.send_received text='\(text)' isKeyboardMode=\(isKeyboardMode) isRecording=\(coordinator.isRecording)")
        inputPanelPermissionTask?.cancel()
        inputPanelPermissionTask = nil
        keyboardDismissFallbackTask?.cancel()
        if isKeyboardMode {
            // 键盘模式正常情况下录音未启动（switchInputPanelMode 已处理取消），
            // 这里只兜底竞态——保留 if 防止每次发送都触发 cancelRecording 的内部日志噪音。
            if coordinator.isRecording {
                coordinator.cancelRecording()
            }
            manualInputTask?.cancel()
            manualInputTask = actions.submitManualInput(text)
        } else if coordinator.isRecording {
            stopAndProcessTask?.cancel()
            stopAndProcessTask = Task { @MainActor in
                withAnimation(WarmAnimation.springSmooth) {
                    isProcessing = true
                }
                await coordinator.stopRecordingAndProcess()
                // 注：注释曾描述"用户可能在 await 期间重开面板启动新录音"竞态，但实际已被
                // startRecordingForInputPanel 的 `!isInputEntryBlockedByProcessing` guard
                // （含 isProcessing）拦截——处理期间无法启动新录音。
                // 原 `!showInputPanel` guard 冗余且有害（面板关闭时会让 isProcessing 卡住），
                // 故删除。此处只需检查任务是否被取消。
                guard !Task.isCancelled else { return }
                withAnimation(WarmAnimation.springSmooth) {
                    isProcessing = false
                }
            }
        } else {
            // 录音模式但录音未启动（权限/竞态/系统中断）—— 不静默吞掉，记日志并提示用户。
            VoiceTodoLog.ui.warning("home.input_panel.send_skipped reason=not_recording isKeyboardMode=\(self.isKeyboardMode)")
            coordinator.showToast(message: ErrorMessages.recordingNotActive, style: .warning)
        }
        // 与 closeInputPanel 同根因：overlay 即将移除，UIKit firstResponder 不主动释放就会
        // 错过 keyboardWillHide。dismissKeyboard + onChange(of: showInputPanel) 兜底归零。
        dismissKeyboard()
        withAnimation(WarmAnimation.springSmooth) {
            showInputPanel = false
        }
        scheduleDeferredPanelStateReset()
    }

    /// 400ms 后如果面板没被重开，重置 panelInputText / isKeyboardMode / 两阶段标志。
    /// 用 delay 是为了让用户在快速关闭→重开时不会看到内容闪一下被清空。
    private func scheduleDeferredPanelStateReset() {
        inputPanelResetTask?.cancel()
        inputPanelResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, !showInputPanel else { return }
            panelInputText = ""
            isKeyboardMode = false
            keyboardDismissStageTriggered = false
            isFallbackMode = false
        }
    }

    /// dismissKeyboard 后的兜底：若 `dismissFallbackDeadline` 后 keyboardHeight 仍 > 0，
    /// 说明 resignFirstResponder 没有触发 keyboardWillHide（no-op 场景：
    /// first responder 不是 FocusableUITextView / 被系统 Alert 抢焦点等），
    /// 此时强制 keyboardDismissStageTriggered=true，让下一次 tap 直接走 closeInputPanel，
    /// 避免用户被困在「点遮罩只调 dismissKeyboard no-op，永远进不了第二阶段」的死锁。
    private func scheduleKeyboardDismissFallback() {
        // 350ms 取值依据：
        //   - 下界：iOS keyboardWillHide 通知在 resignFirstResponder 后约 1 个 runloop（~16ms）发出，
        //     350ms 留 ~20 倍余量吸收主线程卡顿 / SwiftUI 渲染排队。
        //   - 上界：人类感知「双击」的最小间隔约 300-500ms（Apple DoubleTap 间隔 250-300ms），
        //     350ms 在多数用户的「第一次 tap 收键盘 → 第二次 tap 关面板」节奏内，
        //     即使用户略快也会被 stageTriggered 直接 close，不会卡在死循环。
        // 没有更短的「正确」值——iOS 没有提供「first responder 是否成功 resign」的同步 API。
        let dismissFallbackDeadline: UInt64 = 350_000_000
        keyboardDismissFallbackTask?.cancel()
        let snapshot = keyboardHeight
        let snapshotEpoch = panelSessionEpoch
        keyboardDismissFallbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: dismissFallbackDeadline)
            // 面板已关闭（closeInputPanel / handlePanelSend / onChange(of: showInputPanel) 都会取消本 task；
            // 但为防 cancel 信号未送达 / Task 正好在 sleep 退出时被替换的极小竞态，再读一次 showInputPanel）。
            // epoch 校验：若期间 openVoiceInputPanel 已自增（用户重开面板），即便 keyboardHeight
            // 恰好相同也短路退出，彻底消除跨会话 TOCTOU。
            guard !Task.isCancelled, showInputPanel, panelSessionEpoch == snapshotEpoch else { return }
            // 键盘仍未收起 → 视为 dismissKeyboard no-op，强制推进到第二阶段
            if keyboardHeight == snapshot, snapshot > 0 {
                keyboardDismissStageTriggered = true
            }
        }
    }

    /// 主动释放 firstResponder 收键盘。封装成方法以消除三处 close/switch/send 路径的重复调用。
    /// UIKit 的 UITextView 不响应 SwiftUI @State 变化，必须显式 endEditing。
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }

    /// 从键盘通知 userInfo 读取系统动画 duration/curve，缺省时退回 KeyboardAnimation 兜底。
    /// 不直接硬编码 0.25 easeOut——iOS 26 系统键盘动画常为 spring 且时长可变，
    /// 与系统值对齐才能避免「面板跑得快、键盘跑得慢」的错位。
    private func keyboardAnimation(from note: Notification) -> Animation {
        let userInfo = note.userInfo ?? [:]
        let rawDuration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double)
            ?? HomeKeyboardAnimation.fallbackDuration
        // 防 0/负值：硬件键盘断开或 stage manager 场景下 userInfo 可能给 0.0，
        // SwiftUI .easeInOut(duration: 0) 行为未定义，clamp 到最小 0.05s 保证可观测动画。
        let duration = max(rawDuration, HomeKeyboardAnimation.minDuration)
        let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
            ?? UIView.AnimationCurve.easeInOut.rawValue
        let curve = UIView.AnimationCurve(rawValue: curveRaw) ?? .easeInOut
        // UIView.AnimationCurve 与 SwiftUI.Animation 没有直接桥接，这里用与系统键盘近似的
        // timingCurve + duration 还原：easeInOut → SwiftUI 默认 easeInOut；其它曲线退回同曲线近似。
        // 未知曲线值（@unknown default）一律退回 easeInOut，避免假还原。
        switch curve {
        case .easeInOut:
            return .easeInOut(duration: duration)
        case .easeIn:
            return .easeIn(duration: duration)
        case .easeOut:
            return .easeOut(duration: duration)
        case .linear:
            return .linear(duration: duration)
        @unknown default:
            return .easeInOut(duration: duration)
        }
    }

    // MARK: - Actions

    private func startEntranceAnimation() {
        if !hasStartedEntranceAnimation {
            // 语义今天的自然日 0 点——口径与 @State selectedDate 初值一致。
            // startHour>0 时凌晨属于前一用户日，于是选中"昨天"，符合 DayClock 心智。
            let today = semanticToday
            selectedDate = today
            visibleMonthAnchor = today
            hasStartedEntranceAnimation = true
        }

        withAnimation(WarmAnimation.springEntrance.delay(0.1)) {
            headerOffset = 0
            headerOpacity = 1
        }

        withAnimation(WarmAnimation.springEntrance.delay(0.25)) {
            listOffset = 0
            listOpacity = 1
        }
    }

    /// 动效减弱时返回 nil,关闭 SwiftUI 隐式动画。沿用 OnboardingView 同名 helper 风格。
    private func motionAnim(_ animation: Animation) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// 翻月：按月向前/向后。
    private func shiftPeriod(by value: Int) {
        guard let newAnchor = calendar.date(byAdding: .month, value: value, to: visibleMonthAnchor) else {
            return
        }
        let normalizedAnchor = HomeCalendarState.startOfMonth(for: newAnchor, calendar: calendar)
        withAnimation(WarmAnimation.springStandard) {
            visibleMonthAnchor = normalizedAnchor
            selectedDate = normalizedAnchor
        }
    }

    /// 翻周:折叠态(WeekStripCard 可见)下左右滑触发。
    /// selectedDate 移 7 天;若跨月,同步 visibleMonthAnchor 到新周所在月,
    /// 让下拉展开月网格时看到新周所在月(避免 selectedDate 已到 9 月但网格仍显示 8 月)。
    /// 同月内切周不动 visibleMonthAnchor:月网格 42 格不重 layout,视觉更稳。
    /// 与 shiftPeriod 共用 WarmAnimation.springStandard,左右滑切换时间区间的动效一致。
    private func shiftWeek(by value: Int) {
        guard let newDate = calendar.date(byAdding: .day, value: value * 7, to: selectedDate) else {
            return
        }
        let newMonthAnchor = HomeCalendarState.startOfMonth(for: newDate, calendar: calendar)
        withAnimation(WarmAnimation.springStandard) {
            selectedDate = newDate
            if !calendar.isDate(newMonthAnchor, equalTo: visibleMonthAnchor, toGranularity: .month) {
                visibleMonthAnchor = newMonthAnchor
            }
        }
    }

    private func jumpToToday() {
        // 语义今天的自然日 0 点——口径与 @State selectedDate 初值一致。
        let today = semanticToday
        withAnimation(WarmAnimation.springStandard) {
            selectedDate = today
            visibleMonthAnchor = today
            // 不设 selectedBottomTab——日历里"今天"按钮只让月历跳到今天位置，
            // 不切底部 tab。底部 tab 切"今日"时 onChange 会调此方法设 selectedDate。
        }
    }

    /// 改日期后的提示文案种类。
    private enum RescheduleToast {
        case today, tomorrow, pickedDate
    }

    /// 把任务挪到指定自然日(2026-12):月历长按「移到今天 / 移到明天 / 选日期…」与拖放到日期格共用。
    ///
    /// - 保留钟点(`TodoDueDateShifter.onDay`)和原 `timeBucket`;跨天事件整体平移、跨度不变
    ///   (同 `moveTodoToTomorrow`)。清掉模糊时间提示(dueHint),免得「明天」之类的旧提示与新日期矛盾。
    /// - 成功 toast 带「撤销」,点了恢复原来的日期 / 钟点 / 时段 / 提示 / 跨天结束日。
    ///
    /// 取代原 `assignTodoToDate`(拖放落点):那个强制清钟点、按工作集 `store.todos` 查找
    /// (窗口外的任务会静默失败),也不平移跨天事件。抽屉里拖出来的任务本来就没有日期和钟点,
    /// 换成这里后行为不变;新开放的「从月历事件条拖到另一天」需要保留钟点。
    ///
    /// **依赖契约**:与 `moveTodoToTomorrow` 相同(TodoDetailUpdate 里 title / detail / recurrenceRule
    /// 显式传回原值,category / priority / reminderOffsetMinutes 传 nil = 保留)。
    private func moveTodo(_ todoId: UUID, toDay day: Date, toast: RescheduleToast) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项(月历显示的可能是窗口外的日子)
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.move_to_day.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        // 拖回原来那天(或选了原日期)= 什么都不做,不弹「已挪到」的误导提示。
        if let due = todo.dueDate, calendar.isDate(due, inSameDayAs: day) { return }
        let message: String
        switch toast {
        case .today:
            message = String(format: String(localized: "home.moved_to_today"), todo.title)
        case .tomorrow:
            message = String(format: String(localized: "home.moved_to_tomorrow"), todo.title)
        case .pickedDate:
            message = String(format: String(localized: "home.assigned_to_date"),
                             todo.title, TodoRelativeDateFormatter.format(calendar.startOfDay(for: day)))
        }
        do {
            try coordinator.updateTodoDetail(todoId, update: rescheduleUpdate(for: todo, toDay: day))
            occurrenceRevision += 1
            coordinator.showToast(
                message: message,
                style: .success,
                actionTitle: String(localized: "common.undo"),
                action: { restoreSchedule(of: todo) }
            )
        } catch {
            VoiceTodoLog.store.error("home.move_to_day.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// 便利贴清单收起以后才写库(docs/overdue-sticky-note-task.md)。没点移动就关掉的,ids 是空的。
    private func moveOverduePicks() {
        let ids = overduePickedIDs
        overduePickedIDs = []
        guard !ids.isEmpty else { return }
        moveTodosToToday(ids)
    }

    /// 把清单里勾的任务一次移到今天。逐条写库,口径和单条 `moveTodo` 一样(保留钟点 / 时段,
    /// 跨天整段平移;每移一件复盘「推迟」记一次,撤销不抹)。
    /// - 全移成:今天收起便利贴,提示「已把 N 件挪到今天」带「撤销」。
    /// - 有没移成的:报错,便利贴留着,可以再点一次;已经移成的不退回。
    private func moveTodosToToday(_ ids: [UUID]) {
        let today = semanticToday
        var moved: [TodoItemData] = []
        var failed = false
        for id in ids {
            // 清单开着的时候,小组件可能已经把它划掉了。
            guard let todo = store.findTodo(by: id), !todo.isCompleted, todo.abandonedAt == nil else { continue }
            // 已经在今天的不动、不计数——与单条 moveTodo 同一条规则。清单是 modal,App 内走不到这里;
            // Siri / 快捷指令在清单开着时把某条挪到今天才会命中(用户 2027-01-01 拍板补上)。
            if let due = todo.dueDate, calendar.isDate(due, inSameDayAs: today) { continue }
            do {
                try coordinator.updateTodoDetail(id, update: rescheduleUpdate(for: todo, toDay: today))
                moved.append(todo)
            } catch {
                failed = true
                VoiceTodoLog.store.error("home.move_overdue.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        if !moved.isEmpty { occurrenceRevision += 1 }
        // 有没移成的:报错,便利贴留着,可以再点一次。
        guard !failed else {
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
            return
        }
        guard !moved.isEmpty else { return }
        overdueNoteHiddenDay = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
        HapticFeedback.success()
        coordinator.showToast(
            message: String(format: String(localized: "home.overdue.moved_all"), moved.count),
            style: .success,
            actionTitle: String(localized: "common.undo"),
            action: {
                moved.forEach { restoreSchedule(of: $0) }
                overdueNoteHiddenDay = ""
            }
        )
    }

    /// 把 `todo` 挪到 `day` 的完整更新:保留钟点 / 时段 / 重复规则,跨天事件整体平移,清掉 dueHint。
    private func rescheduleUpdate(for todo: TodoItemData, toDay day: Date) -> TodoDetailUpdate {
        let newDueDate = TodoDueDateShifter.onDay(
            day,
            originalDue: todo.dueDate,
            hasDueTime: todo.hasDueTime,
            calendar: calendar
        )
        return TodoDetailUpdate(
            title: todo.title,
            detail: todo.detail,
            category: nil,
            priority: nil,
            dueDate: newDueDate,
            hasDueTime: todo.hasDueTime,
            timeBucket: todo.timeBucket,
            // 空字符串会被规范化为 nil，确保旧 hint（如"明天"）不与新 dueDate 矛盾。
            dueHint: "",
            // 保留原重复规则：TodoDetailUpdate 是完整替换语义，传 nil 会清除规则。
            // (月历菜单 / 拖动都不处理重复任务;抽屉拖放沿用原语义。)
            recurrenceRule: todo.recurrenceRule,
            eventEndDate: todo.dueDate.flatMap { originalDue in
                TodoSpan.shiftedEnd(
                    originalDue: originalDue,
                    originalEnd: todo.eventEndDate,
                    newDue: newDueDate,
                    calendar: calendar
                )
            }
        )
    }

    // MARK: - 稍后大任务,一次只拿一步(docs/later-one-step-task.md)

    /// 原任务和拿出来的那一步只露一个。列表、月历格子、进度条、过期汇总共用。
    private var hiddenLaterStepIDs: Set<UUID> {
        LaterSteps.hiddenIDs(
            in: store.todos,
            today: semanticToday,
            stillInPlace: deferredCompletionIDs,
            calendar: calendar
        )
    }

    private var laterStepActions: LaterStepActions? {
        guard reviewStore != nil else { return nil }
        return LaterStepActions(
            session: laterStepSession,
            badges: LaterSteps.badges(in: store.todos),
            toggle: { toggleLaterSteps(of: $0) },
            split: { splitLaterTodo($0, wantsAlternative: $1) },
            take: { takeLaterStep(at: $1, of: $0) },
            moveToToday: { todo in
                laterStepSession.close()
                moveTodo(todo.id, toDay: semanticToday, toast: .today)
            }
        )
    }

    private func toggleLaterSteps(of todo: TodoItemData) {
        if laterStepSession.openID == todo.id {
            laterStepSession.close()
        } else if let plan = LaterStepPlan(raw: todo.stepPlanRaw), plan.isSmall || plan.nextIndex != nil {
            // 拆过的直接用,不再调用 AI。
            laterStepSession.open(todo.id, selecting: plan.nextIndex ?? 0)
        } else {
            splitLaterTodo(todo, wantsAlternative: false)
        }
    }

    private func splitLaterTodo(_ todo: TodoItemData, wantsAlternative: Bool) {
        guard let reviewStore else { return }
        laterStepSession.load(todo.id) {
            guard await coordinator.ensureAIConsent() else { return false }
            guard let splitter = coordinator.reviewSplitter else {
                throw VoiceTodoError.apiResponseInvalid("splitter not injected")
            }
            let titles = try await splitter.splitSteps(
                for: todo.title,
                locale: Locale(identifier: todo.localeIdentifier ?? Locale.current.identifier),
                wantsAlternative: wantsAlternative,
                allowsSingleStep: !wantsAlternative
            )
            try Task.checkCancellation()

            // 换一批等于重来:上一批手上没做完的那步先删掉(连同系统日历事件)。
            let oldPlan = LaterStepPlan(raw: store.findTodo(by: todo.id)?.stepPlanRaw)
            for step in oldPlan?.steps ?? [] {
                if let task = openTask(of: step) { try coordinator.deleteTodo(task.id) }
            }
            let plan = titles.count == 1
                ? LaterStepPlan(steps: [], isSmall: true)
                : LaterStepPlan(steps: titles.map { LaterStep(title: $0) })
            try reviewStore.saveStepPlan(plan, for: todo.id)
            return true
        }
    }

    private func takeLaterStep(at index: Int, of todo: TodoItemData) {
        guard let reviewStore,
              let plan = LaterStepPlan(raw: todo.stepPlanRaw),
              plan.steps.indices.contains(index) else { return }
        // 上次没做完收回的那一步接着用原来的任务,改过的标题和备注都还在。
        let existing = openTask(of: plan.steps[index])
        do {
            if let existing {
                try updateStepTask(existing, update: rescheduleUpdate(for: existing, toDay: semanticToday))
            }
            let taken = try reviewStore.takeStep(at: index, of: todo.id, on: semanticToday)
            laterStepSession.close()
            occurrenceRevision += 1
            WidgetReloadCoalescer.scheduleReload()

            let remaining = plan.steps.count - plan.doneCount - 1
            coordinator.showToast(
                message: remaining > 0
                    ? String(format: String(localized: "later.step.taken"), remaining)
                    : String(localized: "later.step.taken_last"),
                style: .success,
                actionTitle: String(localized: "common.undo"),
                action: { undoTakeLaterStep(taken, movedTask: existing) }
            )
        } catch {
            VoiceTodoLog.store.error("home.later_step.take_failed id=\(todo.id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    private func undoTakeLaterStep(_ taken: TakenLaterStep, movedTask: TodoItemData?) {
        // 提示还在的时候已经把这一步勾掉了:进度是真的,不撤。
        guard let reviewStore, store.findTodo(by: taken.taskID)?.isCompleted != true else { return }
        do {
            try reviewStore.undoTakeStep(taken)
            occurrenceRevision += 1
            WidgetReloadCoalescer.scheduleReload()
        } catch {
            VoiceTodoLog.store.error("home.later_step.undo_failed id=\(taken.parentID.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
            return
        }
        guard let movedTask else { return }
        restoreSchedule(of: movedTask) { try updateStepTask(movedTask, update: $0) }
    }

    /// 步骤不写进系统日历:本来没有日历事件的只写库,不走 `coordinator.updateTodoDetail`
    /// (开着日历同步时它会补建事件)。已经有事件的照常同步。
    private func updateStepTask(_ task: TodoItemData, update: TodoDetailUpdate) throws {
        if task.systemCalendarEventIdentifier != nil {
            try coordinator.updateTodoDetail(task.id, update: update)
        } else {
            try reviewStore?.updateFull(task.id, update: update)
            WidgetReloadCoalescer.scheduleReload()
        }
    }

    /// 这一步手上还没做完的任务。
    private func openTask(of step: LaterStep) -> TodoItemData? {
        guard !step.isDone, let id = step.taskID, let task = store.findTodo(by: id),
              !task.isCompleted, task.abandonedAt == nil else { return nil }
        return task
    }

    /// 月历长按「不做了」(2026-12):划掉,不是删除——与复盘卡片「不做了」同一个写库口径
    /// (`abandon` 写 abandonedAt,仍计入完成率分母)。toast 带「撤销」= `unabandon`。
    private func abandonTodo(_ id: UUID) {
        guard let reviewStore, let todo = store.findTodo(by: id) else { return }
        do {
            try reviewStore.abandon(id)
            occurrenceRevision += 1
            coordinator.showToast(
                message: String(format: String(localized: "home.abandoned"), todo.title),
                style: .success,
                actionTitle: String(localized: "common.undo"),
                action: {
                    do {
                        try reviewStore.unabandon(id)
                        occurrenceRevision += 1
                    } catch {
                        VoiceTodoLog.store.error("home.unabandon.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                        coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
                    }
                }
            )
        } catch {
            VoiceTodoLog.store.error("home.abandon.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// `moveTodo` 的「撤销」:把日期相关字段恢复成挪动前的快照。
    /// 标题 / 备注 / 重复规则取**当前**值(toast 存续期间用户若改了标题,不被快照覆盖)。
    /// - Parameter write: 写库方式,默认走 `coordinator.updateTodoDetail`(同步系统日历)。
    private func restoreSchedule(
        of snapshot: TodoItemData,
        write: ((TodoDetailUpdate) throws -> Void)? = nil
    ) {
        guard let current = store.findTodo(by: snapshot.id) else {
            VoiceTodoLog.ui.warning("home.move_to_day.undo_not_found id=\(snapshot.id.uuidString, privacy: .public)")
            return
        }
        let update = TodoDetailUpdate(
            title: current.title,
            detail: current.detail,
            category: nil,
            priority: nil,
            dueDate: snapshot.dueDate,
            hasDueTime: snapshot.hasDueTime,
            timeBucket: snapshot.timeBucket,
            // 原来没有提示时传空串(= 清除),保持挪动后已清掉的状态。
            dueHint: snapshot.dueHint ?? "",
            recurrenceRule: current.recurrenceRule,
            eventEndDate: snapshot.eventEndDate
        )
        do {
            if let write {
                try write(update)
            } else {
                try coordinator.updateTodoDetail(snapshot.id, update: update)
            }
            occurrenceRevision += 1
        } catch {
            VoiceTodoLog.store.error("home.move_to_day.undo_failed id=\(snapshot.id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// Bucket slot「+ 设钟点」入口:把传入的 hour/minute 合入选中日的 dueDate,
    /// 写 `hasDueTime=true + timeBucket=nil`(TimeBucketResolver 走钟点派生分支)。
    /// `hourMinute` 的日期部分被丢弃,只取 hour/minute;选 0:00 也能写入(夜班场景)。
    private func setTodoHour(_ todoId: UUID, hourMinute: Date) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.set_hour.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        let dayComponents = calendar.dateComponents([.year, .month, .day], from: selectedDate)
        let timeComponents = calendar.dateComponents([.hour, .minute], from: hourMinute)
        var combined = dayComponents
        combined.hour = timeComponents.hour
        combined.minute = timeComponents.minute
        guard let dueDate = calendar.date(from: combined) else {
            VoiceTodoLog.ui.error("home.set_hour.combined_date_invalid id=\(todoId.uuidString, privacy: .public)")
            return
        }
        do {
            try coordinator.updateTodoDetail(
                todoId,
                update: TodoDetailUpdate(
                    title: todo.title,
                    detail: todo.detail,
                    category: nil,
                    priority: nil,
                    dueDate: dueDate,
                    hasDueTime: true,
                    // 有钟点 → timeBucket 自动派生(传 nil 由 init 归零 + Resolver 走钟点分支)。
                    timeBucket: nil,
                    dueHint: "",
                    recurrenceRule: todo.recurrenceRule
                )
            )
            occurrenceRevision += 1
            coordinator.showToast(
                message: String(format: String(localized: "home.timeline.hour_assigned"),
                                todo.title, HomeViewHourFormatter.string(from: dueDate)),
                style: .success
            )
        } catch {
            VoiceTodoLog.store.error("home.set_hour.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// drawer → timeline bucket slot 拖拽落点:把 unscheduled 任务排到选中日的某 bucket。
    /// 写 `dueDate=选中日(00:00) + hasDueTime=false + timeBucket=bucket`,
    /// `TimeBucketResolver` 走 explicitBucket 分支派生(覆盖原 bucket)。
    /// 跟 `moveTodo(_:toDay:toast:)`(用原 timeBucket、保留钟点)语义不同,不能共用。
    private func assignTodoToBucket(_ todoId: UUID, bucket: TimeBucket) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.assign_bucket.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        let day = calendar.startOfDay(for: selectedDate)
        do {
            try coordinator.updateTodoDetail(
                todoId,
                update: TodoDetailUpdate(
                    title: todo.title,
                    detail: todo.detail,
                    category: nil,
                    priority: nil,
                    dueDate: day,
                    hasDueTime: false,
                    timeBucket: bucket,
                    dueHint: "",
                    recurrenceRule: todo.recurrenceRule
                )
            )
            occurrenceRevision += 1
            coordinator.showToast(
                message: String(format: String(localized: "home.assigned_to_bucket"),
                                todo.title, bucket.localizedTitle),
                style: .success
            )
        } catch {
            VoiceTodoLog.store.error("home.assign_bucket.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// Context menu「移到明天」:把任务 dueDate 推到 baseDate 的下一天(保留原 timeBucket/钟点)。
    /// 跟 `assignTodoToBucket` 不同 —— 那个改 bucket 重置钟点;这个只挪日期不改时段语义。
    /// 已完成的任务走这个路径也合理:用户可能在规划明天的安排时挪已完成的复盘项。
    ///
    /// **语义相对"选中日"而非"真实今天"**(2026-07-25 修复):
    /// baseDate = 当前 list 的选中日(HomeView.selectedDate)。例:真实今天是 23 号,
    /// 用户在 calendar tab 选了 24 号 list,长按任务"移到明天" → 应该移到 25 号
    /// (相对选中日的下一天),不是 24 号(相对真实今天的下一天)。
    /// 之前用 `Date()` 会导致选中非今天时"移到明天"行为违背用户心智(原地不动 / 往回移)。
    ///
    /// 日期平移的算法细节(DST 处理、钟点保留)委托给 `TodoDueDateShifter.nextDay`,
    /// 那里有单测覆盖 5 个相对日期场景。
    ///
    /// **依赖契约**:`TodoDetailUpdate` 的 nil 字段(category / priority)语义是「不更新」,
    /// 非 nil 字段(title / detail / dueDate / hasDueTime / timeBucket / dueHint /
    /// recurrenceRule)显式重传 —— 为了只让 dueDate 变化,其他字段传回原值。
    /// 若 TodoDetailUpdate 的语义将来改成「nil = 清空」,这里需同步改用 nil 表示不更新。
    ///
    /// **跨天事件平移**(2026-11 补,docs/multi-day-span-events.md §7):
    /// `eventEndDate` 用 `TodoSpan.shiftedEnd` 跟着新 dueDate 整体平移、保持跨度不变
    /// —— 此前不传(默认 nil)会把跨天事件清成单天(上轮结果文档 §7 判定属实)。
    /// 单天 / 重复 / 无日期任务 `shiftedEnd` 自然返回 nil,行为与改动前等价。
    private func moveTodoToTomorrow(_ todoId: UUID, baseDate: Date) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.move_to_tomorrow.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        // 日期平移委托给 TodoDueDateShifter(纯函数,单测覆盖 5 个相对日期场景)。
        // baseDate 来自 HomeView.selectedDate,反映用户当前在看哪一天 —— "明天"语义相对该日。
        let newDueDate = TodoDueDateShifter.nextDay(
            baseDate: baseDate,
            originalDue: todo.dueDate,
            hasDueTime: todo.hasDueTime,
            calendar: calendar
        )
        do {
            try coordinator.updateTodoDetail(
                todoId,
                update: TodoDetailUpdate(
                    title: todo.title,
                    detail: todo.detail,
                    category: nil,
                    priority: nil,
                    dueDate: newDueDate,
                    hasDueTime: todo.hasDueTime,
                    timeBucket: todo.timeBucket,
                    dueHint: "",
                    recurrenceRule: todo.recurrenceRule,
                    // 跨天事件保持跨度整体平移(2026-11 补,详见上方依赖契约)。
                    // todo.dueDate 为 nil 时(无日期任务)本就没有跨天可保,传 nil;
                    // 重复任务与跨天互斥(TodoSpan 不变式 2),shiftedEnd 也自然返回 nil。
                    eventEndDate: todo.dueDate.flatMap { originalDue in
                        TodoSpan.shiftedEnd(
                            originalDue: originalDue,
                            originalEnd: todo.eventEndDate,
                            newDue: newDueDate,
                            calendar: calendar
                        )
                    }
                )
            )
            occurrenceRevision += 1
            coordinator.showToast(
                message: String(format: String(localized: "home.moved_to_tomorrow"), todo.title),
                style: .success
            )
        } catch {
            VoiceTodoLog.store.error("home.move_to_tomorrow.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// 长按「移到稍后」(2026-11 新增):清掉日期、钟点、时段、模糊时间提示,任务进「稍后」分组。
    ///
    /// **和 `unassignTodoFromDay`(拖回抽屉)的区别**:那个**保留** `timeBucket`。带时段 / 提示的
    /// 无日期任务,按 `HomeCalendarState` 的口径属于「待定日期」而不是「稍后」,所以只清日期
    /// 任务会落进「待定日期」。这里要进的是「稍后」,`timeBucket` 和 `dueHint` 也一并清掉。
    ///
    /// 能不能移以 `HomeCalendarState.canMoveToLater` 为唯一口径:菜单靠它过滤,这里写库前再兜底查一次。
    ///
    /// **依赖契约**:与 `moveTodoToTomorrow` 相同——title / detail / recurrenceRule
    /// 显式重传原值,`dueDate` / `hasDueTime` / `timeBucket` / `dueHint` 传空即清空
    /// (dueHint 清空正是本操作的目标:留 hint 会落进「待定日期」);
    /// `reminderOffsetMinutes` / `eventEndDate` 用默认 nil(无日期时本来就会被归一化清掉)。
    private func moveTodoToLater(_ todoId: UUID) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.move_to_later.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        // UI 已按 canMoveToLater 过滤;这里是兜底,防止别的调用路径把不该移的条目写坏。
        guard HomeCalendarState.canMoveToLater(todo) else {
            VoiceTodoLog.ui.warning("home.move_to_later.not_allowed id=\(todoId.uuidString, privacy: .public)")
            return
        }
        do {
            try coordinator.updateTodoDetail(
                todoId,
                update: TodoDetailUpdate(
                    title: todo.title,
                    detail: todo.detail,
                    category: nil,
                    priority: nil,
                    dueDate: nil,
                    hasDueTime: false,
                    timeBucket: nil,
                    dueHint: "",
                    recurrenceRule: todo.recurrenceRule
                )
            )
            occurrenceRevision += 1
            // 文案复用拖回抽屉的那条(三语都已是「已移回稍后」),两件事对用户是同一个结果。
            coordinator.showToast(
                message: String(format: String(localized: "home.unassigned_from_day"), todo.title),
                style: .success
            )
        } catch {
            VoiceTodoLog.store.error("home.move_to_later.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// 改时间 popover 提交后写库。走 `store.updateTime` 默认实现(读现有 todo → 拼 TodoDetailUpdate → 走 updateFull)。
    /// 失败 toast `storageError`,成功不 toast(卡片刷新即反馈,过多 toast 干扰)。
    /// 注:popover 只改钟点 → 恒为 hasDueTime=true / timeBucket=nil,所以 UI 链路签名收敛为 `(id, date)`;
    /// 底层 `store.updateTime` 仍保留三参签名,因为 `pickTodoDate` 等其它入口还要用。
    private func changeTodoTime(id: UUID, date: Date) {
        do {
            try store.updateTime(for: id, hasDueTime: true, dueDate: date, timeBucket: nil)
            occurrenceRevision += 1
        } catch {
            VoiceTodoLog.store.error("home.change_time.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// 「待定日期」分组「选日期」按钮提交后写库。**保留原 `timeBucket`**：
    /// 原本带「上午/下午/晚上」chip 的任务选完日期后落到 Today 对应时段 tier，
    /// 原本只有 dueHint（timeBucket=nil）的落到 Today 的「整天」tier。
    ///
    /// 历史设计曾「剥离时段」(timeBucket=nil) 把所有任务一律压到「整天」tier，
    /// 与卡片注释「进入 Today 的对应 tier(整天/时段/按时间)」自相矛盾，且把用户已经表达的
    /// 时段意图擦掉了。2026-08 修复回归「保留原值」，与 `assignTodoToBucket` /
    /// `moveTodoToTomorrow` 的保留语义对齐。
    private func pickTodoDate(id: UUID, date: Date) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: id) else {
            VoiceTodoLog.ui.warning("home.pick_date.todo_not_found id=\(id.uuidString, privacy: .public)")
            return
        }
        do {
            try store.updateTime(for: id, hasDueTime: false, dueDate: date, timeBucket: todo.timeBucket)
            occurrenceRevision += 1
        } catch {
            VoiceTodoLog.store.error("home.pick_date.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }

    /// timeline → drawer 反向拖拽落点:清 dueDate 让任务回 unscheduled。
    /// 保留原 `timeBucket`,下次拖回同 bucket 仍按用户原意图分组(避免被 reset 到 anytime)。
    private func unassignTodoFromDay(_ todoId: UUID) {
        // 工作集窗口化后用 findTodo 查库,以命中窗口外的项
        guard let todo = store.findTodo(by: todoId) else {
            VoiceTodoLog.ui.warning("home.unassign.todo_not_found id=\(todoId.uuidString, privacy: .public)")
            return
        }
        do {
            try coordinator.updateTodoDetail(
                todoId,
                update: TodoDetailUpdate(
                    title: todo.title,
                    detail: todo.detail,
                    category: nil,
                    priority: nil,
                    dueDate: nil,
                    hasDueTime: false,
                    timeBucket: todo.timeBucket,
                    dueHint: "",
                    recurrenceRule: todo.recurrenceRule
                )
            )
            occurrenceRevision += 1
            coordinator.showToast(
                message: String(format: String(localized: "home.unassigned_from_day"), todo.title),
                style: .success
            )
        } catch {
            VoiceTodoLog.store.error("home.unassign.failed id=\(todoId.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
        }
    }
}

/// 钟点 toast 用的 formatter。HomeView 是 generic struct,不能持有 static stored property,
/// 所以 formatter 提到文件顶层作为独立常量。
private let HomeViewHourFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.timeStyle = .short
    formatter.dateStyle = .none
    return formatter
}()

// MARK: - A2 自动学习建议 Banner

private struct GlossarySuggestionBanner: View {
    let suggestion: GlossarySuggestion
    let onAccept: () -> Void
    let onDismiss: () -> Void

    /// iOS 26 起 `Text + Text` 重载 deprecated。本场景需要前后段不同颜色
    /// (textPrimary 描述句 / primary 强调新值),用 AttributedString 拼接保留样式区分,
    /// 单个 Text 自动跨行换行不撕裂。
    private var glossaryBannerAttributed: AttributedString {
        var banner = AttributedString(String(localized: "suggestion.banner_prefix") + "「\(suggestion.correction.originalTitle)」")
        banner.foregroundColor = WarmTheme.textPrimary
        var changed = AttributedString(String(localized: "suggestion.banner_changed_to") + "「\(suggestion.correction.confirmedTitle)」")
        changed.foregroundColor = WarmTheme.primary
        return banner + changed
    }

    var body: some View {
        HStack(spacing: WarmSpacing.sm) {
            Image(systemName: "lightbulb.fill")
                .foregroundColor(.yellow)
                .font(.system(size: 16))

            VStack(alignment: .leading, spacing: 2) {
                Text(glossaryBannerAttributed)
                    .font(WarmFont.body(13))

                Text(String(localized: "suggestion.banner_question"))
                    .font(WarmFont.caption(12))
                    .foregroundColor(WarmTheme.textSecondary)
            }

            Spacer()

            VStack(spacing: 6) {
                Button(action: onAccept) {
                    Text(String(localized: "suggestion.remember"))
                        .font(WarmFont.headline(13))
                        .foregroundColor(.white)
                        .padding(.horizontal, WarmSpacing.md)
                        .padding(.vertical, WarmSpacing.xxs)
                        .background(Capsule().fill(WarmTheme.primary))
                }
                .buttonStyle(.plain)

                Button(action: onDismiss) {
                    Text(String(localized: "suggestion.dismiss"))
                        .font(WarmFont.caption(12))
                        .foregroundColor(WarmTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(WarmSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: WarmRadius.section)
                .fill(WarmTheme.background)
                .shadow(color: WarmTheme.shadowLight, radius: 8, y: 2)
        )
    }
}

// MARK: - 数据体检(阶段 0;UI 入口只在 DEBUG 构建下可见)

extension HomeView {
    /// 取全量库 → 纯函数统计 → os_log 打印四组数字。
    /// fetch 失败显式打 error 日志,不用默认值掩盖。
    /// 输出供开发者读 Console:计数 .public;分类 key 为枚举名,非用户内容。
    @MainActor
    func runDataDiagnostics() {
        let items: [TodoItemData]
        do {
            items = try store.diagnosticsAllItems()
        } catch {
            // 错误明细已在 store.diagnosticsAllItems 里打过,这里如实上报失败收尾。
            VoiceTodoLog.ui.error("diagnostics.failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return
        }
        let stats = DataHealthAnalyzer.analyze(items, asOf: Date())
        let categorySummary = stats.completedByCategory
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue)=\($0.value)" }
            .joined(separator: " ")
        VoiceTodoLog.ui.info("""
            diagnostics.result \
            total=\(stats.totalCount, privacy: .public) \
            high=\(stats.highPriorityCount, privacy: .public) \
            highCompleted=\(stats.highPriorityCompletedCount, privacy: .public) \
            highRatio=\(String(format: "%.3f", stats.highPriorityRatio), privacy: .public) \
            hasDueTimeRatio=\(String(format: "%.3f", stats.hasDueTimeRatio), privacy: .public) \
            completed=\(stats.completedCount, privacy: .public) \
            completedWithDueDate=\(stats.completedWithDueDateCount, privacy: .public) \
            completedByCategory=[\(categorySummary, privacy: .public)] \
            libraryAgeWeeks=\(stats.libraryAgeWeeks, privacy: .public)
            """)
    }
}

// MARK: - 首页额度胶囊(任务书条目 3a)

/// 首页额度胶囊:免费「今日 2/3」/ Pro「Pro · 2/100」,点击进付费墙
/// (Pro 时是「你已是 Pro」状态页)。买完订阅回到首页能立即看到档位变化。
///
/// 为什么是独立小视图而不是 HomeView 的成员:HomeView 3000+ 行且是性能敏感页
/// (docs/completed-todos-performance.md),EntitlementManager / QuotaUsage 在购买
/// 流程中高频发 objectWillChange(isPurchasing / products / lastError / used / plan…),
/// 由 HomeView 持有订阅时每次变化都整页重算;胶囊自己订阅后,变化只重绘胶囊这一小块。
private struct HomeQuotaPillView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    /// Pro 判定优先 StoreKit 本地(entitlement),额度数字以代理权威快照(quotaUsage)
    /// 为准,与付费墙同口径。
    @EnvironmentObject private var entitlement: EntitlementManager
    @EnvironmentObject private var quotaUsage: QuotaUsage

    /// 与付费墙 quotaBadge 分流同口径:StoreKit 本地判定与代理快照任一为 Pro 即按
    /// Pro 展示(刚订阅、代理响应未到的矛盾窗口期不显示免费档数字)。
    private var isPro: Bool {
        entitlement.isPro || quotaUsage.isPro
    }

    /// 订阅被代理拒(请求带了凭证、代理仍按 free 档计):胶囊改警示样式。数字维持
    /// 代理权威的免费档(displayedLimit 对被拒订阅不过渡到 Pro 常量)——用户实际
    /// 只剩免费额度,虚标 x/100 会掩盖「付了钱没生效」;警示色把这个矛盾变成信号,
    /// 点开付费墙有「验证未通过,请恢复购买」提示与恢复入口。
    private var subscriptionRejected: Bool {
        quotaUsage.proxyRejectedSubscription
    }

    /// Pro 恒渲染(数据缺位退「Pro」);免费档仅在拿到权威额度数据(.success)时渲染——
    /// .loading/.empty 时显示「0/3」没有信息量,.error 时不显示不可信的数字也不显示错误。
    private var shouldRender: Bool {
        isPro || quotaUsage.loadState == .success
    }

    var body: some View {
        if shouldRender {
            Button {
                coordinator.presentPaywall(source: .manual)
            } label: {
                // SE + 最大动态字号下不挤压标题(标题 layoutPriority(1)):
                // ViewThatFits 自动退短文案——免费只留数字,Pro 只留「Pro」。
                ViewThatFits(in: .horizontal) {
                    pillText(showsShortForm: false)
                    pillText(showsShortForm: true)
                }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(pillForegroundColor)
                .padding(.horizontal, WarmSpacing.xs)
                .padding(.vertical, 4)
                .background(Capsule().fill(pillBackground))
                // hit target 撑到 HIG 44pt(视觉胶囊 ~24pt),与齿轮按钮同款显式声明。
                .frame(minHeight: WarmSize.touch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("HomeQuotaPill")
            .accessibilityLabel(accessibilityLabel)
        }
    }

    private var pillForegroundColor: Color {
        if subscriptionRejected { return WarmTheme.warning }
        return isPro ? WarmTheme.primaryText : WarmTheme.textSecondary
    }

    private var pillBackground: Color {
        if subscriptionRejected { return WarmTheme.warning.opacity(0.12) }
        return isPro
            ? WarmTheme.primary.opacity(0.12)
            : WarmTheme.secondaryBackground
    }

    /// 胶囊文本。showsShortForm=true 为窄空间退化:免费只留「2/3」,Pro 只留「Pro」
    /// (Pro 数据缺位时短长两个形态都只有「Pro」,ViewThatFits 自然二选一)。
    private func pillText(showsShortForm: Bool) -> some View {
        let limit = quotaUsage.displayedLimit(storeKitIsPro: entitlement.isPro)
        let hasNumbers = quotaUsage.loadState == .success
        let text: String
        if isPro {
            if hasNumbers, !showsShortForm {
                text = String(
                    format: String(localized: "home.quota_pill.pro %lld %lld"),
                    quotaUsage.used,
                    limit
                )
            } else {
                // 「Pro」是档位品牌名,三语一致,直接字面量。
                text = "Pro"
            }
        } else if showsShortForm {
            // 纯数字+斜杠,无语言差异。
            text = "\(quotaUsage.used)/\(limit)"
        } else {
            text = String(
                format: String(localized: "home.quota_pill.free %lld %lld"),
                quotaUsage.used,
                limit
            )
        }
        return Text(text)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// a11y 完整朗读:「Pro 会员，今日已用 2 次，共 100 次」/「今日已用 2 次，共 3 次」。
    /// 数据缺位时只读「Pro」,不拼数字。订阅被代理拒时改读警示文案——把「下一步该
    /// 做什么」直接说给 VoiceOver 用户,而不是让他们听到「Pro 却只剩 3 次」的矛盾数字。
    private var accessibilityLabel: String {
        if subscriptionRejected {
            return String(localized: "paywall.subscribed.rejected_hint")
        }
        guard quotaUsage.loadState == .success else { return "Pro" }
        let limit = quotaUsage.displayedLimit(storeKitIsPro: entitlement.isPro)
        if isPro {
            return String(
                format: String(localized: "home.quota_pill.a11y.pro %lld %lld"),
                quotaUsage.used,
                limit
            )
        }
        return String(
            format: String(localized: "home.quota_pill.a11y.free %lld %lld"),
            quotaUsage.used,
            limit
        )
    }
}

// MARK: - Previews

/// 默认字号 Preview 在 WarmTodoCard.swift 末尾(避免重复)。
/// 这里专门挂 AX5 最大字号 Preview,用于验证无障碍场景下的布局:
/// 卡片是否被字撑爆、Pick date 按钮是否挤压标题、checkbox 圆环是否失衡等。
/// 长期保留——以后改任何 UI 都能立刻在 Xcode Canvas 切到 AX5 tab 看效果,不用操作手机。
#Preview("AX5 最大字号") {
    HomeView(store: MockStore.preview)
        .environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge)
        .environmentObject(AppCoordinator.preview)
        .environmentObject(EntitlementManager(enableTransactionListener: false))
        .environmentObject(QuotaUsage())
}

