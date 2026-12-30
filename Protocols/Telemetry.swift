import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 遥测开关。存 App Group UserDefaults（与 `TelemetryQueue` 同库），默认开启。
///
/// 隐私政策承诺「可在设置中随时关闭诊断上报」（PRIVACY_POLICY.md "You can turn
/// diagnostic reporting off at any time in the app's settings"）——这是该承诺的实现。
/// 关闭后 `record()` 仍可入队（本地队列 7 天 GC 兜底），但 `TelemetryUploader`
/// 不再上报、不再调度 BGProcessingTask。
enum TelemetrySettings {
    /// 开关键（App Group UserDefaults key）。
    static let isEnabledKey = "VoiceTodoTelemetryEnabled"

    /// App Group UserDefaults。与 `TelemetryQueue` 共用一套，跨主 App / Widget / Intent 进程可见。
    static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: WidgetConfig.appGroupIdentifier)
    }

    /// 当前是否允许上报。默认 true（opt-out 模型，与隐私政策申报口径一致）。
    /// 用 `object(forKey:)` 判别「从未设置」与「显式 false」——未设置走默认开启。
    static func isEnabled(defaults: UserDefaults? = sharedDefaults()) -> Bool {
        guard let defaults, defaults.object(forKey: isEnabledKey) is Bool else { return true }
        return defaults.bool(forKey: isEnabledKey)
    }
}

/// 遥测事件入口。本地 OSLog 始终记录，远端批量上报走 `TelemetryUploader`。
///
/// 仅记录脱敏数据，不含 PII。文本参数必须用 `VoiceTodoLog.textSummary(_)` 包裹，
/// 不直接传原文。详见 `TELEMETRY.md`。
enum Telemetry {
    /// 当前会话 ID。App 启动时新建，不持久化。
    static let sessionID: String = UUID().uuidString

    /// 设备 ID，复用 AIProxy 已有的匿名标识（sha256 hash）。
    static let deviceID: String = NetworkConfig.proxyDeviceIdentifier

    /// App 版本（CFBundleShortVersionString）。
    static let appVersion: String = Bundle.main.shortVersion

    /// iOS 系统版本（如 "17.4"）。非 iOS 平台回退 "unknown"。
    static var iOSVersion: String {
        #if canImport(UIKit)
        return UIDevice.current.systemVersion
        #else
        return "unknown"
        #endif
    }

    /// 入队一个事件。仅写入本地队列，远端上报由 `TelemetryUploader` 在 WiFi + 充电时触发。
    static func record(_ event: TelemetryEvent, now: Date = Date()) {
        let payload = TelemetryPayload(
            name: event.name,
            timestamp: now,
            sessionID: sessionID,
            deviceID: deviceID,
            appVersion: appVersion,
            iosVersion: iOSVersion,
            params: event.params,
            // 提取链路内的事件带 extractID，与服务端 X-Extract-ID / 客户端日志可精确关联
            extractID: VoiceTodoLog.extractID ?? "none"
        )
        TelemetryQueue.enqueue(payload, now: now)
        VoiceTodoLog.app.debug("telemetry.enqueue name=\(event.name, privacy: .public) queueSize=\(TelemetryQueue.count())")
    }

    /// 提取错误的稳定 reason 字符串（用 case 名，去掉关联值）。
    /// 例：`VoiceTodoError.microphonePermissionDenied` → "microphonePermissionDenied"
    /// 例：`URLError(_NSURLErrorDomain: ...) → "URLError"
    /// 用于遥测参数，避免暴露具体错误内容（可能含 PII）。
    static func reason(for error: Error) -> String {
        let desc = String(describing: error)
        return desc.split(separator: "(").first.map(String.init) ?? desc
    }
}

/// 遥测事件清单。所有 case 必须给出 `name` 和脱敏后的 `params`。
enum TelemetryEvent {
    /// A1: App 启动
    case appLaunch(coldLaunch: Bool, hasCompletedOnboarding: Bool)
    /// A2: 录音开始
    case recordingStarted(source: RecordingSource)
    /// A3: 录音结果（含成功/中断/超时/失败）。extractID = 本次录音会话的提取关联
    /// ID(与后续 extract_outcome / 代理 X-Extract-ID 同源),让录音事件和解析事件
    /// 在 D1 里能对上号;未能取得时传 nil。
    case recordingOutcome(outcome: RecordingOutcome, durationMS: Int, transcript: String, extractID: String?)
    /// A4: AI 抽取结果。timing 含 path(live_voice/pending_recovery/siri/keyboard…)
    /// 与「说完话→出清单」的分段耗时(仅 live_voice 路径有,见 ExtractTimingInfo)。
    case extractOutcome(outcome: ExtractOutcome, todosCount: Int, durationMS: Int, attempts: Int, timing: ExtractTimingInfo)
    /// A5: Todo 保存（用户确认或 Siri/Widget）
    case todoSaved(source: SaveSource, count: Int)

