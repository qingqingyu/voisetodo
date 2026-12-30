import Foundation

// MARK: - 枚举类型

/// 优先级
enum Priority: String, Codable, CaseIterable, Sendable {
    case low
    case normal
    case high

    /// 从原始字符串容错构造：大小写不敏感，未知/缺失回落 .normal。
    /// 用于解码 AI 响应这类不可信边界，避免单个未知值导致整次解码失败。
    static func tolerant(_ raw: String?) -> Priority {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let value = Priority(rawValue: raw) else {
            return .normal
        }
        return value
    }
}

/// 待办分类
enum TodoCategory: String, Codable, CaseIterable, Sendable {
    case work     // 工作
    case study    // 学习
    case life     // 生活
    case health   // 健康
    case finance  // 财务
    case social   // 社交
    case other    // 其他

    /// 从原始字符串容错构造：大小写不敏感，未知/缺失回落 .other。
    /// 用于解码 AI 响应这类不可信边界，避免单个未知值导致整次解码失败。
    static func tolerant(_ raw: String?) -> TodoCategory {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let value = TodoCategory(rawValue: raw) else {
            return .other
        }
        return value
    }

    var emoji: String {
        switch self {
        case .work: return "💼"
        case .study: return "📚"
        case .life: return "🏠"
        case .health: return "💪"
        case .finance: return "💰"
        case .social: return "👥"
        case .other: return "📌"
        }
    }

    /// 分类对应的 SF Symbol 名称——比 emoji 更统一可控（emoji 在不同平台渲染差异大，
    /// 且当前 AI 提取的 life 分类全是 🏠，没区分度）。用 SF Symbol + categoryColor
    /// 着色，形成一套视觉一致的图标体系。
    var sfSymbolName: String {
        switch self {
        case .work: return "briefcase.fill"
        case .study: return "book.fill"
        case .life: return "house.fill"
        case .health: return "heart.fill"
        case .finance: return "yensign.circle.fill"
        case .social: return "person.2.fill"
        case .other: return "tag.fill"
        }
    }

    /// 列表行用的线性(非 fill)变体。与 `sfSymbolName` 分开维护:
    /// App Intents 的实体图标、Review 页的小尺寸统计图标都要靠实心色块撑辨识度,
    /// 而 Today 列表的行图标要的是「不抢标题」的细描边——两种诉求不该共用一个映射。
    var outlineSymbolName: String {
        switch self {
        case .work: return "briefcase"
        case .study: return "book"
        case .life: return "house"
        case .health: return "heart"
        case .finance: return "yensign"
        case .social: return "person.2"
        case .other: return "tag"
        }
    }

    var displayName: String {
        switch self {
        case .work: return String(localized: "category.work")
        case .study: return String(localized: "category.study")
        case .life: return String(localized: "category.life")
        case .health: return String(localized: "category.health")
        case .finance: return String(localized: "category.finance")
        case .social: return String(localized: "category.social")
        case .other: return String(localized: "category.other")
        }
    }
}

/// 日历中某一天实际出现的一条待办。
struct TodoOccurrenceData: Identifiable, Codable, Hashable, Sendable {
    let todo: TodoItemData
    let occurrenceDate: Date
    var isCompleted: Bool
    /// 跨天事件的位置元数据(单天事件恒为 0/1)。详见 docs/multi-day-span-events.md。
    /// - spanIndex: 该 occurrence 在事件覆盖的所有自然日中的 0-based 索引
    /// - spanCount: 事件总天数(单天 = 1)
    let spanIndex: Int
    let spanCount: Int

    var id: String {
        "\(todo.id.uuidString)-\(Self.dayKey(for: occurrenceDate))"
    }

    /// 该 occurrence 是否来自规律任务(每日/每周/每月等)。
    /// 与 `isCompleted` 同风格,把"是否规律"判定从视图层上移到模型,
    /// 让 WarmTodoCard 等多处判定保持单一来源。
    var isRecurring: Bool {
        todo.recurrenceRule != nil
    }

    /// 跨天事件位置判定(单天事件:isSpanning=false / isSpanStart=true / isSpanEnd=true,语义安全)。
    var isSpanning: Bool { spanCount > 1 }
    var isSpanStart: Bool { spanIndex == 0 }
    var isSpanEnd: Bool { spanIndex == spanCount - 1 }

