import Foundation
import SwiftData

/// 待办事项 SwiftData 模型
@Model
final class TodoItem {
    // MARK: - Properties

    @Attribute(.unique) var id: UUID
    var title: String
    var detail: String?
    var dueHint: String?
    var dueDate: Date?
    /// dueDate 是否携带明确钟点：true 写系统日历"定时事件"，false 写"全天事件"。
    /// 带默认值 → SwiftData 轻量迁移，旧数据自动补 false。
    var hasDueTime: Bool = false
    /// 显式模糊时段。Optional 字段让旧数据保持 nil，并由展示层从钟点推导。
    var timeBucketRaw: String?
    var recurrenceFrequencyRaw: String?
    var recurrenceWeekdaysRaw: String?
    var recurrenceDayOfMonth: Int?
    var recurrenceEndDate: Date?
    /// 重复间隔(每 N 个周期)。默认 1 → SwiftData 轻量迁移,旧数据自动补 1。
    var recurrenceInterval: Int = 1
    /// 多个提醒时间点(JSON 数组字符串,如 "[\"15:00\",\"17:00\"]")。nil = 无多时间提醒。
    var reminderTimesRaw: String?
    /// 提前提醒的偏移分钟数(1...1440,nil = 准时)。纯 Int optional,SwiftData 原生存储,
    /// 轻量迁移旧数据自动补 nil(与 eventEndDate 同模式)。
    var reminderOffsetMinutes: Int?
    /// `reminderTimes` 的内存缓存:首次解码后复用,避免每次属性访问都重建
    /// JSONDecoder 解码——`refreshTodos()` 全量 `toData()` 时会被放大成
    /// O(条数 × 访问次数) 的主线程 JSON 开销。不参与持久化。
    /// nil = 尚未解码;空数组 = 已解码但为空或解码失败(两者对外都呈现 nil)。
    @Transient private var reminderTimesCache: [String]? = nil
    var priorityRaw: String
    var categoryRaw: String
    var isCompleted: Bool
    var completedAt: Date?
    var createdAt: Date
    var rawTranscript: String?
    var needsAIProcessing: Bool
    var sortOrder: Int
    var systemCalendarEventIdentifier: String?
    /// 创建时的语言标识（如 "zh-Hans" / "en-US"），用于词汇学习按正确 locale 归档。
    /// Optional 字段：旧数据为 nil，回退到 voiceInput.currentLocale。
    var localeIdentifier: String?

    /// AI 提取结果来源标签(原始字符串)。默认 `.parsed` → SwiftData 轻量迁移,
    /// 旧数据自动补 `.parsed`(等同「过去所有成功提取的 todo」语义)。
    /// 通过 computed `extractionOutcome` 类型安全访问。
    ///
    /// - Migration: 与 `hasDueTime` 同模式:新增 default-value stored property,
    ///   不需要 `VersionedSchema` / `SchemaMigrationPlan`。`VoiceTodoSchema.schema`
    ///   注册的仍是同一个 `TodoItem` 类,无需追加。
    var extractionOutcomeRaw: String = ExtractionOutcome.parsed.rawValue

    /// todo 数据来源(原始字符串)。默认 `.voice` → SwiftData 轻量迁移,
    /// 旧数据自动补 `.voice`(等同「过去所有 todo 都是语音/手动输入」语义)。
    /// 通过 computed `source` 类型安全访问。与 `extractionOutcomeRaw` 同模式。
    var sourceRaw: String = TodoSource.voice.rawValue
    /// 关联的系统日历事件 ID(场景 2「事件当父节点挂子任务」用)。
    /// Optional 字段,旧数据为 nil。第一版本只预留,UI 不写入。
    var parentCalendarEventIdentifier: String?

    /// 跨天事件的闭区间结束时刻。nil = 单天事件(绝大多数)。
    /// Optional + SwiftData 轻量迁移:旧数据自动补 nil(与 hasDueTime / extractionOutcomeRaw 同模式)。
    /// 命名避开 endDate:本类已有 `recurrenceEndDate`(重复系列的终点),
    /// RecurrenceRule 也有 `endDate` —— 三者语义完全不同,必须靠名字区分。
    /// 覆盖天数 = [startOfDay(dueDate) ... startOfDay(eventEndDate)]。
    /// 因此"周四 22:00 → 周五 02:00 通宵"天然覆盖周四 + 周五两天。
    /// 详见 docs/multi-day-span-events.md。
    var eventEndDate: Date?

