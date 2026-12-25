import Foundation

/// App Group 配置
enum AppGroupConfig {
    /// App Group 标识符
    static let identifier = "group.com.voicetodo.shared"

    /// Widget/AppIntent 写入后用于提示主 App 刷新的共享版本号
    static let externalChangeVersionKey = "VoiceTodoExternalChangeVersion"

    /// 启动 migration 已执行到的版本号(供 `TodoStore.init` 门闩用)。
    /// 每完成一组 migration 就推进,避免每次冷启动都全表扫描(详见
    /// docs/completed-todos-performance.md Step 6)。
    static let storeMigrationVersionKey = "VoiceTodoStoreMigrationVersion"

    /// 「到点提醒」总开关的 App Group 镜像键。
    /// 开关本体(`NotificationPlanner.enabledDefaultsKey`)存在 App 进程的
    /// `UserDefaults.standard`,Widget 扩展进程读不到自己的 standard 之外;
    /// intent 局部通知对账(`IntentNotificationReconciler`)在扩展内通过本镜像
    /// 尊重全局 OFF。缺省(从未写入)= true,与"用户从未拨过开关"的默认语义一致。
    static let notificationsEnabledMirrorKey = "todoNotificationsEnabledMirror"

    /// 「转写文本发送第三方 AI 处理」用户同意标志的 App Group 键。
    /// 主 App 在 onboarding 披露卡 / 运行时 gate 弹卡写入;Siri(AddTodoIntent)
    /// 在扩展进程发 AI 请求前读取——扩展进程读不到主 App 的 standard defaults,
    /// 只有 App Group 能跨进程传递。缺省(从未写入)= false:不做隐式默认同意,
    /// 所有用户都须经披露卡显式同意(上线前合规拍板 2026-10-08)。
    static let aiConsentGrantedKey = "aiProcessingConsentGranted"

    /// 用户同意时看到的是哪一版披露文案。早期版本只写布尔值、不写本键,读作 1。
    static let aiConsentVersionKey = "aiProcessingConsentVersion"
    /// 当前披露文案的版本。1 = 只说了语音转写文本;2(2026-12-25)= 加上拆小的标题、
    /// 复盘笔记、常用词和统计数字。**`aiconsent.body` 新增会发送的内容时必须加一**,
    /// 之前同意过的人会在下次用 AI 功能时重新确认;只改措辞不用动。
    static let aiConsentCurrentVersion = 2
    private static let widgetInteractionErrorTimestampKey = "VoiceTodoWidgetInteractionErrorTimestamp"
    private static let widgetInteractionErrorOperationKey = "VoiceTodoWidgetInteractionErrorOperation"
    private static let widgetInteractionErrorTodoIDKey = "VoiceTodoWidgetInteractionErrorTodoID"
    private static let widgetInteractionErrorMessageKey = "VoiceTodoWidgetInteractionErrorMessage"

    /// 共享容器 URL
    /// - Returns: App Group 共享容器路径
    /// P1 修复: 返回 Optional 而不是 fatalError
    static var sharedContainerURL: URL? {
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// App Group 共享 UserDefaults
    static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    /// 当前外部写入版本号
    static func currentExternalChangeVersion() -> Double {
        sharedDefaults()?.double(forKey: externalChangeVersionKey) ?? 0
    }

    /// 当前启动 migration 已执行到的版本号(0 = 从未跑过)。
    static func currentStoreMigrationVersion() -> Int {
        sharedDefaults()?.integer(forKey: storeMigrationVersionKey) ?? 0
    }

    /// 标记一组 migration 已完成,推进版本号。
    static func markStoreMigrationCompleted(version: Int) {
        guard let defaults = sharedDefaults() else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=markStoreMigrationCompleted identifier=\(identifier, privacy: .public)")
            return
        }
        defaults.set(version, forKey: storeMigrationVersionKey)
    }