    init(
        todo: TodoItemData,
        occurrenceDate: Date,
        isCompleted: Bool,
        spanIndex: Int = 0,
        spanCount: Int = 1
    ) {
        self.todo = todo
        self.occurrenceDate = occurrenceDate
        self.isCompleted = isCompleted
        self.spanIndex = spanIndex
        self.spanCount = spanCount
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: date))
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}

// MARK: - AI 提取结果（从 API 返回的结构）

/// AI 自报的 due_date 来源标注（用于客户端白名单过滤）。
///
/// 解决 bug:任务标题里偶然出现的日期词(如 "prepare for Sunday")被 AI 误识别为
/// due_date。客户端只接受 `.userExplicit`,其他清空 due_date(由 TodoItem.from 处理)。
///
/// - userExplicit: 用户明确表达截止日("明天交房租"、"Submit report by Friday"、
///   "今晚/this evening"——时段词也算用户明确说了什么时候做)
/// - titleMention: 标题/上下文偶然提到("prepare for Sunday"、"周日聚会准备"),due_date 应为 null
/// - inferred: 极少使用——用户完全没提日期/时段、上下文指向唯一日期(2026-08-22 重定义,
///   与 AIProxy prompt 规则 4b 对齐;旧语义"今晚→inferred"会导致客户端清掉日期)
///
/// 向后兼容:旧 AI 响应没这字段,Codable 合成的 init(from:) 对 Optional 字段走
/// decodeIfPresent,缺失时返回 nil。客户端把 nil 视同非 userExplicit(保守清空,
/// 但若 rawTranscript 有明确时间状语会兜底恢复 —— 见 TodoItem.from)。
enum DueDateBasis: String, Codable {
    case userExplicit = "user_explicit"
    case titleMention = "title_mention"
    case inferred = "inferred"
}

/// 单条提取的待办（AI 返回格式）
struct ExtractedTodo: Identifiable, Codable {
    // 用 var 而非 let:流式期间 TodoExtractorService.reassignedIDs 会按 index 覆盖 id,
    // 保证同一逻辑 todo 跨 partial / final 帧 id 稳定,避免 ForEach 触发整批 removal + insertion
    // (即 ConfirmGroupedList transition 下的"卡片向右闪出"现象)。
    var id: UUID
    var title: String
    var detail: String
    /// AI 返回的 ISO 8601 绝对日期（"2026-07-15"），已结合参考日期换算。
    /// 优先于此前的 dueHint 文本解析——dueHint 会过期（"next Wednesday"下周含义就变了），
    /// 而 dueDate 是绝对日期，不会随时间推移产生歧义。
    var dueDate: Date?
    var dueHint: String?
    /// AI 结构化返回的明确钟点（"HH:mm"，24 小时制），无则 nil。与 dueHint（freeform 文本）互补。
    var dueTime: String?
    /// AI 返回的模糊时段；仅在没有明确钟点时存在。
    var timeBucket: TimeBucket?
    var recurrenceRule: RecurrenceRule?
    var priority: Priority
    var categoryHint: TodoCategory
    /// 多个提醒时间点(["15:00","17:00","19:00"]),AI schema 新增。nil = 无多时间提醒。
    var reminderTimes: [String]?
    /// 提前提醒的偏移分钟数(1...1440,最大提前 1 天)。nil = 准时提醒。
    /// AI 从"提前半小时提醒我"等表述抽取;解码时消毒,范围外一律归 nil。
    var reminderOffsetMinutes: Int?
    /// AI 自报的 due_date 来源(见 DueDateBasis)。nil = 旧响应/未提供,客户端走保守路径。
    var dueDateBasis: DueDateBasis?
    /// 本地附加的输入语言标识；AI 响应不会提供，离线恢复用于保留原 pending locale。
    var localeIdentifier: String?
    /// 用户在确认页编辑面板里手动改过 dueDate 的标记。
    /// 为 true 时 `applyDueDateBasisFilter` 直接放行,不再按 AI basis 白名单过滤——
    /// 该过滤器拦的是「AI 把标题里偶然出现的日期词误识别为 due_date」,
    /// 与「用户自己点了日历」无关。本地字段,不进 CodingKeys、不参与 encode
    /// (与 localeIdentifier 同待遇)。
    var dueDateUserEdited: Bool = false

