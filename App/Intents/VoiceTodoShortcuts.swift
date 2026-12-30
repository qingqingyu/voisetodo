import AppIntents

/// 注册 Siri 快捷指令短语。
///
/// 本地化:代码里只写开发语言(en)的短语;中文 / 日文短语在
/// `Resources/AppShortcuts.xcstrings`。中文短语若直接写在这里,会被系统当成英文
/// 环境的短语,中文 Siri 一条也匹配不到(表现为「不认识这个 App」)。
/// 改短语时两边同步:xcstrings 的 key 是每个 AppShortcut 的**第一条**英文短语。
/// App 名的中文别名见 Info.plist 的 `INAlternativeAppNames`。
///
/// 每个 AppShortcut 的 phrases 规则:
/// - `\(.applicationName)` → 系统 placeholder,自动替换为 App 显示名
/// - `\(\.$paramName)` → 必须**仅用于 AppEntity / AppEnum 参数**(Apple 平台限制)
///   String 参数不能放进 phrase(参见下方 AddTodoIntent 的 transcript 注释)
/// - 有默认值的参数(如 QueryTodosIntent.status)可不写进 phrase —— Siri 用默认值调用
/// - 带 `${todo}` / `${target}` 的短语,取值来自 `TodoEntityQuery.suggestedEntities()`;
///   待办变化后由 `TodoSystemIndex.refreshShortcutParameters()` 通知系统重新拉取。
///
/// 一个 App 最多 10 个 AppShortcut。没注册短语的 intent(CreateTodoIntent / ReopenTodoIntent)
/// 仍会出现在快捷指令 App 里,对系统同样可见。
struct VoiceTodoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        // 开始录音 —— 无参数 + openAppWhenRun,专供 Action Button / 锁屏 / 控制中心。
        // 放在第一位:Action Button 设置页按 provider 顺序列出 App 快捷指令,
        // 排在 AddTodoIntent 前面可避免用户误选那个会弹文本框的。
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Start recording in \(.applicationName)",
                "Record with \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.record.title",
            systemImageName: "mic.fill"
        )

        // 记录待办 —— 接收 transcript 字符串,不能用 $(param) placeholder,
        // 用户说"用 VoiceTodo 记录"后 Siri 通过 dialog 追问内容。
        // 注意:这个 intent 有必填 String 参数,从 Action Button 触发会弹键盘输入框
        // (非语音会话拿不到参数值)。想「一按就录音」请用上面的 StartRecordingIntent。
        AppShortcut(
            intent: AddTodoIntent(),
            phrases: [
                "Add todo in \(.applicationName)",
                "Record in \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.title",
            systemImageName: "checklist"
        )

        // 今天有什么 —— 零参数,最常见的一句问法(今天到期 + 今天的重复任务 + 已逾期)。
        AppShortcut(
            intent: GetTodayTodosIntent(),
            phrases: [
                "What's on today in \(.applicationName)",
                "Show today's todos in \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.today.title",
            systemImageName: "sun.max"
        )

        // 完成待办 —— `$todo` 是 TodoEntity,Siri 会通过自然语言解析("完成 [买菜]")。
        AppShortcut(
            intent: CompleteTodoIntent(),
            phrases: [
                "Complete \(\.$todo) in \(.applicationName)",
                "Mark \(\.$todo) as done in \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.complete.title",
            systemImageName: "checkmark.circle"
        )

        // 打开待办 —— 进详情页(OpenIntent,聚焦搜索点击也走它)。
        // 不用 "Show …":避免和「查询待办」「今天有什么」的 "Show … todos" 短语互相抢。
        AppShortcut(
            intent: OpenTodoIntent(),
            phrases: [
                "Open \(\.$target) in \(.applicationName)",
                "View \(\.$target) in \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.open.title",
            systemImageName: "arrow.up.forward.app"
        )

        // 删除待办 —— 同样依赖 TodoEntity 自然语言解析。
        AppShortcut(
            intent: DeleteTodoIntent(),
            phrases: [
                "Delete \(\.$todo) in \(.applicationName)",
                "Remove \(\.$todo) from \(.applicationName)"
            ],
            shortTitle: "siri.shortcut.delete.title",
            systemImageName: "trash"
        )

        // 查询待办 —— status / scope 都有默认值,phrase 不带参数时 Siri 走默认(未完成 + 不限时间)。
        AppShortcut(
            intent: QueryTodosIntent(),
            phrases: [
                "Show \(.applicationName) todos",
                "What's on my \(.applicationName) list"
            ],
            shortTitle: "siri.shortcut.query.title",
            systemImageName: "list.bullet"
        )
    }
}
