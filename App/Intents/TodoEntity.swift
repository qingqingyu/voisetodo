import AppIntents
import CoreSpotlight
import Foundation

/// Siri / 快捷指令 / Apple Intelligence / 聚焦搜索可识别的待办实体。
///
/// 将跨模块 DTO `TodoItemData` 映射为 AppEntity,让 Siri 能通过自然语言引用具体某条待办
/// (如"完成 [买菜]"、"删除 [健身]"里的"买菜"/"健身"通过 `TodoEntityQuery.entities(matching:)` 解析)。
/// 不依赖 SwiftData 类型,保持与既有 DTO 边界一致。
///
/// **`@Property` 字段**:暴露给快捷指令 App(「获取待办的截止日期」「按优先级过滤」这类
/// 动作的输入输出)和 Apple Intelligence 的结构化读取。只暴露用户自己能在详情页看到的字段,
/// 不暴露 rawTranscript / 日历事件 ID 这类内部字段。
///
/// **IndexedEntity**:未完成的待办由 `TodoSystemIndexSync` 写进系统聚焦索引
/// (Spotlight 搜得到,Apple Intelligence 也能按语义找到)。索引内容取自
/// `displayRepresentation`,所以那里的副标题刻意用**绝对日期**——相对日期(「明天」)
/// 写进索引后第二天就是错的。
struct TodoEntity: AppEntity, IndexedEntity {
    /// 实体稳定标识,复用 `TodoItem.id` (UUID)。
    let id: UUID

    /// 待办标题原文。用于 Siri 朗读与 snippet 列表。
    @Property(title: "siri.entity.todo.property.title")
    var title: String

    /// 备注(详情页的 detail)。
    @Property(title: "siri.entity.todo.property.notes")
    var notes: String?

    /// 截止时间。无日期的待办为 nil;重复任务为系列起点。
    @Property(title: "siri.entity.todo.property.due_date")
    var dueDate: Date?

    /// 完成状态。重复任务取「今天这一次」是否已完成(见 `TodoEntityFactory`),
    /// 而不是 `TodoItem.isCompleted`——后者对重复任务恒为 false。
    @Property(title: "siri.entity.todo.property.is_completed")
    var isCompleted: Bool

    /// 是否重复任务。
    @Property(title: "siri.entity.todo.property.is_recurring")
    var isRecurring: Bool

    /// 优先级,同时驱动 Siri snippet 中的红圈角标。
    @Property(title: "siri.entity.todo.property.priority")
    var priority: Priority

    /// 分类,同时驱动实体图标。
    @Property(title: "siri.entity.todo.property.category")
    var category: TodoCategory

    /// snippet 用的时间串(相对日期:「明天 · 15:00」「每周一」)。
    /// 构造时按当下计算,不进索引、不做实体属性。
    let dueText: String?

    /// 实体副标题 / 索引用的时间串(绝对日期:「12月31日 · 15:00」)。
    let scheduleText: String?

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "siri.entity.todo.title"
    static var defaultQuery = TodoEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        // `subtitle` 期望 LocalizedStringResource?,需要把 String?
        // 通过 map + 字符串插值字面量转换 —— LocalizedStringResource
        // 是 ExpressibleByStringInterpolation,在 map 返回类型推断为
        // LocalizedStringResource? 的上下文里 "\($0)" 会自动变成那个类型。
        let subtitleResource: LocalizedStringResource? = scheduleText.map { "\($0)" }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: subtitleResource ?? "",
            image: .init(systemName: category.sfSymbolName)
        )
    }

    /// 从跨模块 DTO 构造。AppEntity 永远不直接接受 SwiftData `TodoItem`。
    /// - Parameters:
    ///   - data: 待办 DTO。
    ///   - completedToday: 重复任务今天这一次是否已完成;非重复任务忽略此参数,
    ///     直接用 `data.isCompleted`。查库路径统一经 `TodoEntityFactory` 算好传入。
    ///   - now: 计算相对日期的「现在」(测试注入)。
    init(from data: TodoItemData, completedToday: Bool = false, now: Date = Date()) {
        // 先初始化普通存储属性,再给 @Property 赋值:@Property 的赋值走 wrapper 的
        // setter,要求 self 此时已完整初始化(backing storage 由声明处的 title 参数默认构造)。
        self.id = data.id
        self.dueText = Self.relativeDueText(for: data, now: now)
        self.scheduleText = Self.absoluteScheduleText(for: data)
        self.title = data.title
        self.notes = data.detail
        self.dueDate = data.dueDate
        self.isRecurring = data.recurrenceRule != nil
        self.isCompleted = data.recurrenceRule != nil ? completedToday : data.isCompleted
        self.priority = data.priority
        self.category = data.category
    }

    // MARK: - 时间串

    /// 相对日期版本(snippet 用)。规则与 App 内卡片一致:有重复规则时由规则自带日期范围,
    /// 结构化字段全空时才退回 AI 原文 dueHint。
    static func relativeDueText(for data: TodoItemData, now: Date) -> String? {
        TodoTimeDisplayComposer.compose(
            recurrenceRule: data.recurrenceRule,
            relativeDateText: data.dueDate.map { TodoRelativeDateFormatter.format($0, now: now) },
            timeText: timeText(for: data),
            dueHint: data.dueHint,
            timeBucketText: data.timeBucket?.localizedTitle
        )
    }

    /// 绝对日期版本(实体副标题 / 聚焦索引用),不随日期推移失效。
    static func absoluteScheduleText(for data: TodoItemData) -> String? {
        TodoTimeDisplayComposer.compose(
            recurrenceRule: data.recurrenceRule,
            relativeDateText: data.dueDate.map { $0.formatted(date: .abbreviated, time: .omitted) },
            timeText: timeText(for: data),
            dueHint: data.dueHint,
            timeBucketText: data.timeBucket?.localizedTitle
        )
    }

    private static func timeText(for data: TodoItemData) -> String? {
        guard data.hasDueTime, let dueDate = data.dueDate else { return nil }
        return dueDate.formatted(date: .omitted, time: .shortened)
    }
}