    // 键名必须用隐式 camelCase：生产解码统一走 `JSONCoding.makeResponseDecoder()`
    // 的 `.convertFromSnakeCase`——该策略把 JSON 的 snake 键(due_date/time_bucket…)
    // 转成 camelCase 后再按 rawValue 查找。若这里写显式 snake rawValue，查找键与
    // 转换后的存储键永不相等，字段会被 decodeIfPresent 静默解成 nil(曾导致模型的
    // time_bucket/due_date/reminder_* 在生产 100% 丢失、靠下游兜底掩盖)。
    // encode 输出随之是 camelCase(仅测试/日志消费，无线上契约)。
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case detail
        case dueDate
        case dueHint
        case dueTime
        case timeBucket
        case recurrenceRule
        case recurrenceEnd  // 仅用于 init(from:) 解码 AI 返回的结构化截止边界
        case reminderTimes
        case reminderOffsetMinutes
        case dueDateBasis
        case priority
        case categoryHint
    }

    /// 自定义 encode：跳过 `recurrenceEnd` case。
    /// 这个字段只是 init(from:) 里的临时变量（解码后通过 RecurrenceEndResolver
    /// 算出 endDate 塞进 recurrenceRule），不需要持久化。
    /// 不写自定义 encode，Swift 合成的 Encodable 会要求 CodingKeys 所有 case
    /// 对应存储属性，编译报 "Type 'ExtractedTodo' does not conform to 'Encodable'"。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(detail, forKey: .detail)
        try container.encodeIfPresent(dueDate, forKey: .dueDate)
        try container.encodeIfPresent(dueHint, forKey: .dueHint)
        try container.encodeIfPresent(dueTime, forKey: .dueTime)
        try container.encodeIfPresent(timeBucket, forKey: .timeBucket)
        try container.encodeIfPresent(recurrenceRule, forKey: .recurrenceRule)
        try container.encodeIfPresent(reminderTimes, forKey: .reminderTimes)
        try container.encodeIfPresent(reminderOffsetMinutes, forKey: .reminderOffsetMinutes)
        try container.encodeIfPresent(dueDateBasis, forKey: .dueDateBasis)
        try container.encode(priority, forKey: .priority)
        try container.encode(categoryHint, forKey: .categoryHint)
        // 故意跳过 .recurrenceEnd 和 localeIdentifier——
        // recurrenceEnd 不持久化，localeIdentifier 由本地附加，AI 响应不包含。
    }

    init(
        id: UUID = UUID(),
        title: String,
        detail: String = "",
        dueDate: Date? = nil,
        dueHint: String? = nil,
        dueTime: String? = nil,
        timeBucket: TimeBucket? = nil,
        recurrenceRule: RecurrenceRule? = nil,
        priority: Priority = .normal,
        categoryHint: TodoCategory = .other,
        reminderTimes: [String]? = nil,
        reminderOffsetMinutes: Int? = nil,
        dueDateBasis: DueDateBasis? = nil,
        localeIdentifier: String? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.dueDate = dueDate
        self.dueHint = Self.sanitizeDueHint(dueHint)
        self.dueTime = Self.sanitizeDueTime(dueTime)
        // 明确钟点与模糊时段互斥。即使上游模型异常同时返回两者，
        // 也优先保留可精确执行的钟点，避免展示和分组发生冲突。
        // 模型漏给 time_bucket 时用 due_hint 原文反哺("明天下午"→afternoon),
        // 防止确认页显示对、落库后时段丢失(详见 TimeBucket.resolved(explicit:hint:hasDueTime:))。
        self.timeBucket = TimeBucket.resolved(
            explicit: timeBucket,
            hint: self.dueHint,
            hasDueTime: self.dueTime != nil
        )
        self.recurrenceRule = RecurrenceRuleResolver.ruleWithInferredEndDate(
            recurrenceRule,
            dueHint: dueHint,
            title: title,
            detail: detail
        )
        self.priority = priority
        self.categoryHint = categoryHint
        // reminderTimes: 逐条过 sanitizeDueTime(校验 "HH:mm" 格式),非法值过滤掉
        self.reminderTimes = reminderTimes?.compactMap { Self.sanitizeDueTime($0) }
        self.reminderTimes = self.reminderTimes?.isEmpty == false ? self.reminderTimes : nil
        self.reminderOffsetMinutes = Self.sanitizeReminderOffset(reminderOffsetMinutes)
        self.dueDateBasis = dueDateBasis
        self.localeIdentifier = localeIdentifier
    }

    /// 全局默认提前量回填:带钟点(dueTime != nil)且未解析出提前量时填入 defaultOffset,
    /// 其余情况原样返回 self。只在待办"出生"(草稿构造/补钟点)时调用——
    /// 用户显式选"准时"后不得再回填,否则永远选不回准时。
    /// defaultOffset 过不了消毒(非 1...1440)同样不回填,脏值按"无默认"处理。
    func backfilledDefaultReminderOffset(_ defaultOffset: Int?) -> ExtractedTodo {
        guard dueTime != nil,
              reminderOffsetMinutes == nil,
              let sanitized = Self.sanitizeReminderOffset(defaultOffset) else { return self }
        var copy = self
        copy.reminderOffsetMinutes = sanitized
        return copy
    }

    /// 解析 AI 返回的 ISO 8601 日期串（"2026-07-15"）。固定 en_US_POSIX 防 locale 漂移。
    private static let isoDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 过滤 AI 可能返回的伪 null 值（如 "null"、"None"、"none"）
    private static func sanitizeDueHint(_ hint: String?) -> String? {
        guard let hint = hint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hint.isEmpty,
              hint.lowercased() != "null",
              hint.lowercased() != "none" else {
            return nil
        }
        return hint
    }

    /// 过滤伪 null 并校验 "HH:mm" 格式；非法一律视为无时间，避免脏值流入下游。
    private static func sanitizeDueTime(_ time: String?) -> String? {
        guard let normalized = sanitizeDueHint(time),
              TodoDueTimeResolver.parse(normalized) != nil else {
            return nil
        }
        return normalized
    }

    /// 提醒提前量消毒:合法区间 1...1440(最大提前 1 天)。0、负数、超界、nil 一律视为"准时"。
    /// 归 nil 而非钳制——0 本身无意义(准时用 nil 表达),脏值按"AI 没说"处理。
    private static func sanitizeReminderOffset(_ minutes: Int?) -> Int? {
        guard let minutes, (1...ReminderOffsetConfig.maxMinutes).contains(minutes) else { return nil }
        return minutes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let referenceDate = decoder.userInfo[.recurrenceReferenceDate] as? Date ?? Date()
        let calendar = decoder.userInfo[.recurrenceCalendar] as? Calendar ?? .current
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        // title 容错：缺失/null/空白时从 detail 派生，避免单条缺 title 导致整批 ExtractionResult 解码失败。
        // 同时做长度保护：AI 可能返回异常超长串，截断到合理上限（200，远大于正常标题，不影响常规内容）。
        let rawTitle = (try container.decodeIfPresent(String.self, forKey: .title) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        title = TextUtils.truncateTitle(from: rawTitle.isEmpty ? detail : rawTitle, maxLength: 200)
        // AI 返回的 ISO 8601 绝对日期（"2026-07-15"），优先于 dueHint 文本解析
        if let dueDateString = try container.decodeIfPresent(String.self, forKey: .dueDate),
           let parsed = Self.isoDateFormatter.date(from: dueDateString.trimmingCharacters(in: .whitespacesAndNewlines)) {
            dueDate = parsed
        } else {
            dueDate = nil
        }
        let rawDueHint = try container.decodeIfPresent(String.self, forKey: .dueHint)
        dueHint = Self.sanitizeDueHint(rawDueHint)
        let rawDueTime = try container.decodeIfPresent(String.self, forKey: .dueTime)
        dueTime = Self.sanitizeDueTime(rawDueTime)
        // 上游可能没有完全遵守 JSON 约束；明确钟点优先，丢弃冲突的模糊时段。
        // explicit 优先;模型漏给 time_bucket 时用 due_hint 原文反哺("明天下午"→afternoon),
        // 防止确认页显示对、落库后时段丢失(详见 TimeBucket.resolved(explicit:hint:hasDueTime:))。
        timeBucket = TimeBucket.resolved(
            explicit: TimeBucket.explicit(from: try container.decodeIfPresent(String.self, forKey: .timeBucket)),
            hint: dueHint,
            hasDueTime: dueTime != nil
        )
        // 结构化截止边界（模型归一化产出，只分类不算日期）；malformed 一律吞成 nil，不炸整条解码。
        let recurrenceEnd = (try? container.decodeIfPresent(RecurrenceEnd.self, forKey: .recurrenceEnd)) ?? nil
        // 重复起始日：优先用 AI 算好的 dueDate，其次文本解析，无则回落今天。
        let recurrenceStart = dueDate ??
            TodoDueDateResolver.resolve(
            dueHint: dueHint,
            title: title,
            detail: detail,
            referenceDate: referenceDate,
            calendar: calendar
        ) ?? calendar.startOfDay(for: referenceDate)
        // 截止优先级：模型 end_date（绝对） > 结构化 recurrence_end（客户端确定性算） > 文本兜底（未来N天）> nil。
        let structuredEndDate = RecurrenceEndResolver.resolve(
            recurrenceEnd,
            start: recurrenceStart,
            today: referenceDate,
            calendar: calendar
        )
        if container.contains(.recurrenceRule) {
            let decodedRule = try? container.decodeIfPresent(RecurrenceRule.self, forKey: .recurrenceRule)
            if var rule = decodedRule ?? nil, rule.isValid {
                if rule.endDate == nil, let structuredEndDate {
                    rule.endDate = structuredEndDate
                }
                recurrenceRule = RecurrenceRuleResolver.ruleWithInferredEndDate(
                    rule,
                    dueHint: dueHint,
                    title: title,
                    detail: detail,
                    referenceDate: referenceDate,
                    calendar: calendar
                )
            } else {
                recurrenceRule = nil
            }
        } else {
            var resolvedRule = RecurrenceRuleResolver.resolve(
                dueHint: dueHint,
                title: title,
                detail: detail,
                referenceDate: referenceDate,
                calendar: calendar
            )
            if var rule = resolvedRule, rule.endDate == nil, let structuredEndDate {
                rule.endDate = structuredEndDate
                resolvedRule = rule
            }
            recurrenceRule = resolvedRule
        }
        // 容错解码：AI 返回表外的 priority/category 值时回落默认值，而非让整次解码失败
        // reminder_times: 多个提醒时间点(schema 新增),malformed 一律吞成 nil
        reminderTimes = (try? container.decodeIfPresent([String].self, forKey: .reminderTimes)) ?? nil
        // reminder_offset_minutes: 提前提醒偏移;类型错/范围外归 nil(准时)
        reminderOffsetMinutes = Self.sanitizeReminderOffset(
            (try? container.decodeIfPresent(Int.self, forKey: .reminderOffsetMinutes)) ?? nil
        )
        priority = Priority.tolerant(try container.decodeIfPresent(String.self, forKey: .priority))
        categoryHint = TodoCategory.tolerant(try container.decodeIfPresent(String.self, forKey: .categoryHint))
        // due_date_basis:AI 自报的 due_date 来源,applyDueDateBasisFilter 白名单的输入。
        // 回归教训:这里曾漏赋值——Optional 存储属性被 Swift 隐式置 nil,生产解码
        // 100% 丢 basis,白名单把所有 AI 日期当"非 user_explicit"清空
        // (确认页卡片显示日期、Add 后落「选日期」的展示/落库分裂)。
        // malformed 枚举(模型本地化字面量)decode 会 throw,吞成 nil 走保守路径,
        // 与 priority/category 的容错口径一致。
        dueDateBasis = (try? container.decodeIfPresent(DueDateBasis.self, forKey: .dueDateBasis)) ?? nil
        localeIdentifier = nil
    }
}