    /// B1: 录音失败（权限/中断/识别错）
    case recordingFailed(reason: String, errorCode: Int?)
    /// B2: AI 抽取失败（终态）
    case extractFailed(reason: String, attempt: Int)
    /// B3: Widget 读取失败
    case widgetLoadFailed(reason: String)
    /// B4: AppIntent 失败
    case intentFailed(operation: String, stage: String)
    /// B5: 客户端熔断器状态迁移（opened / closed / reset）。
    /// 「远端 AI 静默失效」的直接观测点：opened 说明后续请求会被短路成本地降级，
    /// closed 说明恢复。没有这条事件时，熔断打开与恢复在遥测里完全不可见。
    case extractorCircuitChanged(state: String, reason: String)

    /// A6: 首次语音试用引导进度。onboarding→激活的转化漏斗，
    /// 也是 PROMOTION_PLAN.md 漏斗里 wow_shown 的数据来源。
    /// stage 取值见 FirstVoiceTrialStage；口径限制见 TELEMETRY.md。
    case firstVoiceTrial(stage: String)
    /// A7: paywall 曝光。四来源可区分（first_wow / recording_count /
    /// quota_exhausted / manual），是「wow 后立即弹 vs 撞墙后弹」
    /// （PROMOTION_PLAN.md :33 偏差决策）的度量基础——没有来源维度，
    /// A/B 弹点效果永远测不出来。
    case paywallShown(source: PaywallSource)
    /// A8: onboarding 分步到达。漏斗第二环的分步可见性——此前只有终点
    /// （first_voice_trial armed），哪一步流失看不见。每次「进入」记一次:
    /// 用户点后退再前进会对同一 step 重复记(分析按 step 去重,不按事件数)。
    case onboardingStep(step: String)
    /// A9-A13: 购买漏斗。漏斗最后一环（paywall_shown → 付费）此前完全断头:
    /// EntitlementManager 零遥测,上线后无法归因「点买未成」是取消/失败/待审批。
    /// cancelled / pending 与 failed 分开记(口径同 ExtractOutcome.cancelled:
    /// 取消与待审批不是故障,混进 failed 会污染失败率)。
    case purchaseInitiated(productID: String)
    case purchaseSucceeded(productID: String, path: String)
    case purchaseFailed(productID: String, reason: String)
    case purchaseCancelled(productID: String)
    case purchasePending(productID: String)
    /// A14: 恢复购买结果(换设备路径的付费观察点)。
    case restoreOutcome(outcome: String)
    /// B6: MetricKit 崩溃/卡顿诊断计数(CrashDiagnosticsSubscriber)。
    /// 上线前的崩溃监控兜底——ASC 崩溃报告有 24h+ 延迟且需用户共享诊断。
    case mxDiagnostics(crashes: Int, hangs: Int, diskWrites: Int, cpuExceptions: Int)
    /// A15-A17: 复盘漏斗三环(v5 T1/E8 口径)。入口曝光(session 去重)→
    /// 开始流程(init)→ 完成复盘(finishSession)。GTM 后「复盘有没有人用、
    /// 走没走完」的唯一数据来源——拍板 4(入口发现性)裁决依据。
    /// 参数只含布尔/数字,绝不带笔记文本(PII 红线)。
    case reviewEntryImpression(hasPending: Bool)
    case reviewFlowStarted(pendingCount: Int)
    case reviewFlowFinished(decidedCount: Int, durationMS: Int)
    /// A18: 确认面板点确认一次——原始解析 vs 用户确认结果的修改/删除计数
    /// (解析准确率口径的入口,详见 TELEMETRY.md「解析准确率口径」一节)。
    /// diff 为纯计数/枚举(ConfirmSheetParseDiff);带本次 extractID 可与
    /// `extract_outcome` / 代理 `extract_requests` 对上号。
    case parseConfirmed(path: String, locale: String, diff: ConfirmSheetParseDiff)
    /// A19: 日期/时间字段被用户修正的明细,每条待办每个被改的字段一枚。
    /// stage=confirm_sheet(面板内改)/ after_save(保存后详情页改,判定见
    /// `ParseCorrectionDiff.Rules`)。参数只含枚举/数字,不含标题与时间短语原文。
    case parseFieldCorrected(stage: String, locale: String, correction: FieldCorrection, minutesSinceCreated: Int?)
    /// A20: 解析日期审计(纠错器 Phase 2)——AI 的 due_date 与客户端按产品口径
    /// (周日起始,PR#6 机械算法同源)复算值的比对结论,一条待办一枚。
    /// 默认纯观察(overrideApplied 恒 false);覆盖开关见
    /// `ExtractDateAuditorConfig.overrideEnabled`。参数只含枚举/数字,无原文。
    case parseDateAudit(locale: String, outcome: String, kind: String, basis: DueDateBasis?, dayDelta: Int?, overrideApplied: Bool)