    /// 划掉时刻(复盘「处理没做完的」里的主动放弃)。nil = 未划掉。
    /// **必须和删除分开**:删除是数据消失,划掉是一个有意义的决定,要进复盘账本、
    /// 要能撤销、**要留在完成率的分母里**(拍板 1——否则复盘变成洗数据的机器)。
    /// 语义上与 isCompleted 正交:划掉的任务 isCompleted 仍为 false。
    /// Optional + SwiftData 轻量迁移,旧数据自动补 nil(与 eventEndDate 同模式)。
    var abandonedAt: Date?

    /// 拆小后指向原任务(复盘「拆小」动作创建的子任务用)。nil = 非拆小产物。
    /// Optional + SwiftData 轻量迁移,旧数据自动补 nil。
    var parentTodoId: UUID?

    /// 「稍后」大任务的步骤清单(JSON,见 `LaterStepPlan`)。nil = 没拆过。
    /// 与复盘「拆小」不同:有步骤清单的原任务**不写** `abandonedAt`,它一直在,
    /// 只是有一步在今天时先藏起来(规则见 `LaterSteps.hiddenIDs`)。
    /// Optional + SwiftData 轻量迁移,旧数据自动补 nil。
    var stepPlanRaw: String?

    /// 最近一次放进稍后、拿走一步或做完一步的时间。nil 时用 `createdAt`。
    /// Optional + SwiftData 轻量迁移,旧数据自动补 nil。
    var laterSince: Date?

    // MARK: - Indexes

    /// 热查询排序/过滤用字段的索引。纯 additive,走 SwiftData 轻量迁移
    /// (与 `hasDueTime` / `extractionOutcomeRaw` / `sourceRaw` 同模式,
    /// `VoiceTodoSchema.schema` 无需改动)。部署目标 iOS 26,远超 #Index 要求的 iOS 18。
    /// ⚠️ 升级风险:Widget 的 `readOnly()` 容器首次打开旧库时要构建索引,可能失败。
    /// 需用已有数据的旧库实测(见 docs/completed-todos-performance.md §6.4)。
    #Index<TodoItem>([\.sortOrder], [\.isCompleted], [\.completedAt], [\.dueDate], [\.needsAIProcessing])

    // MARK: - Computed Properties

    /// 优先级（类型安全访问）
    var priority: Priority {
        get { Priority(rawValue: priorityRaw) ?? .normal }
        set { priorityRaw = newValue.rawValue }
    }

    /// 分类（类型安全访问）
    var category: TodoCategory {
        get { TodoCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }

    /// 显式模糊时段；`.anytime` 规范化为 nil，避免阻断精确钟点的展示推导。
    var timeBucket: TimeBucket? {
        get { hasDueTime ? nil : TimeBucket.explicit(from: timeBucketRaw) }
        set { timeBucketRaw = hasDueTime || newValue == .anytime ? nil : newValue?.rawValue }
    }

    /// AI 提取结果来源(类型安全)。Raw 写入失败时回退到 `.parsed`,
    /// 避免历史脏数据(如手动改库)让 UI 整组下线。
    var extractionOutcome: ExtractionOutcome {
        get { ExtractionOutcome(rawValue: extractionOutcomeRaw) ?? .parsed }
        set { extractionOutcomeRaw = newValue.rawValue }
    }

    /// todo 数据来源(类型安全)。Raw 写入失败时回退到 `.voice`。
    var source: TodoSource {
        get { TodoSource(rawValue: sourceRaw) ?? .voice }
        set { sourceRaw = newValue.rawValue }
    }

    // MARK: - Initialization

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
        isCompleted: Bool = false,
        completedAt: Date? = nil,
        createdAt: Date = Date(),
        rawTranscript: String? = nil,
        needsAIProcessing: Bool = false,
        sortOrder: Int = 0,
        systemCalendarEventIdentifier: String? = nil,
        localeIdentifier: String? = nil,
        reminderTimes: [String]? = nil,
        reminderOffsetMinutes: Int? = nil,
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
        self.timeBucketRaw = hasDueTime || timeBucket == .anytime ? nil : timeBucket?.rawValue
        self.recurrenceFrequencyRaw = recurrenceRule?.frequency.rawValue
        self.recurrenceInterval = recurrenceRule?.interval ?? 1
        self.recurrenceWeekdaysRaw = Self.encodeWeekdays(recurrenceRule?.weekdays ?? [])
        self.recurrenceDayOfMonth = recurrenceRule?.dayOfMonth
        self.recurrenceEndDate = recurrenceRule?.endDate
        self.priorityRaw = priority.rawValue
        self.categoryRaw = category.rawValue
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.rawTranscript = rawTranscript
        self.needsAIProcessing = needsAIProcessing
        self.sortOrder = sortOrder
        self.systemCalendarEventIdentifier = systemCalendarEventIdentifier
        self.localeIdentifier = localeIdentifier
        // reminderTimes → JSON 字符串存储。编码集中到 encodeReminderTimes(显式报错,不吞)。
        self.reminderTimesRaw = Self.encodeReminderTimes(reminderTimes)
        self.reminderTimesCache = reminderTimes ?? []
        self.reminderOffsetMinutes = reminderOffsetMinutes
        self.sourceRaw = source.rawValue
        self.parentCalendarEventIdentifier = parentCalendarEventIdentifier
        self.eventEndDate = eventEndDate
        self.abandonedAt = abandonedAt
        self.parentTodoId = parentTodoId
        self.stepPlanRaw = stepPlanRaw
        self.laterSince = laterSince
    }