/// AI 提取的完整结果
struct ExtractionResult: Codable {
    let todos: [ExtractedTodo]
    let ignored: String

    /// Memberwise init（业务代码 / Preview / 测试 fixture 用）。
    /// 加了自定义 init(from:) 后 Swift 不再合成默认 memberwise init，需显式声明。
    init(todos: [ExtractedTodo], ignored: String) {
        self.todos = todos
        self.ignored = ignored
    }

    /// 自定义解码：AI 偶尔返回 `"ignored": null` 或省略字段，
    /// 用默认 decode 会抛 DecodingError.valueNotFound 导致整次抽取失败（已有 1 条 todo 也会丢）。
    /// 兜底为空串，保持外部类型 String 不变，调用方（日志/测试）零感知。
    /// 命中兜底时记 warning 日志，便于线上追踪 AI 输出质量（日志分析 AI 可识别该模式）。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        todos = try container.decodeIfPresent([ExtractedTodo].self, forKey: .todos) ?? []
        // 提到局部变量避免 autoclosure 捕获 mutating self。
        let todosCount = todos.count
        // 区分 null/缺失 vs 合法 String：前者走兜底并记日志，后者正常返回。
        if let ignoredValue = try? container.decode(String.self, forKey: .ignored) {
            ignored = ignoredValue
        } else {
            ignored = ""
            VoiceTodoLog.extractor.warning("extract.result.ignored_fallback reason=null_or_missing todosCount=\(todosCount)")
        }
    }
}