    /// 事件名，对应 D1 `event_name` 列。
    var name: String {
        switch self {
        case .appLaunch: return "app_launch"
        case .recordingStarted: return "recording_started"
        case .recordingOutcome: return "recording_outcome"
        case .extractOutcome: return "extract_outcome"
        case .todoSaved: return "todo_saved"
        case .recordingFailed: return "recording_failed"
        case .extractFailed: return "extract_failed"
        case .widgetLoadFailed: return "widget_load_failed"
        case .intentFailed: return "intent_failed"
        case .extractorCircuitChanged: return "extractor_circuit_changed"
        case .firstVoiceTrial: return "first_voice_trial"
        case .paywallShown: return "paywall_shown"
        case .onboardingStep: return "onboarding_step"
        case .purchaseInitiated: return "purchase_initiated"
        case .purchaseSucceeded: return "purchase_succeeded"
        case .purchaseFailed: return "purchase_failed"
        case .purchaseCancelled: return "purchase_cancelled"
        case .purchasePending: return "purchase_pending"
        case .restoreOutcome: return "restore_outcome"
        case .mxDiagnostics: return "mx_diagnostics"
        case .reviewEntryImpression: return "review_entry_impression"
        case .reviewFlowStarted: return "review_flow_started"
        case .reviewFlowFinished: return "review_flow_finished"
        case .parseConfirmed: return "parse_confirmed"
        case .parseFieldCorrected: return "parse_field_corrected"
        case .parseDateAudit: return "parse_date_audit"
        }
    }