    // MARK: - Conversion

    /// 转换为跨模块传递类型 [v2]
    /// - Returns: TodoItemData 实例
    func toData() -> TodoItemData {
        TodoItemData(
            id: id,
            title: title,
            detail: detail,
            dueHint: dueHint,
            dueDate: dueDate,
            hasDueTime: hasDueTime,
            timeBucket: timeBucket,
            recurrenceRule: recurrenceRule,
            priority: Priority(rawValue: priorityRaw) ?? .normal,
            category: TodoCategory(rawValue: categoryRaw) ?? .other,
            reminderTimes: reminderTimes,
            reminderOffsetMinutes: reminderOffsetMinutes,
            isCompleted: isCompleted,
            completedAt: completedAt,
            createdAt: createdAt,
            rawTranscript: rawTranscript,
            needsAIProcessing: needsAIProcessing,
            sortOrder: sortOrder,
            systemCalendarEventIdentifier: systemCalendarEventIdentifier,
            localeIdentifier: localeIdentifier,
            extractionOutcome: extractionOutcome,
            source: source,
            parentCalendarEventIdentifier: parentCalendarEventIdentifier,
            eventEndDate: eventEndDate,
            abandonedAt: abandonedAt,
            parentTodoId: parentTodoId,
            stepPlanRaw: stepPlanRaw,
            laterSince: laterSince
        )
    }

    var recurrenceRule: RecurrenceRule? {
        get {
            guard let raw = recurrenceFrequencyRaw,
                  let frequency = RecurrenceFrequency(rawValue: raw) else {
                return nil
            }
            let rule = RecurrenceRule(
                frequency: frequency,
                interval: recurrenceInterval,
                weekdays: Self.decodeWeekdays(recurrenceWeekdaysRaw),
                dayOfMonth: recurrenceDayOfMonth,
                endDate: recurrenceEndDate
            )
            return rule.isValid ? rule : nil
        }
        set {
            recurrenceFrequencyRaw = newValue?.frequency.rawValue
            recurrenceInterval = newValue?.interval ?? 1
            recurrenceWeekdaysRaw = Self.encodeWeekdays(newValue?.weekdays ?? [])
            recurrenceDayOfMonth = newValue?.dayOfMonth
            recurrenceEndDate = newValue?.endDate
        }
    }