/// 文本工具（enum namespace）
enum TextUtils {
    /// 智能截断标题：在指定长度内寻找标点/空格作为截断点，避免截断在单词中间
    /// - Parameters:
    ///   - text: 原始文本
    ///   - maxLength: 最大长度
    /// - Returns: 截断后的标题
    static func truncateTitle(from text: String, maxLength: Int = 20) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= maxLength {
            return trimmed
        }
        let prefix = trimmed.prefix(maxLength)
        if let lastBreak = prefix.lastIndex(where: { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == "。" || $0 == "、" }) {
            return String(trimmed[...lastBreak]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(prefix)
    }
}

// MARK: - 跨模块传递的通用数据类型（不依赖 SwiftData）

/// 详情页提交给存储层的一次完整更新。
///
/// 将相关字段收拢为一个命令对象，后续扩展详情字段时无需修改所有协议和方法签名。
/// 字段 nil 语义：
/// - `title`：始终提供，直接覆盖。
/// - `detail`：nil = 清空备注，非 nil = 替换。
/// - `dueDate`：nil = 清除日期，非 nil = 设置日期。
/// - `hasDueTime`：无 `dueDate` 时归一化为 false；否则直接覆盖。
/// - `timeBucket`：nil = 不保留模糊时段（有钟点或 .anytime 时 init 会自动归零）。
/// - `recurrenceRule`：nil = 清除重复规则（会删除已记录的完成），非 nil = 设置规则（重置完成状态）。
/// - `category`、`priority`：nil = 保留原值，非 nil = 替换。
/// - `dueHint`：nil = 保留原值，空字符串 = 清除，非空 = 替换。
/// - `reminderOffsetMinutes`：nil = 保留原值，0 = 清除(准时)，1...1440 = 设置提前量。
///   三态设计防误清：HomeView 快捷改时间 / updateTime 等只改其他字段的调用点
///   不传该字段(默认 nil)，不会把用户已设的提前提醒静默清掉——与 category/priority 契约对齐。
///   清除/设置仅在有钟点时有意义，应用层(updateFull)在 hasDueTime == false 时强制清 nil。
struct TodoDetailUpdate: Sendable {
    let title: String
    let detail: String?
    let category: TodoCategory?
    let priority: Priority?
    let dueDate: Date?
    let hasDueTime: Bool
    let timeBucket: TimeBucket?
    let dueHint: String?
    let recurrenceRule: RecurrenceRule?
    /// 提醒提前量(三态,见上)。应用与钳制逻辑在 TodoStore.updateFull。
    let reminderOffsetMinutes: Int?
    /// 跨天事件闭区间结束时刻。nil = 清除跨天(单天语义)。
    /// 在 init 里调 `TodoSpan.normalized` 应用 4 条不变式,详见 docs/multi-day-span-events.md Step 2。
    let eventEndDate: Date?