    /// 事件参数。**所有文本必须脱敏**，不允许出现 transcript/title/detail 原文。
    var params: [String: String] {
        switch self {
        case let .appLaunch(coldLaunch, hasCompletedOnboarding):
            return [
                "coldLaunch": String(coldLaunch),
                "hasCompletedOnboarding": String(hasCompletedOnboarding)
            ]
        case let .recordingStarted(source):
            return ["source": source.rawValue]
        case let .recordingOutcome(outcome, durationMS, transcript, extractID):
            // transcript 必须脱敏：只记录字符数和行数
            var p = [
                "outcome": outcome.rawValue,
                "durationMS": String(durationMS),
                "transcript": VoiceTodoLog.textSummary(transcript)
            ]
            if let extractID { p["extractID"] = extractID }
            return p
        case let .extractOutcome(outcome, todosCount, durationMS, attempts, timing):
            var p = [
                "outcome": outcome.rawValue,
                "todosCount": String(todosCount),
                "durationMS": String(durationMS),
                "attempts": String(attempts),
                "path": timing.path
            ]
            // 3 个分段耗时只在 live_voice 路径(有 T0)携带;缺失即不带,
            // 老版本数据照常可用(键不存在 ≠ 0)。
            if let speechToRequestMS = timing.speechToRequestMS {
                p["speechToRequestMS"] = String(speechToRequestMS)
            }
            if let speechToFirstTodoMS = timing.speechToFirstTodoMS {
                p["speechToFirstTodoMS"] = String(speechToFirstTodoMS)
            }
            if let speechToDoneMS = timing.speechToDoneMS {
                p["speechToDoneMS"] = String(speechToDoneMS)
            }
            return p
        case let .todoSaved(source, count):
            return [
                "source": source.rawValue,
                "count": String(count)
            ]
        case let .recordingFailed(reason, errorCode):
            var p = ["reason": reason]
            if let errorCode { p["errorCode"] = String(errorCode) }
            return p
        case let .extractFailed(reason, attempt):
            return [
                "reason": reason,
                "attempt": String(attempt)
            ]
        case let .widgetLoadFailed(reason):
            return ["reason": reason]
        case let .intentFailed(operation, stage):
            return [
                "operation": operation,
                "stage": stage
            ]
        case let .extractorCircuitChanged(state, reason):
            return [
                "state": state,
                "reason": reason
            ]
        case let .firstVoiceTrial(stage):
            return ["stage": stage]
        case let .paywallShown(source):
            return ["source": source.rawValue]
        case let .onboardingStep(step):
            return ["step": step]
        case let .purchaseInitiated(productID):
            return ["productID": productID]
        case let .purchaseSucceeded(productID, path):
            return [
                "productID": productID,
                "path": path
            ]
        case let .purchaseFailed(productID, reason):
            return [
                "productID": productID,
                "reason": reason
            ]
        case let .purchaseCancelled(productID):
            return ["productID": productID]
        case let .purchasePending(productID):
            return ["productID": productID]
        case let .restoreOutcome(outcome):
            return ["outcome": outcome]
        case let .mxDiagnostics(crashes, hangs, diskWrites, cpuExceptions):
            return [
                "crashes": String(crashes),
                "hangs": String(hangs),
                "diskWrites": String(diskWrites),
                "cpuExceptions": String(cpuExceptions)
            ]
        case let .reviewEntryImpression(hasPending):
            return ["hasPending": String(hasPending)]
        case let .reviewFlowStarted(pendingCount):
            return ["pendingCount": String(pendingCount)]
        case let .reviewFlowFinished(decidedCount, durationMS):
            return [
                "decidedCount": String(decidedCount),
                "durationMS": String(durationMS)
            ]
        case let .parseConfirmed(path, locale, diff):
            return [
                "path": path,
                "locale": locale,
                "extracted": String(diff.extracted),
                "kept": String(diff.kept),
                "dropped": String(diff.dropped),
                "added": String(diff.added),
                "edited": String(diff.edited),
                "dateEdited": String(diff.dateEdited),
                "timeEdited": String(diff.timeEdited),
                "titleEdited": String(diff.titleEdited),
                "recurrenceEdited": String(diff.recurrenceEdited),
                "reminderEdited": String(diff.reminderEdited),
                "categoryEdited": String(diff.categoryEdited),
                // 各说法类型的分母计数,JSON 对象串(如 {"weekday":2,"none":1}),按枚举
                // 声明顺序稳定输出,只含枚举名和数字;D1 侧 json_each 可直接拆
                "kinds": diff.kindsEncoding
            ]
        case let .parseFieldCorrected(stage, locale, correction, minutesSinceCreated):
            var p = [
                "stage": stage,
                "field": correction.field.rawValue,
                "change": correction.change.rawValue,
                "expressionKind": correction.expressionKind.rawValue,
                "recurring": String(correction.recurring),
                "locale": locale
            ]
            // 差值与 basis 缺失即不带(键不存在 ≠ 0;after_save 才带 minutesSinceCreated)
            if let dayDelta = correction.dayDelta { p["dayDelta"] = String(dayDelta) }
            if let minuteDelta = correction.minuteDelta { p["minuteDelta"] = String(minuteDelta) }
            if let basis = correction.basis { p["basis"] = basis.rawValue }
            if let minutesSinceCreated { p["minutesSinceCreated"] = String(minutesSinceCreated) }
            return p
        case let .parseDateAudit(locale, outcome, kind, basis, dayDelta, overrideApplied):
            var p = [
                "outcome": outcome,
                "kind": kind,
                "locale": locale,
                "overrideApplied": String(overrideApplied)
            ]
            // 差值与 basis 缺失即不带(键不存在 ≠ 0),与 parseFieldCorrected 同约定
            if let dayDelta { p["dayDelta"] = String(dayDelta) }
            if let basis { p["basis"] = basis.rawValue }
            return p
        }
    }
}

/// 录音启动来源。
enum RecordingSource: String {
    case button = "button"
    case actionButton = "action_button"
    case manualInput = "manual_input"
}

/// 录音结果状态。
enum RecordingOutcome: String {
    case success = "success"
    case interrupted = "interrupted"
    case userCancelled = "user_cancelled"
    case silenceTimeout = "silence_timeout"
    case maxDurationReached = "max_duration_reached"
    case watchdogExpired = "watchdog_expired"
    case error = "error"
}

/// AI 抽取结果状态。
enum ExtractOutcome: String {
    case success = "success"
    case failed = "failed"
    case offlineFallback = "offline_fallback"
    case streamPartial = "stream_partial"
    /// 用户主动取消（关弹层 / 开始新录音）。**必须与 failed 分开统计**：
    /// 取消不是故障，混进分母会让「静默降级率」这个指标失真。
    case cancelled = "cancelled"
}