    /// 多个提醒时间点(["15:00","17:00","19:00"])。nil = 无多时间提醒。
    /// 读写都走 `reminderTimesCache`;解码失败显式记日志并按无提醒处理(不再 try? 静默吞)。
    var reminderTimes: [String]? {
        get {
            if let cached = reminderTimesCache {
                return cached.isEmpty ? nil : cached
            }
            guard let raw = reminderTimesRaw,
                  let data = raw.data(using: .utf8) else {
                reminderTimesCache = []
                return nil
            }
            do {
                let times = try Self.reminderTimesDecoder.decode([String].self, from: data)
                reminderTimesCache = times
                return times.isEmpty ? nil : times
            } catch {
                VoiceTodoLog.store.error("store.reminder_times.decode_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                reminderTimesCache = []
                return nil
            }
        }
        set {
            reminderTimesRaw = Self.encodeReminderTimes(newValue)
            reminderTimesCache = newValue ?? []
        }
    }

    /// reminderTimes 编解码复用同一实例(JSONDecoder/JSONEncoder 无状态,可复用)。
    private static let reminderTimesDecoder = JSONDecoder()
    private static let reminderTimesEncoder = JSONEncoder()

    /// 编码 reminderTimes 为 JSON 字符串。空/nil → nil(不存空数组);
    /// 编码失败记日志后返回 nil(按无提醒降级,显式报错不静默吞)。
    private static func encodeReminderTimes(_ times: [String]?) -> String? {
        guard let times, !times.isEmpty else { return nil }
        do {
            let data = try reminderTimesEncoder.encode(times)
            return String(data: data, encoding: .utf8)
        } catch {
            VoiceTodoLog.store.error("store.reminder_times.encode_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return nil
        }
    }

    private static func encodeWeekdays(_ weekdays: [Int]) -> String? {
        let encoded = weekdays
            .filter { (1...7).contains($0) }
            .uniqued()
            .sorted()
            .map(String.init)
            .joined(separator: ",")
        return encoded.isEmpty ? nil : encoded
    }

    private static func decodeWeekdays(_ raw: String?) -> [Int] {
        raw?
            .split(separator: ",")
            .compactMap { Int($0) }
            .filter { (1...7).contains($0) }
            .uniqued()
            .sorted() ?? []
    }
}

// MARK: - Factory Methods

extension TodoItem {
    /// 从 ExtractedTodo 创建 TodoItem（AI 提取结果）
    /// - Parameters:
    ///   - extracted: AI 提取的待办
    ///   - rawTranscript: 原始语音转写文本
    /// - Returns: TodoItem 实例
    static func from(_ extracted: ExtractedTodo, rawTranscript: String? = nil) -> TodoItem {
        // 方案 2 + 3:先用 basis 白名单 + transcript 兜底过滤 dueDate。
        // 副作用:可能改写 extracted.dueDate(清空或兜底重算);其他字段不动。
        var effective = extracted
        let dueDateWasFilteredOut = applyDueDateBasisFilter(&effective, rawTranscript: rawTranscript)

        // 优先用 AI 算好的绝对日期，其次文本解析兜底。
        // 但若 applyDueDateBasisFilter 已判定该清空 dueDate(AI 错标 / 无明确时间 cue),
        // 不再走 resolve 兜底重算——否则两次判断会矛盾:
        // 例如 "Prepare for Sunday" 被 hasExplicitTimeCue 判为目标语义无 cue 而清空,
        // resolve 看到 "Sunday" 又解析成下周日。basisFilter 的"清空"必须是最终判决。
        let resolvedDate: Date?
        if dueDateWasFilteredOut {
            resolvedDate = nil
        } else {
            resolvedDate = effective.dueDate ??
                TodoDueDateResolver.resolve(
                    dueHint: effective.dueHint,
                    title: effective.title,
                    detail: effective.detail
                )
        }
        let timed = TodoDueTimeResolver.combine(date: resolvedDate, dueTime: effective.dueTime)
        // 时段⇒今天：只有模糊时段没日期时补今天，让任务落进「今日/时段」而非 Unscheduled。
        let effectiveDate = TodoScheduleDefaults.effectiveDueDate(
            resolvedDate: timed.date,
            hasDueTime: timed.hasTime,
            timeBucket: effective.timeBucket
        )
        return TodoItem(
            id: effective.id,
            title: effective.title,
            detail: effective.detail.isEmpty ? nil : effective.detail,
            dueHint: effective.dueHint,
            dueDate: effectiveDate,
            hasDueTime: timed.hasTime,
            timeBucket: effective.timeBucket,
            recurrenceRule: effective.recurrenceRule,
            priority: effective.priority,
            category: effective.categoryHint,
            isCompleted: false,
            createdAt: Date(),
            rawTranscript: rawTranscript,
            needsAIProcessing: false,
            systemCalendarEventIdentifier: nil,
            localeIdentifier: effective.localeIdentifier,
            reminderTimes: effective.reminderTimes,
            // 无钟点时提前量无意义,不落库(与 updateFull 的不变式一致)
            reminderOffsetMinutes: timed.hasTime ? effective.reminderOffsetMinutes : nil
        )
    }

    /// 从 TodoItemData 1:1 创建 TodoItem(导入路径用,保留 source / parentCalendarEventIdentifier)。
    /// 与 `from(_ extracted:rawTranscript:)` 区别:后者从 AI 提取的中间结构构造,
    /// 走 basisFilter 等 AI 路径;这里直接从已构造好的 DTO 映射,字段无变换。
    /// 主要用于 `SystemCalendarEventImporter` 转换出的日历事件导入。
    static func from(_ data: TodoItemData) -> TodoItem {
        TodoItem(
            id: data.id,
            title: data.title,
            detail: data.detail,
            dueHint: data.dueHint,
            dueDate: data.dueDate,
            hasDueTime: data.hasDueTime,
            timeBucket: data.timeBucket,
            recurrenceRule: data.recurrenceRule,
            priority: data.priority,
            category: data.category,
            createdAt: data.createdAt,
            rawTranscript: data.rawTranscript,
            needsAIProcessing: data.needsAIProcessing,
            systemCalendarEventIdentifier: data.systemCalendarEventIdentifier,
            localeIdentifier: data.localeIdentifier,
            reminderTimes: data.reminderTimes,
            reminderOffsetMinutes: data.hasDueTime ? data.reminderOffsetMinutes : nil,
            source: data.source,
            parentCalendarEventIdentifier: data.parentCalendarEventIdentifier,
            eventEndDate: data.eventEndDate,
            abandonedAt: data.abandonedAt,
            parentTodoId: data.parentTodoId,
            stepPlanRaw: data.stepPlanRaw,
            laterSince: data.laterSince
        )
    }

    /// 方案 2 + 3:基于 `dueDateBasis`(AI 自报) + `rawTranscript`(原文时间状语扫描)
    /// 双层过滤 dueDate,拦截"任务标题里偶然出现的日期词被误识别为 due_date"。
    ///
    /// 规则矩阵:
    /// - `.userExplicit`(AI 说用户明确表达):
    ///   - rawTranscript == nil → 保留(没法校验,信 AI)
    ///   - rawTranscript 非空 + hasExplicitTimeCue → 保留(双重确认)
    ///   - rawTranscript 非空 + 无 cue + 原话是中/英/日 → 清空(AI 错标,方案 3 兜底拦截)
    ///   - rawTranscript 非空 + 无 cue + 原话是别的语言 → 保留(词表读不懂,没法校验,信 AI)
    /// - `.titleMention` / `.inferred` / nil(AI 说不明确):
    ///   - rawTranscript 非空 + 有 cue → 用 `TodoDueDateResolver.resolve` 扫 transcript 兜底算日期
    ///   - 其他 → 清空(保守)
    ///
    /// 清 dueDate 时**保留 dueHint / dueTime**——用户在 ConfirmSheet 仍能看到 AI 的原始判断,手动改回。
    ///
    /// 设计取舍:TodoStore.swift:58/95(Siri intent / 手动批量添加)调用时不传 rawTranscript,
    /// 走 nil 分支——`.userExplicit` 保留、其他清空。这两条路径 ExtractedTodo 通常由本地构造,
    /// `dueDateBasis` 默认 nil,所以**有 dueDate 的会清空**。若上游构造时设了 dueDate,
    /// 需同时显式设 `dueDateBasis = .userExplicit`,否则会被清空。
    /// 返回值:`true` = 本次调用清空了 dueDate(AI 错标 / 无明确时间 cue),
    /// 调用方应跳过 `TodoDueDateResolver.resolve` 兜底重算;`false` = 未清空(短路 /
    /// 保留 / 兜底改写),调用方可继续走原本的 ?? resolve 兜底逻辑。
    private static func applyDueDateBasisFilter(_ extracted: inout ExtractedTodo, rawTranscript: String?) -> Bool {
        // 用户在确认页手动指定的日期是最终判决,不再经 AI basis 白名单过滤——
        // 该过滤器拦的是「AI 把标题里偶然出现的日期词误识别为 due_date」,
        // 与「用户自己点了日历」无关。
        guard !extracted.dueDateUserEdited else { return false }
        // 无 dueDate 时无需过滤
        guard extracted.dueDate != nil else { return false }

        let hasCue = TodoDueDateResolver.hasExplicitTimeCue(in: rawTranscript)

        switch extracted.dueDateBasis {
        case .userExplicit:
            // 读得懂的原话里没有 cue = AI 错标,清空;其他情况保留
            if let rawTranscript, !hasCue, TodoDueDateResolver.canReadTimeCue(in: rawTranscript) {
                extracted.dueDate = nil
                return true
            }
            return false
        case .titleMention, .inferred, nil:
            // transcript 有明确时间状语:扫 transcript 算日期兜底;否则清空。
            // 整段原话不是 AI 摘出的时间短语,不能当 dueHint 传(sun cream 会被算成周日)
            if let transcript = rawTranscript, hasCue,
               let fallbackDate = TodoDueDateResolver.resolve(
                   dueHint: nil, detail: transcript
               ) {
                extracted.dueDate = fallbackDate
                return false
            } else {
                extracted.dueDate = nil
                return true
            }
        }
    }

    /// 创建原始转写待办（离线降级用）
    /// - Parameter transcript: 原始转写文本
    /// - Returns: TodoItem 实例
    ///
    /// 标 `extractionOutcome = .rawFallback`:原文未经 AI 处理,
    /// UI 应把它路由到「没能识别」分组,而不是混进 Today 列表伪装成普通任务。
    static func rawTranscript(_ transcript: String) -> TodoItem {
        let title = TextUtils.truncateTitle(from: transcript)
        let item = TodoItem(
            title: title,
            detail: transcript,
            dueHint: nil,
            priority: .normal,
            category: .other,
            rawTranscript: transcript,
            needsAIProcessing: true
        )
        item.extractionOutcome = .rawFallback
        return item
    }

    /// 创建「手动卡片」:AI 看过原文但没能产出结构化结果(transcriptTooLong /
    /// apiResponseInvalid / jsonParsingFailed / noTodos),原文必须保留、绝不丢话。
    ///
    /// 与 `rawTranscript(_:)` 的关键差别是 `needsAIProcessing = false`:
    /// - rawTranscript 条目会被 PendingRecoveryFlow 在前台自动认领重解析(pending);
    /// - 手动卡片**不参与自动重试**——上述错误对同一输入是确定性的,自动重试必败且
    ///   每次烧一次模型额度。用户通过「没能识别」卡片的「重新解析」按钮手动触发
    ///   (`reextract` 只要求 rawTranscript 非空,与 needsAIProcessing 无关)。
    ///
    /// 标 `extractionOutcome = .unparsed`(「AI 看过但解析不出结构」),UI 据此路由到
    /// 「没能识别」分组(HomeCalendarState.unparsedTodos 过滤 `outcome != .parsed`)。
    static func manualUnparsedTranscript(_ transcript: String) -> TodoItem {
        let title = TextUtils.truncateTitle(from: transcript)
        let item = TodoItem(
            title: title,
            detail: transcript,
            dueHint: nil,
            priority: .normal,
            category: .other,
            rawTranscript: transcript,
            needsAIProcessing: false
        )
        item.extractionOutcome = .unparsed
        return item
    }
}

/// 重复任务某一天的完成记录。
@Model
final class TodoOccurrenceCompletion {
    @Attribute(.unique) var occurrenceKey: String
    var id: UUID
    var todoId: UUID
    var occurrenceDate: Date
    var completedAt: Date

    init(
        id: UUID = UUID(),
        todoId: UUID,
        occurrenceDate: Date,
        completedAt: Date = Date(),
        calendar: Calendar = .current
    ) {
        let normalizedDate = calendar.startOfDay(for: occurrenceDate)
        self.id = id
        self.todoId = todoId
        self.occurrenceDate = normalizedDate
        self.completedAt = completedAt
        self.occurrenceKey = TodoOccurrenceCompletion.key(todoId: todoId, occurrenceDate: normalizedDate, calendar: calendar)
    }

    static func key(todoId: UUID, occurrenceDate: Date, calendar: Calendar = .current) -> String {
        "\(todoId.uuidString)-\(TodoOccurrenceData.dayKey(for: occurrenceDate, calendar: calendar))"
    }

    // MARK: - Indexes

    /// 区间查询与按 ID 反查的索引。纯 additive,走 SwiftData 轻量迁移。
    #Index<TodoOccurrenceCompletion>([\.completedAt], [\.occurrenceDate], [\.todoId])
}

/// Legacy voice capture records retained only so stores created by older app
/// versions can still open. New app code does not create or read these records;
/// `TodoStore` purges them during startup migration.
@Model
final class VoiceCaptureRecord {
    @Attribute(.unique) var id: UUID
    var transcript: String
    var createdAt: Date
    var statusRaw: String
    var sourceRaw: String
    var localeIdentifier: String
    var generatedTodoCount: Int
    var generatedTodoIDsRaw: String
    var pendingTodoID: UUID?
    var errorMessage: String?

    init(
        id: UUID = UUID(),
        transcript: String,
        createdAt: Date = Date(),
        statusRaw: String = "processing",
        sourceRaw: String = "recordButton",
        localeIdentifier: String,
        generatedTodoCount: Int = 0,
        generatedTodoIDsRaw: String = "",
        pendingTodoID: UUID? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.transcript = transcript
        self.createdAt = createdAt
        self.statusRaw = statusRaw
        self.sourceRaw = sourceRaw
        self.localeIdentifier = localeIdentifier
        self.generatedTodoCount = generatedTodoCount
        self.generatedTodoIDsRaw = generatedTodoIDsRaw
        self.pendingTodoID = pendingTodoID
        self.errorMessage = errorMessage
    }
}

enum WidgetTodoFetch {
    static func recentTodos(
        context: ModelContext,
        today: Date = Date(),
        limit: Int,
        maxCandidateScan: Int? = nil,
        calendar: Calendar = .current,
        recentCompletionCutoff: Date? = nil
    ) throws -> [TodoItemData] {
        guard limit > 0 else { return [] }

        let candidateLimit = max(limit, maxCandidateScan ?? max(limit * 20, 100))
        var descriptor = FetchDescriptor<TodoItem>(
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        descriptor.fetchLimit = candidateLimit
        let items = try context.fetch(descriptor)

        // day 用"用户日"起点（hour=3 时是当日 03:00 或前一日 03:00）。
        // completion 查询区间用 day 所在的自然日 [00:00, 次日 00:00)，与 occurrenceDate
        // 存储语义（自然日 0 点）保持一致——路线 A 决策。
        let day = DayClock.startOfUserDay(for: today, calendar: calendar)
        let naturalDayStart = calendar.startOfDay(for: day)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: naturalDayStart) ?? naturalDayStart
        let completionDescriptor = FetchDescriptor<TodoOccurrenceCompletion>(
            predicate: #Predicate { completion in
                completion.occurrenceDate >= naturalDayStart && completion.occurrenceDate < tomorrow
            }
        )
        let completions = try context.fetch(completionDescriptor)
        let completionKeys = Set(completions.map(\.occurrenceKey))
        let completionDatesByKey = Dictionary(
            uniqueKeysWithValues: completions.map { ($0.occurrenceKey, $0.completedAt) }
        )

        return WidgetTodoFilter.visibleTodos(
            from: items.map { $0.toData() },
            completionKeys: completionKeys,
            today: day,
            limit: limit,
            calendar: calendar,
            recentCompletionCutoff: recentCompletionCutoff,
            completionDatesByKey: completionDatesByKey
        )
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// App 与 Widget / AppIntent 共享的 SwiftData schema。
/// 任何 @Model 类型变更都必须在此处同步注册，避免双处字面量不同步导致
/// `ModelContainer` 初始化时抛 schema mismatch。
/// 1.0 发版即冻结为 V1:存储字段改动先读 docs/swiftdata-schema-v1-baseline.md
/// (`StoreTests.testSchemaMatchesFrozenV1Baseline` 守护)。
enum VoiceTodoSchema {
    /// 当前 App 注册的所有 SwiftData @Model 类型。
    static let schema = Schema([
        TodoItem.self,
        TodoOccurrenceCompletion.self,
        VoiceCaptureRecord.self,
        TaskEvent.self
    ])
}