    /// 标记 Widget/AppIntent 已修改共享数据
    static func markExternalDataChanged(date: Date = Date()) {
        guard let defaults = sharedDefaults() else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=markExternalDataChanged identifier=\(identifier, privacy: .public)")
            return
        }
        defaults.set(date.timeIntervalSince1970, forKey: externalChangeVersionKey)
    }

    /// 记录最近一次 Widget/AppIntent 交互失败，用于 Widget timeline 展示短提示。
    static func recordWidgetInteractionError(
        operation: WidgetInteractionOperation,
        todoID: UUID,
        messageKey: String = WidgetInteractionError.defaultMessageKey,
        date: Date = Date()
    ) {
        guard let defaults = sharedDefaults() else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=recordWidgetInteractionError identifier=\(identifier, privacy: .public) operation=\(operation.rawValue, privacy: .public) todoID=\(todoID.uuidString, privacy: .public)")
            return
        }
        recordWidgetInteractionError(
            operation: operation,
            todoID: todoID,
            messageKey: messageKey,
            date: date,
            defaults: defaults
        )
    }

    /// 记录最近一次 Widget/AppIntent 交互失败到指定 defaults，便于测试。
    static func recordWidgetInteractionError(
        operation: WidgetInteractionOperation,
        todoID: UUID,
        messageKey: String = WidgetInteractionError.defaultMessageKey,
        date: Date = Date(),
        defaults: UserDefaults
    ) {
        defaults.set(date.timeIntervalSince1970, forKey: widgetInteractionErrorTimestampKey)
        defaults.set(operation.rawValue, forKey: widgetInteractionErrorOperationKey)
        defaults.set(todoID.uuidString, forKey: widgetInteractionErrorTodoIDKey)
        defaults.set(messageKey, forKey: widgetInteractionErrorMessageKey)
    }

    /// 清除最近一次 Widget/AppIntent 交互失败提示。
    static func clearWidgetInteractionError() {
        guard let defaults = sharedDefaults() else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=clearWidgetInteractionError identifier=\(identifier, privacy: .public)")
            return
        }
        clearWidgetInteractionError(defaults: defaults)
    }

    /// 清除指定 defaults 中最近一次 Widget/AppIntent 交互失败提示，便于测试。
    static func clearWidgetInteractionError(defaults: UserDefaults) {
        defaults.removeObject(forKey: widgetInteractionErrorTimestampKey)
        defaults.removeObject(forKey: widgetInteractionErrorOperationKey)
        defaults.removeObject(forKey: widgetInteractionErrorTodoIDKey)
        defaults.removeObject(forKey: widgetInteractionErrorMessageKey)
    }

    /// 读取仍处于有效期内的 Widget/AppIntent 交互失败提示。
    static func currentWidgetInteractionError(
        now: Date = Date(),
        retention: TimeInterval = WidgetConfig.interactionErrorRetention
    ) -> WidgetInteractionError? {
        guard let defaults = sharedDefaults() else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=currentWidgetInteractionError identifier=\(identifier, privacy: .public)")
            return nil
        }
        return widgetInteractionError(from: defaults, now: now, retention: retention)
    }

    /// 读取指定 defaults 中仍处于有效期内的 Widget/AppIntent 交互失败提示。
    static func widgetInteractionError(
        from defaults: UserDefaults,
        now: Date = Date(),
        retention: TimeInterval = WidgetConfig.interactionErrorRetention
    ) -> WidgetInteractionError? {
        let timestamp = defaults.double(forKey: widgetInteractionErrorTimestampKey)
        guard timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        guard now.timeIntervalSince(date) <= retention else { return nil }
        guard let rawOperation = defaults.string(forKey: widgetInteractionErrorOperationKey),
              let operation = WidgetInteractionOperation(rawValue: rawOperation),
              let rawTodoID = defaults.string(forKey: widgetInteractionErrorTodoIDKey),
              let todoID = UUID(uuidString: rawTodoID) else {
            return nil
        }
        return WidgetInteractionError(
            timestamp: date,
            operation: operation,
            todoID: todoID,
            messageKey: defaults.string(forKey: widgetInteractionErrorMessageKey) ?? WidgetInteractionError.defaultMessageKey
        )
    }

    /// 写入「内容发送第三方 AI 处理」的同意结果(披露卡 agree 按钮调用),
    /// 同意时一并记下当前披露版本。
    /// `defaults` 仅供测试注入临时 suite;生产走共享容器。
    static func setAIConsentGranted(_ granted: Bool, defaults: UserDefaults? = nil) {
        let target = defaults ?? sharedDefaults()
        guard let target else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=setAIConsentGranted identifier=\(identifier, privacy: .public)")
            return
        }
        target.set(granted, forKey: aiConsentGrantedKey)
        if granted {
            target.set(aiConsentCurrentVersion, forKey: aiConsentVersionKey)
        } else {
            target.removeObject(forKey: aiConsentVersionKey)
        }
    }

    /// 读「内容发送第三方 AI 处理」同意状态;从未写入时回退 false(须显式同意),
    /// 同意的是旧版披露也算未同意。
    /// 主 App 与 Siri 扩展进程共用本读取口。`defaults` 仅供测试注入。
    static func aiConsentGranted(defaults: UserDefaults? = nil) -> Bool {
        guard let version = agreedAIConsentVersion(defaults: defaults) else { return false }
        return version >= aiConsentCurrentVersion
    }

    /// 以前同意过,但披露内容后来加了东西,需要重新确认。
    static func aiConsentNeedsRenewal(defaults: UserDefaults? = nil) -> Bool {
        guard let version = agreedAIConsentVersion(defaults: defaults) else { return false }
        return version < aiConsentCurrentVersion
    }

    /// 用户同意过的披露版本;没同意过为 nil。
    private static func agreedAIConsentVersion(defaults: UserDefaults?) -> Int? {
        guard let source = defaults ?? sharedDefaults(),
              source.object(forKey: aiConsentGrantedKey) as? Bool == true else { return nil }
        return source.object(forKey: aiConsentVersionKey) as? Int ?? 1
    }

    /// 镜像「到点提醒」总开关到 App Group(设置页拨动时调用)。
    /// `defaults` 仅供测试注入临时 suite;生产走共享容器。
    static func mirrorNotificationsEnabled(_ enabled: Bool, defaults: UserDefaults? = nil) {
        let target = defaults ?? sharedDefaults()
        guard let target else {
            VoiceTodoLog.widget.warning("app_group.defaults_unavailable kind=mirrorNotificationsEnabled identifier=\(identifier, privacy: .public)")
            return
        }
        target.set(enabled, forKey: notificationsEnabledMirrorKey)
    }

    /// 扩展进程读总开关镜像;从未写入时回退 true(= 默认开)。
    /// `defaults` 仅供测试注入临时 suite。
    static func mirroredNotificationsEnabled(defaults: UserDefaults? = nil) -> Bool {
        let source = defaults ?? sharedDefaults()
        return source?.object(forKey: notificationsEnabledMirrorKey) as? Bool ?? true
    }

    /// 读 App 进程 `UserDefaults.standard` 的总开关当前值(缺省 = true,与"从未拨过"语义一致)。
    /// 唯一事实源读取口:Siri(App 进程)intent 与启动镜像同步共用,避免默认语义多处漂移。
    /// `defaults` 仅供测试注入。
    static func notificationsEnabledInStandard(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: NotificationPlanner.enabledDefaultsKey) as? Bool ?? true
    }

    /// 启动同步:把 standard 的当前值灌进镜像。兜住"镜像机制上线前用户已拨 OFF,
    /// 镜像缺省被读成 true"的窗口(App 启动时调一次)。
    /// `standard`/`mirrorDefaults` 仅供测试注入(源与目标各自独立)。
    static func syncNotificationsEnabledMirrorFromStandard(
        standard: UserDefaults = .standard,
        mirrorDefaults: UserDefaults? = nil
    ) {
        mirrorNotificationsEnabled(notificationsEnabledInStandard(defaults: standard), defaults: mirrorDefaults)
    }

    /// SwiftData 数据库文件路径
    /// - Returns: 数据库文件完整路径
    /// P1 修复: 返回 Optional 而不是 crash
    static var databaseURL: URL? {
        return sharedContainerURL?.appendingPathComponent("VoiceTodo.sqlite")
    }

    /// 获取共享容器 URL（带错误处理）
    /// - Throws: 如果无法获取容器
    /// - Returns: 共享容器 URL
    static func getSharedContainerURL() throws -> URL {
        guard let url = sharedContainerURL else {
            throw VoiceTodoError.storageReadFailed("无法获取 App Group 容器: \(identifier)")
        }
        return url
    }

    /// 获取数据库 URL（带错误处理）
    /// - Throws: 如果无法获取路径
    /// - Returns: 数据库 URL
    static func getDatabaseURL() throws -> URL {
        guard let url = databaseURL else {
            throw VoiceTodoError.storageReadFailed("无法获取数据库路径")
        }
        return url
    }
}

/// Widget 交互类型。
enum WidgetInteractionOperation: String, Equatable {
    case toggleTodo
}

/// Widget 交互失败提示。
struct WidgetInteractionError: Equatable {
    static let defaultMessageKey = "widget.update_failed"

    let timestamp: Date
    let operation: WidgetInteractionOperation
    let todoID: UUID
    let messageKey: String

    var expiresAt: Date {
        timestamp.addingTimeInterval(WidgetConfig.interactionErrorRetention)
    }
}