/// Todo 保存来源。
enum SaveSource: String {
    case confirm = "confirm"
    case siriAdd = "siri_add"
    case widgetToggle = "widget_toggle"
    /// 快捷指令 / Apple Intelligence 经 `CreateTodoIntent` 按结构化字段新建(不经 AI)。
    case intentCreate = "intent_create"
}

/// Paywall 曝光来源。四个自动/手动入口各记一枚，收口在
/// `AppCoordinator.presentPaywall(source:)`——新增入口时不许直接写
/// `showPaywall = true`，必须走该方法，否则来源维度漏记。
enum PaywallSource: String {
    /// 首次 wow（引导下第一条待办落库）之后——本方案的 day-1 曝光点。
    case firstWow = "first_wow"
    /// 累计 5 次录音成功阈值（`handleRecordingSuccess`）。
    case recordingCount = "recording_count"
    /// 配额耗尽（含离线兜底后的补弹）。
    case quotaExhausted = "quota_exhausted"
    /// 设置页「升级 Pro」手动入口。
    case manual = "manual"
}

/// `firstVoiceTrial` 事件的 stage 取值。集中成常量避免调用方手拼字符串漂移。
enum FirstVoiceTrialStage {
    /// onboarding 完成时 arm。权限未齐直接落 `.dismissed` 的路径也记 armed——
    /// 漏斗分母 = 全部完成 onboarding 的用户;该子集的特征是永不出现 hint_shown。
    static let armed = "armed"
    /// hint 首次展示（会话级去重后；同一会话重复展示不重复记）。
    static let hintShown = "hint_shown"
    /// 用户点「知道了」主动关闭。
    static let dismissed = "dismissed"
    /// 首次语音待办已落库（wow 发生）。
    static let completed = "completed"
}

/// `purchaseSucceeded` 事件的 path 取值。三条成功路径分开,
/// 「点 CTA → 成功」的转化分析才能解释 direct 缺口(审批延迟/对账补偿)。
enum PurchaseSucceededPath {
    /// `purchase()` verified 直接成功。
    static let direct = "direct"
    /// 非成功返回后对账发现已是 Pro(系统弹「你已订阅」场景)。
    static let reconciled = "reconciled"
    /// Ask to Buy 家长批准经 `Transaction.updates` 到账。
    static let pendingApproval = "pending_approval"
}

/// `restoreOutcome` 事件的 outcome 取值。
enum RestoreOutcomeValue {
    /// 恢复前不是 Pro、恢复后确认为 Pro(真正的换设备恢复)。
    static let recovered = "recovered"
    /// 恢复前已是 Pro(点恢复只是对账,不是恢复事件)。
    static let alreadyPro = "already_pro"
    /// 无可恢复订阅。
    static let nothing = "nothing"
    /// 用户在 Apple 账户验证弹窗取消。
    static let cancelled = "cancelled"
    /// `AppStore.sync()` 抛错。
    static let failed = "failed"
}

/// 复盘漏斗的入口曝光去重(v5 T1/E8 口径):`review_entry_impression` 按
/// **app 会话**只记一次——同一启动内反复进出统计页不刷量,曝光的分析口径
/// 是「这次启动见过入口的用户数」,不是页面浏览量。`Telemetry.sessionID`
/// 每 app 启动新建,静态标志的生命周期与之天然对齐(app 重启即重置)。
/// started/finished 不去重:每次流程各记一枚,漏斗分子按流程数计。
///
/// `@MainActor`:标志是可变静态状态,唯一生产调用点在视图 onAppear(主
/// 线程)——标注把「只能主线程碰」从约定升为编译期约束,防未来非主线程
/// 调用点静默竞态。
@MainActor
enum ReviewFunnelMetrics {
    private static var entryImpressionRecordedThisSession = false

    /// 曝光是否已记(本 app 会话内)。测试断言用。
    static var isEntryImpressionRecorded: Bool { entryImpressionRecordedThisSession }

    /// 重置去重标志。**仅测试用**——生产代码永不调用,标志生命周期=一次 app 会话。
    static func resetForTesting() { entryImpressionRecordedThisSession = false }

    /// 记入口卡曝光,本会话首次调用生效,之后无操作。
    /// - Parameter hasPending: 入口卡 N 是否 >0(与卡文案同口径的过滤器产物)。
    static func recordEntryImpressionOnce(hasPending: Bool) {
        guard !entryImpressionRecordedThisSession else { return }
        entryImpressionRecordedThisSession = true
        Telemetry.record(.reviewEntryImpression(hasPending: hasPending))
    }
}

// MARK: - Bundle 辅助

private extension Bundle {
    var shortVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }
}