    init(
        title: String,
        detail: String?,
        category: TodoCategory?,
        priority: Priority?,
        dueDate: Date?,
        hasDueTime: Bool,
        timeBucket: TimeBucket?,
        dueHint: String?,
        recurrenceRule: RecurrenceRule?,
        reminderOffsetMinutes: Int? = nil,
        eventEndDate: Date? = nil
    ) {
        self.title = title
        self.detail = detail
        self.category = category
        self.priority = priority
        self.dueDate = dueDate
        let normalizedHasDueTime = dueDate != nil && hasDueTime
        self.hasDueTime = normalizedHasDueTime
        // 有钟点时丢弃模糊时段：TimeBucketResolver 也以钟点优先推导，
        // 在此处归零可避免持久化一个与钟点矛盾的 timeBucket。
        self.timeBucket = normalizedHasDueTime || timeBucket == .anytime ? nil : timeBucket
        self.dueHint = dueHint
        self.reminderOffsetMinutes = reminderOffsetMinutes
        let normalizedRecurrence = recurrenceRule?.isValid == true ? recurrenceRule : nil
        self.recurrenceRule = normalizedRecurrence
        // 跨天事件归一化:应用 4 条不变式(dueDate == nil / hasRecurrence / 退化 / 截断)。
        // 用 Calendar.current 与 RecurrenceRule.occurs(on:) 等既有路径口径一致。
        self.eventEndDate = TodoSpan.normalized(
            eventEndDate: eventEndDate,
            dueDate: dueDate,
            hasRecurrence: normalizedRecurrence != nil,
            calendar: .current
        )
    }
}

/// 待办数据传输对象，用于跨模块传递
/// Agent D 的 UI 和 Widget 只依赖这个类型，不需要知道 SwiftData 的存在
struct TodoItemData: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var title: String
    var detail: String?
    var dueHint: String?
    var dueDate: Date?
    /// dueDate 是否携带明确钟点：true 时系统日历写"定时事件"，false 写"全天事件"。
    var hasDueTime: Bool
    /// 用户或 AI 显式给出的模糊时段；nil 由明确钟点推导或显示为“随时”。
    var timeBucket: TimeBucket?
    var recurrenceRule: RecurrenceRule?
    var priority: Priority
    var category: TodoCategory
    /// 多个提醒时间点(["15:00","17:00"]),nil = 无。
    var reminderTimes: [String]?
    /// 提前提醒的偏移分钟数(1...1440)。nil = 准时提醒(在 dueDate 时刻触发)。
    /// 通知调度层负责减偏移;只在 hasDueTime == true 时有意义。
    var reminderOffsetMinutes: Int?
    var isCompleted: Bool
    var completedAt: Date?
    var createdAt: Date
    var rawTranscript: String?
    var needsAIProcessing: Bool
    var sortOrder: Int
    var systemCalendarEventIdentifier: String?
    /// 创建时的语言标识（如 "zh-Hans" / "en-US"），用于词汇学习按正确 locale 归档。
    /// Optional：旧数据为 nil，回退到 voiceInput.currentLocale。
    var localeIdentifier: String?
    /// AI 提取结果来源标签。`.rawFallback / .unparsed` 的条目在 Today 页应进「没能识别」分组。
    /// 详见 `ExtractionOutcome`。
    var extractionOutcome: ExtractionOutcome
    /// todo 的数据来源(语音/日历导入/协作)。详见 `TodoSource`。
    /// 第一版本撞车检测只对 `.voice` 触发;`.calendarImport` 是日历镜像,不再撞车检测。
    var source: TodoSource
    /// 关联的系统日历事件 ID(场景 2「事件当父节点挂子任务」用)。
    /// 第一版本只预留字段,UI 不写入。
    var parentCalendarEventIdentifier: String?

    /// 跨天事件的闭区间结束时刻。nil = 单天事件(绝大多数)。
    /// 命名避开 endDate:本类型已有 `recurrenceRule.endDate`(重复系列的终点),
    /// 三者语义完全不同,必须靠名字区分。
    /// 覆盖天数 = [startOfDay(dueDate) ... startOfDay(eventEndDate)]。
    /// 因此"周四 22:00 → 周五 02:00 通宵"天然覆盖周四 + 周五两天。
    /// 详见 docs/multi-day-span-events.md。
    var eventEndDate: Date?

    /// 划掉时刻(复盘「处理没做完的」里的主动放弃,与 delete 分开)。nil = 未划掉。
    /// Optional:参与 UI 测试 `--todos-data` JSON 解码,旧 payload 缺该键时合成
    /// Codable 走 decodeIfPresent 解出 nil,解码兼容。
    var abandonedAt: Date?
    /// 拆小后指向原任务。nil = 非拆小产物。Optional 同上,解码兼容。
    var parentTodoId: UUID?
    /// 「稍后」大任务的步骤清单(JSON,见 `LaterStepPlan`)。nil = 没拆过。
    var stepPlanRaw: String?
    /// 最近一次放进稍后、拿走一步或做完一步的时间。nil 时用 `createdAt`。
    var laterSince: Date?

    init(
        id: UUID = UUID(),
        title: String,
        detail: String? = nil,
        dueHint: String? = nil,
        dueDate: Date? = nil,
        hasDueTime: Bool = false,
        timeBucket: TimeBucket? = nil,
        recurrenceRule: RecurrenceRule? = nil,
        priority: Priority = .normal,
        category: TodoCategory = .other,
        reminderTimes: [String]? = nil,
        reminderOffsetMinutes: Int? = nil,
        isCompleted: Bool = false,
        completedAt: Date? = nil,
        createdAt: Date = Date(),
        rawTranscript: String? = nil,
        needsAIProcessing: Bool = false,
        sortOrder: Int = 0,
        systemCalendarEventIdentifier: String? = nil,
        localeIdentifier: String? = nil,
        extractionOutcome: ExtractionOutcome = .parsed,
        source: TodoSource = .voice,
        parentCalendarEventIdentifier: String? = nil,
        eventEndDate: Date? = nil,
        abandonedAt: Date? = nil,
        parentTodoId: UUID? = nil,
        stepPlanRaw: String? = nil,
        laterSince: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.dueHint = dueHint
        self.dueDate = dueDate
        self.hasDueTime = hasDueTime
        // 已有明确钟点时，时段由钟点推导，不能保留独立的模糊时段。
        self.timeBucket = hasDueTime || timeBucket == .anytime ? nil : timeBucket
        self.recurrenceRule = recurrenceRule
        self.priority = priority
        self.category = category
        self.reminderTimes = reminderTimes
        self.reminderOffsetMinutes = reminderOffsetMinutes
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.rawTranscript = rawTranscript
        self.needsAIProcessing = needsAIProcessing
        self.sortOrder = sortOrder
        self.systemCalendarEventIdentifier = systemCalendarEventIdentifier
        self.localeIdentifier = localeIdentifier
        self.extractionOutcome = extractionOutcome
        self.source = source
        self.parentCalendarEventIdentifier = parentCalendarEventIdentifier
        self.eventEndDate = eventEndDate
        self.abandonedAt = abandonedAt
        self.parentTodoId = parentTodoId
        self.stepPlanRaw = stepPlanRaw
        self.laterSince = laterSince
    }

    /// 从 ExtractedTodo 创建（AI 提取结果转 DTO）[v2]
    init(from extracted: ExtractedTodo, rawTranscript: String? = nil) {
        self.id = extracted.id
        self.title = extracted.title
        self.detail = extracted.detail.isEmpty ? nil : extracted.detail
        self.dueHint = extracted.dueHint
        // 优先用 AI 算好的绝对日期（dueDate），其次文本解析兜底。
        // dueDate 不会过期；dueHint 文本（"next Wednesday"）会随时间推移含义漂移。
        let resolvedDate = extracted.dueDate ??
            TodoDueDateResolver.resolve(
                dueHint: extracted.dueHint,
                title: extracted.title,
                detail: extracted.detail
            )
        let timed = TodoDueTimeResolver.combine(date: resolvedDate, dueTime: extracted.dueTime)
        // 时段⇒今天：只有模糊时段没日期时补今天，让任务落进「今日/时段」而非 Unscheduled。
        self.dueDate = TodoScheduleDefaults.effectiveDueDate(
            resolvedDate: timed.date,
            hasDueTime: timed.hasTime,
            timeBucket: extracted.timeBucket
        )
        self.hasDueTime = timed.hasTime
        self.timeBucket = timed.hasTime ? nil : extracted.timeBucket
        self.recurrenceRule = extracted.recurrenceRule
        self.priority = extracted.priority
        self.category = extracted.categoryHint
        self.reminderTimes = extracted.reminderTimes
        // 无钟点时提前量无意义,不落 DTO(与 TodoItem.from(extracted:) 的门控一致)
        self.reminderOffsetMinutes = timed.hasTime ? extracted.reminderOffsetMinutes : nil
        self.isCompleted = false
        self.completedAt = nil
        self.createdAt = Date()
        self.rawTranscript = rawTranscript
        self.needsAIProcessing = false
        self.sortOrder = 0
        self.systemCalendarEventIdentifier = nil
        self.localeIdentifier = extracted.localeIdentifier
        self.extractionOutcome = .parsed
        self.source = .voice
        self.parentCalendarEventIdentifier = nil
        // AI 不产出跨天(v1 不动 prompt),走 init(from:) 的 DTO 永远是单天
        self.eventEndDate = nil
        // AI 路径不产出划掉/拆小(复盘流程才有),恒 nil
        self.abandonedAt = nil
        self.parentTodoId = nil
        self.stepPlanRaw = nil
        self.laterSince = nil
    }
}
