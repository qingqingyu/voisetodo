import SwiftUI
import Observation

// MARK: - 流程状态

/// 五步复盘流程的全部决定(阶段 3,docs/todo-review-flow-design.md「阶段 3」)。
///
/// 步骤间数据流动全走本类(`@Observable`):排进下周的 / 划掉的 / 拆小的 /
/// 存下的规则 / 选中的三件事 / 账本数字。第 5 步(账本)与阶段 4 的会话持久化
/// 都从这里取数,不在各步视图里各自记账。
///
/// 纯逻辑部分(triage 输入过滤、步骤闸门、撤销栈、账本计数)不依赖 SwiftUI,
/// 供 `VoiceTodoTests` 直测。
@MainActor
@Observable
final class ReviewFlowState {
    // MARK: 步骤

    enum Step: Int, CaseIterable, Sendable {
        case recap = 0
        case triage = 1
        case insights = 2
        case commit = 3
        case ledger = 4
    }

    /// 测试可直设(导航入口统一走 advance/retreat);UI 侧只读。
    var currentStep: Step = .recap
    /// 洞察步是否在引擎前就整步跳过(v4 拍板 5:整步跳过只保留给
    /// **零积压 + 零完成**——此时连地板事实都算不出来;v1 的「<5 条完成 →
    /// 整步跳过」已推翻,<5 档出地板 A + 05 峰值事实行(≥3 条完成)或
    /// D6 窗口声明)。在流程启动拿到
    /// insightContext 后设定;「上一步」同理跳过。
    private(set) var skipsInsights = false
    /// 洞察步是否因「引擎跑完这一步无可渲染内容」整步跳过。判定 = **地板层
    /// 与规则层是否都空**(v4 拍板 5 连带,整体取代 2026-09-07 拍板①的
    /// 「三块可渲染内容全空才跳」——占位行/最小事实行降级为地板块下方的
    /// 脚注,退出判据):地板空 = 地板 A 为 nil(批 3 加 C、批 4 加 B 时同步
    /// 扩进),规则空 = `rankedResults` 空。与 `skipsInsights` 走同一跳过
    /// 路径;在流程启动引擎跑完后设定——**必须**在进入第 3 步之前定好,
    /// 否则会出现「进了第 3 步再被弹走」的闪屏(引擎因此从视图 `.task`
    /// 前移至此)。
    private(set) var skipsInsightsWhenEmpty = false
    /// 两个跳过 flag 的单一来源(导航与步骤条共用)。
    var skipsInsightsStep: Bool { skipsInsights || skipsInsightsWhenEmpty }

    // MARK: 第 3 步 · 引擎结果(v3 拍板 7 引擎前移:从 ReviewStepInsights 的
    // @State 迁入,视图只读;重试路径随 loadInsightContext 重跑)

    /// 引擎跑出的结果(score 降序,已过冷却)。
    private(set) var rankedResults: [InsightResult] = []
    /// 已实现规则的占位(「还需 N 条」;选取见 `InsightID.firstPlaceholder`)。
    private(set) var insightPlaceholders: [(id: InsightID, needMore: Int)] = []
    /// 降级阶梯的「再记 N 条」提示(5–14 档,只跑 02 时的预告;其他档 nil)。
    private(set) var ladderNeedMore: Int?
    /// 地板 A · 积压年龄事实(v4 批 1:第 3 步的事实层,永远算得出来;
    /// 零积压 nil = 整块不渲染)。引擎同批计算,重试随 `runInsightEngine` 重跑。
    /// 点名行是**引擎跑时快照**——当场动作落地后视图按 `liveTriageIDs`
    /// (仍在卡堆 ∪ 尾部)过滤已离场的条目,快照本身不回改。
    private(set) var backlogAgeFact: InsightEngine.BacklogAgeFact?
    /// 地板 C · 积压集中在哪(v4 批 3:最集中分类 + 对照组;全在 `.other` 或
    /// 零积压时 nil = 整块不渲染)。快照口径同地板 A。
    private(set) var backlogCategoryFact: InsightEngine.BacklogCategoryFact?
    /// 地板 B · 本期进出(v4 批 4:新增/完成的净变化方向)。窗口 = 上次复盘
    /// 至今(与第 1 步 `weekSummary` 同源,容器层经 `reviewFlowRecapInputs`
    /// 一次性取数快照,流程中不重算——拆小产生的子任务不该让数字跳)。
    /// **计入整步存活判定**
    /// (零积压 + 1–4 条完成的边缘态靠它保住第 3 步,拍板 5 的「整步跳过
    /// 只留零积压+零完成」由此闭合)。本期零进零出 → nil(零值不渲染)。
    private(set) var backlogFlowFact: BacklogFlowFact?

    /// 地板 B 的事实(纯数字,无日期数学——放 State 侧即可测)。
    struct BacklogFlowFact: Equatable, Sendable {
        /// 本期新增(展示数字,`ReviewAggregator.createdCount` 口径:不过滤
        /// 规律——与第 1 步证据行同源,数字不打架)。
        let createdCount: Int
        /// 本期完成(展示数字,`ReviewSummary.total` 口径:含规律完成记录)。
        let completedCount: Int
        /// 积压净变化(**方向源**,与上面两个展示数不同总体,别拿它们相减——
        /// v4 复盘审阅发现 2):优先 = 本期 `fullBacklogCount`(**全口径** init
        /// 快照,v5.1:含已排未来)− 上期 `ReviewLedger.finalBacklogCount`
        /// (复核修订二轮 N2:收尾快照,与展示窗口对齐;两端同口径,已排未来
        /// 不产生幻影差);无基线(首次复盘/旧 payload 哨兵 <0)回落
        /// `ReviewAggregator.oneOffBacklogDelta`(一次性口径的记下−完成−划掉,
        /// 同一窗口)。正 = 清单在涨,负 = 在缩。
        let backlogDelta: Int
        /// 账本差路径的两端(复核修订二轮 N1):起点 = 上期收尾积压
        /// (`finalBacklogCount`),终点 = 本期 `fullBacklogCount`(全口径 init
        /// 快照,与起点同口径)。卡片第二行
        /// 「积压 P → Q(±D)」用——方向由端点自证,不再另起方向词与展示数
        /// 同句互掐。nil = 窗口法路径(首评/旧 payload),只有 delta 没有端点。
        let ledgerStart: Int?
        let ledgerEnd: Int?
        /// 窗口法路径的窗口口径(仅 `ledgerStart == nil` 时被读):true = 首评
        /// (窗口回落近 7 天);false = 有上期会话但无有效基线(上次复盘完成
        /// 至今)。第二行文案据此选「近 7 天」/「较上次复盘」,别把首评说成
        /// 「较上次」。
        let isFirstPeriod: Bool
    }

    /// 规则层的事实行(v4 批 3 拍板 3:03 中间地带只报占比的一行;不走冷却、
    /// 不进 `shownInsights`——拍板 6)。**算规则层内容**(整步存活判定),
    /// 但不进 `rankedResults`、不出卡。v5 3-lite 扩到 01/05 全档;D7 命中
    /// 上期 signature 的行带 `sameAsPrevious` 标记。
    private(set) var insightFactLines: [InsightFactLine] = []

    /// D6(v5):skipStep 档且完成记录 <3 条——规则层合法表面=一行窗口声明
    /// (与地板 A/C 同屏,不空屏)。渲染层据此显示 sparse 说明行。
    private(set) var showsSparseWindowNote: Bool = false

    /// 深读观察结果(v5 T5 批 3):第 3 步呈现时异步取回(D4:仅就绪后整体
    /// 出现,无骨架屏——nil/失败=不显示)。draft 供第 5 步笔记预填(D9)。
    /// 写入收口在 `recordDeepReadResult`(与其他 private(set) 状态同款封装)。
    private(set) var deepReadResult: DeepReadObservationData? = nil

    /// 深读结果唯一写入口(`loadDeepReadObservation` 调用;nil=降级不显示)。
    func recordDeepReadResult(_ result: DeepReadObservationData?) {
        deepReadResult = result
    }

    /// 深读是否已尝试过(无论成败):深读挂在第 3 步 `.task` 上,用户从
    /// 第 2 步回跳再进会让 task 重跑——不设防会把 E11 限额(10/天)烧在
    /// 重复拉取上;一次会话只拉一次,失败不重试(D4 降级口径)。
    private(set) var hasAttemptedDeepRead = false

    /// 深读尝试标记置位(`loadDeepReadObservation` 确认要发请求时调用;
    /// 写入口收口与其他 private(set) 状态同款)。
    func markDeepReadAttempted() {
        hasAttemptedDeepRead = true
    }

    /// 深读事实层(v5 T5/AF1):`refreshDeepReadFacts()` 在深读拉取前收集——
    /// 纯 id+值,零本地化文案,发代理与 E5 接地校验共用(见 DeepReadFacts.swift)。
    /// 趋势素材(方向 1):近 3 期 finalBacklogCount 序列一并入 facts。
    private(set) var deepReadFacts: DeepReadFactsPayload = DeepReadFactsPayload(facts: [])

    // MARK: 第 2 步 · 卡片堆

    /// triage 输入快照:未完成 && abandonedAt == nil && recurrenceRule == nil 的
    /// 一次性任务(拍板 4)。流程启动时过滤一次,之后 store 变动(如拆小产生的
    /// 子任务)不回流进卡堆,避免「拆完子任务又弹出子任务卡」。
    /// 2026-09-01 拍板 1:排序后只取前 `TriageRanking.deckSize` 张;第 9 名以后
    /// 进 `tail`(批量出口候选 / 原样留着)。
    private(set) var deck: [TodoItemData]

    /// 排序尾部(不进卡堆,docs v2「第 2 步」):其中停滞 ≥ 21 用户天
    /// (v5 拍板 3,与地板 A 同尺)且 AI 识别成功的走批量出口,其余既不进
    /// 卡堆也不进批量出口——「不动」也是合法状态,
    /// UI 必须把这个说清楚,否则用户以为「其他都被处理了」。
    private(set) var tail: [TodoItemData] = []

    /// 流程开始时的决定人口数(v3 ②/⑤;v5.1 冷启动口径):= 排序前
    /// `triageInput` 的条数(未完成 && 未划掉 && 一次性 && **非已排未来**)。
    /// init 一次算好,整个会话恒定。**不得**改成 `ledger.inputCount + tail.count`
    /// 之类的动态求值——批量推「稍后」落地后 `tail` 缩水,同屏数字会跳(恰是
    /// 要消灭的同屏矛盾)。与 ① 屏 `pendingOneOffCount`(全口径,含已排未来)
    /// 的分叉 v5.1 起是**时间 + 口径**两层:① 屏走 `@Query` 实时全口径,本值
    /// 是「本次会话开始时的决定人口」快照——已排未来的差由第 3 步地板 A 的
    /// sample_note 说明,两屏分叉可接受(审阅修订二 + v5.1 拍板)。
    private(set) var initialBacklogCount: Int

    /// 流程开始时的积压总数·**全口径**(`ReviewAggregator.pendingOneOffCount`,
    /// 含已排未来;v5.1 冷启动拍板:地板 A/B 的总数与净变化不走决定人口过滤)。
    /// 地板 B 账本差路径的本期端点(`backlogFlowNumbers`)与落库
    /// `ReviewLedger.backlogCount` 的数据源——两端必须与上期/收尾的
    /// `finalBacklogCount`(同口径)对齐,否则已排未来的条目会被跨期相减算成
    /// 「清单在缩」的幻影。init 快照恒定,与 `initialBacklogCount`(决定人口)
    /// 是两个口径,别互串。
    private(set) var fullBacklogCount: Int

    /// 最近一次批量推「稍后」的原字段快照(整批撤销,拍板 7 的唯一扩展:
    /// 一键操作没有 undo 不可接受)。nil = 本期尚未执行。一次性——撤销后清空。
    private(set) var somedayUndoSnapshot: [TodoItemData]?

    /// 本期批量推「稍后」的累计条数(账本单独一行「另有 M 件推到以后」,
    /// 不并进「决定了 N 件」,拍板 4)。
    private(set) var somedayCount = 0

    /// 已处理(排进下周 / 今天就做 / 划掉 / 拆小)的 todo id 集。
    /// 批量推「稍后」**不进**此集——推后不是逐张决定,不占决定数。
    private(set) var processedIDs: Set<UUID> = []

    /// 仍在流程内(卡堆 ∪ 尾部)的条目 id——洞察地板 A 点名行的过滤集
    /// (v4 复盘审阅发现 1)。已处理的四类去向都会离开卡堆,批量推「稍后」
    /// 只清尾部**不进 processedIDs**(拍板 4)——点名行只按 processedIDs 过滤
    /// 会把已推稍后的条目继续点名,而三个当场动作(排下周/拆小/不做了)在
    /// 卡堆与尾部都找不到条目,全部静默失灵。按「仍在卡堆 ∪ 尾部」过滤,
    /// 两类状态一起消失;整批撤销后随尾部回流,行自然重现。
    var liveTriageIDs: Set<UUID> {
        Set(deck.map(\.id)).union(Set(tail.map(\.id)))
    }

    /// 排进下周的任务(第 4 步的候选池,保留标题供账本渲染)。
    private(set) var scheduled: [TodoItemData] = []
    /// 「今天就做」的任务(不进第 4 步候选——候选只从「排进下周的」里挑)。
    private(set) var todayPicked: [TodoItemData] = []
    /// 划掉撤销栈(拍板 7:undo 只覆盖划掉)。栈顶是最近一次划掉。
    private(set) var abandonedStack: [TodoItemData] = []
    /// 拆小计数(账本用)。拆小的 undo 不提供(成本高,拍板 7)。
    private(set) var splitCount = 0

    /// 洞察步「跳回第 2 步对应卡片」的聚焦 id(腐烂卡点击设置,triage 步消费后清空)。
    var triageFocusID: UUID?
    /// 地板 A「拆小」深链(v4 批 1):跳回第 2 步后对该条目**自动打开拆小
    /// sheet**——复用第 2 步既有拆小链路(AI 候选/说一句/手写全在那一侧,
    /// 不在洞察步重造)。与 `triageFocusID` 同值时触发,triage 步消费后清空。
    var triageAutoSplitID: UUID?

    // MARK: 第 3 步 · 观察

    /// 洞察原料(流程启动 `.task` 里 await 一次存进来,不放 body,§1.4)。
    var insightContextValue: InsightContext?
    /// 洞察步加载原料失败的显式错误态(不静默:展示错误 + 重试入口)。
    var insightLoadError: VoiceTodoError?
    /// 语音提问的文字回答。
    var voiceAnswerText = ""

    // MARK: 历史会话(阶段 4)

    /// 历史会话(`ReviewSessionStore.allSessions()`,升序)。冷却判定 / 跨期对照卡
    /// 的数据源。流程启动时注入一次,之后不变。
    private(set) var previousSessions: [ReviewSession]
    /// 本期洞察原料的取数区间(`loadInsightContext` 写入,session 落库带上)。
    private(set) var periodStart: Date = Date()
    private(set) var periodEnd: Date = Date()
    /// 第 3 步实际展示过的洞察快照(冷却历史;降级跳过时为空)。
    private(set) var shownInsights: [InsightSnapshot] = []

    // MARK: 第 4/5 步

    /// 第 4 步选中的「三件事」(提交置顶时读取)。
    private(set) var commitSelection: [TodoItemData] = []

    /// 本来就排在下周的未完成任务(2026-09-01 拍板「第 4 步」:候选池不能
    /// 只有刚才排的——第 2 步被跳过时池子照样有内容,空池死路消失)。
    /// init 快照口径:`dueDate` 落在下周 && `!isCompleted` && `abandonedAt == nil`。
    /// 不按 recurrenceRule 排除(文档字面口径):锚点在过去的规律任务自然
    /// 不命中;锚点恰在下周的允许被置顶——置顶标记按 id 对账,语义成立。
    /// ⚠️ 右滑「排下周」是即时写库,但快照取自 init——第 2 步新排的走
    /// `scheduled`,两路靠 `processedIDs` 去重(不去重会双行)。
    private(set) var nextWeekCommitted: [TodoItemData] = []

    // MARK: 上次定的重点(2026-08-25 轻修:plan-do-review 闭环)

    /// 上次复盘第 4 步置顶的 todo id(流程启动时快照注入)。`ReviewPinningStore
    /// .setPinned` 整体覆写、`prune` 只清已删 id——新会话启动时集合恰好就是
    /// 上次定的那批。注入而非自取,保持本类纯逻辑可测。
    private(set) var lastPinnedIDs: Set<UUID>

    /// 上次定的重点在本期快照里的结局(nil = 上次没置顶过,第 1 步结局行隐藏)。
    private(set) var lastPinnedOutcome: LastPinnedOutcome?

    /// 上次置顶任务的逐条快照(v6 视觉改版:主卡标题下逐条列出,不再嵌进
    /// 标题)。init 与 `lastPinnedOutcome` 同批从 todos 快照数出:已删除的
    /// 置顶 id 不列(与结局计数同口径);排序 = 已完成在前(原型 A2 的示例
    /// 序,与「做完了 M 件」的先抑后扬读法一致),组内保持快照序。
    private(set) var lastPinnedTasks: [LastPinnedTask]

    /// 一条上次置顶任务的展示快照(标题 + 结局)。
    struct LastPinnedTask: Equatable, Sendable, Identifiable {
        let id: UUID
        let title: String
        let isCompleted: Bool
    }

    /// 上次定的重点的结局(第 1 步结局行的数据源)。
    struct LastPinnedOutcome: Equatable, Sendable {
        /// 已完成(不在卡堆里,只能从原始快照数出来)。
        let completed: Int
        /// 仍未完成(会再次出现在第 2 步卡堆里,带「上次重点」标记)。
        let pending: Int
    }

    /// 「问问自己」的领域提示分类(nil = 快照里没有任何分类可问,提示行隐藏)。
    /// v4 批 3:改问**积压最集中**的领域(与地板 C 同口径),取代历史会话数
    /// 轮换——见 `askDomainHintCategory(todos:)`。
    private(set) var askDomainHintCategory: TodoCategory?

    // MARK: Init

    /// - Parameters:
    ///   - todos: store 工作集快照(`store.todos`)。内部按 triage 口径过滤。
    ///   - previousSessions: 历史复盘会话(升序;阶段 4 冷却 / 跨期对照用,
    ///     注入而非自取,保持本类纯逻辑可测)。
    ///   - lastPinnedIDs: 上次复盘置顶的 id 集(第 2 步卡堆标记 + 第 1 步结局行用)。
    init(
        todos: [TodoItemData],
        previousSessions: [ReviewSession] = [],
        lastPinnedIDs: Set<UUID> = []
    ) {
        // 冷启动帧:推迟数据(insightContext)异步到达,init 只有空字典可排——
        // 字典序排序在主键全 0 时退化为纯停滞天数,这一帧已经比原序(原始
        // sortOrder)合理;context 到位后 `rankDeck` 用真实推迟数重排一次。
        let input = Self.triageInput(from: todos)
        self.initialBacklogCount = input.count
        self.fullBacklogCount = ReviewAggregator.pendingOneOffCount(todos)
        let ranked = TriageRanking.rank(
            input, deferCounts: [:], now: Date()
        )
        self.deck = Array(ranked.prefix(TriageRanking.deckSize))
        self.tail = Array(ranked.dropFirst(TriageRanking.deckSize))
        self.previousSessions = previousSessions
        self.lastPinnedIDs = lastPinnedIDs
        // todos / previousSessions / lastPinnedIDs init 后不变,派生值一次算好,
        // 不留整份快照。
        self.lastPinnedOutcome = Self.lastPinnedOutcome(todos: todos, pinnedIDs: lastPinnedIDs)
        self.lastPinnedTasks = Self.lastPinnedTasks(todos: todos, pinnedIDs: lastPinnedIDs)
        self.askDomainHintCategory = Self.askDomainHintCategory(todos: todos)
        self.nextWeekCommitted = Self.nextWeekCommitted(
            from: todos, now: Date(), calendar: Calendar.current
        )
    }

    /// 「排下周」的写库落点:下一个周一的**用户日**起点(`nextDate` 返回
    /// 自然日 0 点,必须用 `userDayStart(onNaturalDay:)` 抬——对 0 点调
    /// `startOfUserDay(for:)` 会掉到前一用户日,startHour > 0 时落点漂到
    /// 周日,DayClock 注释明言那是 bug)。第 2 步右滑与洞察地板 A「排下周」
    /// 共用同一坐标系,单一来源防两处漂移。
    static func nextMondayUserDayStart(now: Date, calendar: Calendar) -> Date? {
        var components = DateComponents()
        components.weekday = 2 // 周一(gregorian)
        guard let next = calendar.nextDate(
            after: now, matching: components, matchingPolicy: .nextTime
        ) else { return nil }
        return DayClock.userDayStart(onNaturalDay: next, calendar: calendar)
    }

    /// 快照里本来就排在下周的未完成任务。下周窗口与「排下周」的落点同语义:
    /// `nextMondayUserDayStart` 起 7 天——排期写库与候选池取数必须同一坐标系
    /// (v4 复盘审阅发现 6:原先在这里自行拼 weekday + userDayStart,与落点
    /// 函数两份实现,收口到单一来源)。
    static func nextWeekCommitted(
        from todos: [TodoItemData],
        now: Date,
        calendar: Calendar
    ) -> [TodoItemData] {
        guard let weekStart = nextMondayUserDayStart(now: now, calendar: calendar) else {
            return []
        }
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart
        return todos.filter { todo in
            guard let due = todo.dueDate,
                  !todo.isCompleted,
                  todo.abandonedAt == nil else { return false }
            let dueDay = DayClock.startOfUserDay(for: due, calendar: calendar)
            return dueDay >= weekStart && dueDay < weekEnd
        }
    }

    /// 上次置顶的结局计数(2026-08-25)。从**原始快照**数,不是 deck——完成的重点
    /// 不在 deck 里。已删除的 id 两边都不计;快照里一条都找不到(全删了)时返回
    /// nil——「0 完成、0 待处理」读起来像定了重点一件没动,实际是全删,属误导噪音。
    static func lastPinnedOutcome(todos: [TodoItemData], pinnedIDs: Set<UUID>) -> LastPinnedOutcome? {
        guard !pinnedIDs.isEmpty else { return nil }
        var completed = 0
        var pending = 0
        for todo in todos where pinnedIDs.contains(todo.id) {
            if todo.isCompleted { completed += 1 } else { pending += 1 }
        }
        guard completed > 0 || pending > 0 else { return nil }
        return LastPinnedOutcome(completed: completed, pending: pending)
    }

    /// 上次置顶任务的逐条快照(v6):与 `lastPinnedOutcome` 同过滤(已删除不
    /// 列),供第 1 步主卡的逐条列表(✓/○ + 任务名 + 灰字结局)。纯函数供单测。
    static func lastPinnedTasks(todos: [TodoItemData], pinnedIDs: Set<UUID>) -> [LastPinnedTask] {
        guard !pinnedIDs.isEmpty else { return [] }
        let found = todos.compactMap { todo -> LastPinnedTask? in
            guard pinnedIDs.contains(todo.id) else { return nil }
            return LastPinnedTask(id: todo.id, title: todo.title, isCompleted: todo.isCompleted)
        }
        // 已完成在前(见属性注释);组内保持快照序(stable sort)。
        return found.sorted { lhs, rhs in
            lhs.isCompleted && !rhs.isCompleted
        }
    }

    /// 领域提示(v4 批 3 改口:问**积压最集中**的领域,取代 2026-08-25 的
    /// 历史会话数轮换——与地板 C 同口径同序:未完成一次性任务里条数最多的
    /// 分类,并列取声明序在先。第 5 步问的正是第 3 步地板 C 刚指出的那一块;
    /// 积压不变时连续几期问同一领域是**有意的**(问题还在,plan-do-review
    /// 闭环),不是回归)。`.other` 是兜底分类(AI 解析失败的落点),问
    /// 「其他方面怎么样」不是问题,排除;无可问 → nil(提示行整行隐藏)。
    /// 口径注:init 从 todos 快照算,与 `InsightEngine.backlogCategoryFact`
    /// 的 openTasks(异步取数)同过滤条件(未完成 && 未划掉 && 一次性)。
    static func askDomainHintCategory(todos: [TodoItemData]) -> TodoCategory? {
        var counts: [TodoCategory: Int] = [:]
        for todo in triageInput(from: todos) where todo.category != .other {
            counts[todo.category, default: 0] += 1
        }
        var pick: TodoCategory?
        var best = 0
        for category in TodoCategory.allCases {
            let count = counts[category] ?? 0
            if count > best {
                pick = category
                best = count
            }
        }
        return pick
    }

    /// triage 输入过滤(拍板 4;v5.1 冷启动拍板:已排未来用户日不进决定人口):
    /// 未完成 && 未划掉 && 一次性 && 非已排未来。deck / tail /
    /// initialBacklogCount / 入口卡 N / 埋点 pendingCount 全部同源本函数。
    /// 地板 A/B 的总数与净变化不走此过滤(全口径,见 sample_note)。
    static func triageInput(
        from todos: [TodoItemData],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [TodoItemData] {
        // 大任务和拿进今天的那一步只处理一个,与首页同一条规则。
        let hiddenIDs = LaterSteps.hiddenIDs(
            in: todos,
            today: DayClock.startOfUserDay(for: now, calendar: calendar),
            calendar: calendar
        )
        return todos.filter { todo in
            !hiddenIDs.contains(todo.id)
                && !todo.isCompleted
                && todo.abandonedAt == nil
                && todo.recurrenceRule == nil
                && !TriageRanking.isFutureDated(dueDate: todo.dueDate, now: now, calendar: calendar)
        }
    }

    // MARK: 步骤闸门

    /// 第 4 步候选池(2026-09-01 拍板「第 4 步」):本会话排进下周的 ∪ 快照里
    /// 本来就在下周且本会话没动过的。第二路排除 processedIDs——右滑「排下周」
    /// 即时写库,不排掉会双行(审阅缺口 B);「今天就做/不做了/拆小」处理过的
    /// 同样不该再当选下周三件事。
    /// v3 拍板 8:按停滞天数降序(同天数 id 决胜)——放得最久的排最前,
    /// 从琐事里挑焦点才有分量;原实现是 store.todos 原始序,连排都没排。
    var preexistingNextWeek: [TodoItemData] {
        TriageRanking.sortByStagnation(
            nextWeekCommitted.filter { !processedIDs.contains($0.id) },
            now: Date()
        )
    }

    /// 完整候选池(视图分组渲染:scheduled 一组、preexistingNextWeek 一组)。
    var commitPool: [TodoItemData] {
        scheduled + preexistingNextWeek
    }

    /// 第 4 步(下周三件事)主按钮闸门(2026-08-22 拍板放宽):**至少选 1 件**,
    /// 文案仍鼓励选满 3——强制凑满 3 件会把「只想清卡堆」的用户卡在半路,
    /// 养复盘习惯比单次产出更重要。候选池(含本来就排在下周的,v2)为空时
    /// 无从选起,放行——强迫回去排 3 件违背复盘自愿原则(§2.5 反 gaming)。
    var canPassCommit: Bool {
        commitPool.isEmpty || !commitSelection.isEmpty
    }

    /// 当前步骤主按钮是否可点。recap / triage / insights / ledger 恒可过
    /// (triage 允许一张不处理——「都留着」也是合法决定);只有 commit 有硬闸门。
    var canAdvanceCurrentStep: Bool {
        switch currentStep {
        case .commit: return canPassCommit
        default: return true
        }
    }

    // MARK: 导航

    /// 下一步。insights 在降级跳过或空结果跳过时不出现(v3 拍板 7)。
    func advance() {
        let candidates = (currentStep.rawValue + 1)...Step.ledger.rawValue
        guard let raw = candidates.first else { return }
        var next = Step(rawValue: raw)!
        if next == .insights, skipsInsightsStep { next = .commit }
        currentStep = next
    }

    /// 上一步。insights 的两种跳过对称生效。
    func retreat() {
        guard let raw = (Step.recap.rawValue..<currentStep.rawValue).last else { return }
        var prev = Step(rawValue: raw)!
        if prev == .insights, skipsInsightsStep { prev = .triage }
        currentStep = prev
    }

    /// 洞察原料就绪后设定降级跳过(v4 拍板 5):整步跳过只保留给
    /// **零积压 + 零完成**(连地板 A 都算不出来的真空态)。<5 完成(阶梯
    /// `.skipStep`)不再整步跳——第 3 步出地板 A + 01/05 事实行(E1:该档
    /// 仅收集 `.fact`、rotting 不评估,见 `runInsightEngine`)。1–4 条完成 +
    /// 零积压的边缘态不在此跳:引擎路径的 `skipsInsightsWhenEmpty` 会兜
    /// (地板空 + 规则层整空才跳;3–4 条完成有 05 峰值事实行,通常不跳)。
    func configureInsightsLadder() {
        let completedCount = insightContextValue?.completedEvents.count ?? 0
        let openCount = insightContextValue?.openTasks.count ?? 0
        skipsInsights = completedCount == 0 && openCount == 0
    }

    /// 跑四条规则并落库结果(v3 拍板 7:从 `ReviewStepInsights.runEngine` 前移,
    /// 与 `configureInsightsLadder()` 同一时机由 `loadInsightContext` 调用)。
    /// 规则按 ladder 裁剪,score 降序;触发后先过冷却(§2.4):不满足任一
    /// 放行条件的本期不展示,也不进 `shownInsights` 历史。效应量**变好**的
    /// 放行换 improving 文案。**地板层与规则层都空** → `skipsInsightsWhenEmpty`
    /// (整步跳过,v4 拍板 5 连带;判定见属性注释)。
    func runInsightEngine() {
        guard let context = insightContextValue else { return }
        let calendar = Calendar.current
        let ladder = InsightEngine.ladder(completedRecordCount: context.completedEvents.count)

        var results: [InsightResult] = []
        var newPlaceholders: [(InsightID, Int)] = []
        var newFactLines: [InsightFactLine] = []

        // E1(v5 3-lite):skipStep 档(<5 条完成)rotting **不评估**——照跑的
        // 话 age ≥21 分支单条即触发,会在从未展示的情况下进冷却历史并随会话
        // 持久化,下期冷却把「从没看过」当「上期看过」(v3 拍板 7 的冷却
        // 不变量,继续成立)。01/05 在该档**仅收集 .fact**(E1),fired 留给
        // .full(v3 拍板不动)。
        if ladder != .skipStep {
            let rotting = RottingRule().evaluate(context, calendar: calendar)
            collect(rotting, id: .rotting, into: &results, &newPlaceholders, &newFactLines)
        }

        // 01/05 全档评估(v5 3-lite:事实行自带 ≥3/两组各≥3 阈值,任何档位
        // 都可出——C1 冷启动夹具=skipStep 档 3 条完成有 05 峰值事实行)。
        let effort = EffortOrderingRule().evaluate(context, calendar: calendar)
        let energy = EnergyWindowRule().evaluate(context, calendar: calendar)
        if ladder == .full {
            collect(effort, id: .effortOrdering, into: &results, &newPlaceholders, &newFactLines)
            collect(energy, id: .energyWindow, into: &results, &newPlaceholders, &newFactLines)
        } else {
            if case let .fact(line) = effort { newFactLines.append(line) }
            if case let .fact(line) = energy { newFactLines.append(line) }
        }

        if ladder == .full {
            let reactive = ReactiveVsPlannedRule().evaluate(context, calendar: calendar)
            collect(reactive, id: .reactiveVsPlanned, into: &results, &newPlaceholders, &newFactLines)
        }

        // 冷却过滤(§2.4):02 腐烂占比 / 03 救火占比都是「越小越好」。
        let cooled = results.compactMap { result -> InsightResult? in
            applyCooldown(result)
        }
        let ranked = InsightEngine.rank(cooled)
        // 展示过的才进冷却历史(被过滤掉的不记)。重跑先清空:上一轮展示过、
        // 这一轮被冷却过滤的洞察不该留在历史里。skipStep 档 results 恒空 →
        // ranked 恒空 → shownInsights 恒空数组(E1 断言口径)。
        resetShownInsights()
        ranked.forEach { recordShownInsight($0) }

        // D7「与上期相同」(E4):与上期会话的 factSignatures 逐条比 signature,
        // 命中则标记——渲染层加弱化后缀。仍重述不折叠不冷却(v4 拍板 1)。
        let previousSignatures = previousSessions.last?.factSignatures
        if let previousSignatures {
            newFactLines = newFactLines.map { line in
                var line = line
                line.sameAsPrevious = previousSignatures.contains(line.signature)
                return line
            }
        }

        rankedResults = ranked
        // D5(v5):占位行仅在规则层(fired+fact)整空时兜底,否则隐藏——
        // 规则层已有内容时再冒「样本不足」会自相矛盾。
        insightPlaceholders = (ranked.isEmpty && newFactLines.isEmpty) ? newPlaceholders : []
        ladderNeedMore = ladder.rottingOnlyNeedMore
        insightFactLines = newFactLines
        // D6(v5):skipStep 档且完成 <3 条——规则层合法表面只剩一行窗口声明
        // (05 事实阈值未到,占位行不属该档口径),与地板 A/C 同屏,不空屏。
        showsSparseWindowNote = ladder == .skipStep && context.completedEvents.count < 3
        // 地板 A(v4 批 1):腐烂卡**实际展示**(过冷却)时点名让位——被冷却
        // 扣掉的本期不展示,地板照常点名(核心回归场景:屏不空)。skipStep
        // 档 rotting 未评估=未展示,rottingShown 恒 false(E1)。
        backlogAgeFact = InsightEngine.backlogAgeFact(
            openTasks: context.openTasks,
            now: context.now,
            calendar: calendar,
            rottingShown: ranked.contains { $0.id == .rotting }
        )
        // 地板 C(v4 批 3):原料同批,与 A 无去重(两块说的不是一件事)。
        backlogCategoryFact = InsightEngine.backlogCategoryFact(
            openTasks: context.openTasks,
            completedEvents: context.completedEvents,
            now: context.now,
            calendar: calendar
        )
        // v4 拍板 5 连带:整步存活判定改写为「地板层与规则层是否都空」,
        // 整体取代 2026-09-07 拍板①的三块判定——占位行/最小事实行降级为
        // 地板块下方的脚注,不再参与判定、不再单独撑起一屏。规则层含
        // 事实行(v5:01/05 全档),地板层含 A(批 1)、C(批 3)、B(批 4)。
        skipsInsightsWhenEmpty = ranked.isEmpty
            && insightFactLines.isEmpty
            && backlogAgeFact == nil
            && backlogCategoryFact == nil
            && backlogFlowFact == nil
    }

    /// 深读事实层收集(v5 T5/AF1):与渲染同源——地板 A/B/C、完成/积压端点、
    /// 账本方向、近 3 期趋势。值一律字符串化;id 语义自解释且稳定(E5 精确
    /// 比对依据,也是模型理解事实的唯一线索——纯 id+值,无本地化文案)。
    /// **时点=深读拉取前**(第 3 步呈现时,见 `loadDeepReadObservation`),
    /// 不是引擎跑完时:`decidedCount` 是 computed(随第 2 步划卡递增),
    /// 流程开始时恒 0,引擎时点收集会发给模型一个失真事实。
    /// fileprivate:同文件的 `loadDeepReadObservation` 是唯一调用方。
    fileprivate func refreshDeepReadFacts() {
        guard let context = insightContextValue else {
            deepReadFacts = DeepReadFactsPayload(facts: [])
            return
        }
        var collected: [DeepReadFact] = []
        if let age = backlogAgeFact {
            collected.append(contentsOf: [
                DeepReadFact(id: "backlog_total", value: String(age.total)),
                DeepReadFact(id: "backlog_fresh", value: String(age.freshCount)),
                DeepReadFact(id: "backlog_aging", value: String(age.agingCount)),
                DeepReadFact(id: "backlog_old", value: String(age.oldCount)),
            ])
        }
        if let flow = backlogFlowFact {
            collected.append(contentsOf: [
                DeepReadFact(id: "created_count", value: String(flow.createdCount)),
                DeepReadFact(id: "completed_count", value: String(flow.completedCount)),
                DeepReadFact(id: "backlog_delta", value: String(flow.backlogDelta)),
            ])
            if let start = flow.ledgerStart, let end = flow.ledgerEnd {
                collected.append(DeepReadFact(id: "backlog_prev", value: String(start)))
                collected.append(DeepReadFact(id: "backlog_now", value: String(end)))
            }
        }
        if let category = backlogCategoryFact {
            collected.append(DeepReadFact(id: "focus_category", value: category.focusCategory.rawValue))
            collected.append(DeepReadFact(id: "focus_count", value: String(category.focusCount)))
        }
        collected.append(DeepReadFact(id: "completed_oneoff", value: String(context.completedEvents.count)))
        collected.append(DeepReadFact(id: "decided_count", value: String(decidedCount)))
        // 趋势(方向 1):近 3 期收尾积压(旧 payload 哨兵 -1 跳过)。id 按
        // 「距今 N 期」命名(旧→新排列,序列不满 3 期时从更小的 N 起)——
        // trend_0/1/2 这类纯序号没有时间方向语义,模型只能猜,猜反则趋势
        // 解读反向;语义化 id 是零成本的方向约定。
        let trend = previousSessions
            .suffix(3)
            .compactMap { $0.ledger.finalBacklogCount >= 0 ? $0.ledger.finalBacklogCount : nil }
        for (index, value) in trend.enumerated() {
            let periodsAgo = trend.count - index
            collected.append(DeepReadFact(id: "backlog_\(periodsAgo)_periods_ago", value: String(value)))
        }
        deepReadFacts = DeepReadFactsPayload(facts: collected)
    }

    /// 地板 B 的取数决策(纯函数,State 侧供单测;容器层取好原料后调用,
    /// v4 复盘审阅发现 2)。展示数字与第 1 步同一 `weekSummary`(上次复盘
    /// 至今,首评回落近 7 天,数字同源不打架);**方向源与其分家**——
    /// `createdCount`(不过滤规律)与 `total`(含规律 occurrence 完成)是
    /// 两个总体,相减会说反话(规律习惯用户 21 条 occurrence 完成会被说成
    /// 「在缩 −21」,而完成 occurrence 不清积压)。方向:优先跨期账本差
    /// = 本期 `fullBacklogCount`(**全口径** init 快照,含已排未来,v5.1)−
    /// 上期 `ReviewLedger.finalBacklogCount`
    /// (复核修订二轮 N2:基线改用**上期收尾**快照,与展示窗口起点「上次
    /// 复盘完成时刻」对齐——旧口径用上期 init 快照会错位一个会话,上期
    /// 复盘内的划掉/拆小落进错位区间,被记到本期「这期」头上;上期旧
    /// payload 只有 init 快照,**不用已知错位的它兜底**,直接落窗口法),
    /// 无基线回落 `ReviewAggregator.oneOffBacklogDelta`(一次性口径的
    /// 记下−完成−划掉,窗口经 `weekWindow` 与 weekSummary 单一来源)。
    /// 返回的 `ledgerStart/End` 是账本路径的两端(上期收尾 → 本期开始),
    /// 供卡片「积压 P → Q(±D)」自证方向——数字与方向同源后不会再互相打架
    /// (复核修订二轮 N1:展示数和方向词塞同一句,用户自己一减就说 app 坏了)。
    /// - Parameter fullBacklogCount: 本期开始的全口径积压数
    ///   (`ReviewFlowState.fullBacklogCount`,= `pendingOneOffCount` init 快照)。
    ///   v5.1 起与决定人口口径的 `initialBacklogCount` 分家:账本差两端必须
    ///   同口径,拿决定人口数当端点会把已排未来算成「在缩」的幻影。
    static func backlogFlowNumbers(
        inputs: ReviewFlowRecapInputs,
        previousSessions: [ReviewSession],
        fullBacklogCount: Int,
        now: Date,
        calendar: Calendar
    ) -> (created: Int, completed: Int, backlogDelta: Int, ledgerStart: Int?, ledgerEnd: Int?, isFirstPeriod: Bool) {
        let since = previousSessions.last?.completedAt
        let summary = RecapSummaryBuilder.weekSummary(
            since: since,
            today: now,
            calendar: calendar,
            allTodos: inputs.allTodos,
            completedTodos: inputs.completedTodos,
            recurringCompletions: inputs.recurringCompletions
        )
        let backlogDelta: Int
        var ledgerStart: Int?
        var ledgerEnd: Int?
        if let baseline = previousSessions.last?.ledger.finalBacklogCount, baseline >= 0 {
            backlogDelta = fullBacklogCount - baseline
            ledgerStart = baseline
            ledgerEnd = fullBacklogCount
        } else {
            let window = RecapSummaryBuilder.weekWindow(since: since, today: now, calendar: calendar)
            backlogDelta = ReviewAggregator.oneOffBacklogDelta(
                inputs.allTodos,
                from: window.start,
                to: window.end,
                calendar: calendar
            )
        }
        return (
            created: summary.createdCount,
            completed: summary.total,
            backlogDelta: backlogDelta,
            ledgerStart: ledgerStart,
            ledgerEnd: ledgerEnd,
            isFirstPeriod: previousSessions.isEmpty
        )
    }

    /// 地板 B 快照(容器层取数算好后注入,`loadInsightContext` 时机;
    /// 必须在 `runInsightEngine` 之前——存活判定要读它)。本期零进零出
    /// → nil(整块不渲染、不参与判定,「新增 0 完成 0」是噪音行)。
    /// **「零进零出」只看展示数,不看 `backlogDelta`**(有意):账本差路径下
    /// delta ≠ 0 而 0/0 仍可达——复核修订二轮 N2 对齐基线后,剩下的可达路径
    /// 是**删除与一次性↔规律互转**:账本两端快照看得见(积压少了),展示数
    /// 看不见(没有「删了 N」这个数);「这期完成 0 新增 0——清单在缩」依然
    /// 自相矛盾,没有展示数佐证的方向不拿「这期」口吻说,照旧 nil。窗口法
    /// 路径到不了这个分支:abandon 只有复盘流程一个出口(`store.abandon`
    /// 的调用方全在流程内),落不进两次会话之间的窗口;记下/完成任一发生
    /// 展示数即非零。方向源见 `BacklogFlowFact.backlogDelta`——展示数字
    /// (第 1 步同源)与方向分开传,别在视图里拿展示数相减。
    func recordBacklogFlow(
        created: Int,
        completed: Int,
        backlogDelta: Int,
        ledgerStart: Int?,
        ledgerEnd: Int?,
        isFirstPeriod: Bool
    ) {
        guard created > 0 || completed > 0 else {
            backlogFlowFact = nil
            return
        }
        backlogFlowFact = BacklogFlowFact(
            createdCount: created,
            completedCount: completed,
            backlogDelta: backlogDelta,
            ledgerStart: ledgerStart,
            ledgerEnd: ledgerEnd,
            isFirstPeriod: isFirstPeriod
        )
    }

    /// 对一条触发的洞察套冷却判定。无历史(第一次展示)直接放行;有历史按
    /// `InsightEngine.cooldown` 三条件。`.effectChanged(improved: true)` 换
    /// improving 文案。
    private func applyCooldown(_ result: InsightResult) -> InsightResult? {
        guard let input = ReviewCooldownHistory.input(
            insightID: result.id,
            sessions: previousSessions,
            currentEffectSize: result.effectSize,
            lowerIsBetter: true
        ) else {
            return result // 无历史:第一次展示,放行
        }
        switch InsightEngine.cooldown(input) {
        case .success(let reason):
            if case .effectChanged(let improved) = reason, improved {
                return result.withTone(.improving)
            }
            return result
        case .failure:
            return nil // 冷却中:本期不展示
        }
    }

    private func collect(
        _ availability: InsightAvailability,
        id: InsightID,
        into results: inout [InsightResult],
        _ placeholders: inout [(InsightID, Int)],
        _ factLines: inout [InsightFactLine]
    ) {
        switch availability {
        case .fired(let result):
            results.append(result)
        case .placeholder(let needMore):
            placeholders.append((id, needMore))
        case .fact(let line):
            // v4 拍板 3+6:事实行不进 results(→ 不过冷却、不进
            // shownInsights、不参与卡排序),单独收集供整步存活判定与渲染。
            factLines.append(line)
        case .hidden:
            break
        }
    }

    // MARK: 第 2 步决定

    /// 右滑 → 排进下周(dueDate 写入在视图层走 store.updateFull,origin = .review)。
    func markScheduled(_ todo: TodoItemData) {
        processedIDs.insert(todo.id)
        scheduled.append(todo)
        removeFromDeck(todo.id)
    }

    /// 「今天就做」。不进第 4 步候选池。
    func markToday(_ todo: TodoItemData) {
        processedIDs.insert(todo.id)
        todayPicked.append(todo)
        removeFromDeck(todo.id)
    }

    /// 左滑 → 划掉。入撤销栈(拍板 7:undo 只覆盖划掉)。
    func markAbandoned(_ todo: TodoItemData) {
        processedIDs.insert(todo.id)
        abandonedStack.append(todo)
        removeFromDeck(todo.id)
    }

    /// 洞察腐烂卡的当场动作「不做了」(2026-09-01 v2「洞察卡带当场动作」;
    /// 写库在视图层,本方法只改状态)。条目可能在前 8 卡堆或排序尾部,
    /// 两处都清;不在(已处理过)时返回 false。决定数照常 +1(拍板 4);
    /// 尾部条目也因此进 processedIDs、计入 inputCount(口径例外见 `Ledger`)。
    @discardableResult
    func abandonFromInsight(id: UUID) -> Bool {
        if let todo = deck.first(where: { $0.id == id }) {
            markAbandoned(todo)
            return true
        }
        if let todo = tail.first(where: { $0.id == id }) {
            markAbandoned(todo)
            tail.removeAll { $0.id == id }
            return true
        }
        return false
    }

    /// 洞察地板 A 当场「排下周」(v4 批 1;写库在视图层,与第 2 步右滑同一
    /// 落点:下周一用户日起点、origin = .review)。与 `abandonFromInsight`
    /// 同构:条目可能在卡堆或尾部,两处都清;不在(已处理过)时返回 false。
    /// 排进的进 `scheduled` → 第 4 步候选池(「排下周」的条目天然入池,
    /// 不依赖兜底池方案,见附带发现 2)。
    @discardableResult
    func scheduleFromInsight(_ todo: TodoItemData) -> Bool {
        let existed = deck.contains { $0.id == todo.id } || tail.contains { $0.id == todo.id }
        guard existed else { return false }
        markScheduled(todo)
        tail.removeAll { $0.id == todo.id }
        return true
    }

    /// 按 id 在卡堆 ∪ 尾部找条目(洞察当场动作的写库 payload 来源)。
    func todo(withId id: UUID) -> TodoItemData? {
        deck.first { $0.id == id } ?? tail.first { $0.id == id }
    }

    /// 拆小提交成功后调用。原任务不进撤销栈(拆小不提供 undo,拍板 7)。
    /// v4 批 1:地板 A「拆小」深链可能指向**尾部**条目——同步清尾部
    /// (卡堆口径的既有调用是 no-op,行为不变)。
    func markSplit(_ todo: TodoItemData) {
        processedIDs.insert(todo.id)
        splitCount += 1
        removeFromDeck(todo.id)
        tail.removeAll { $0.id == todo.id }
    }

    /// 撤销最近一次划掉(unabandon 写库在视图层)。返回被撤销的任务,nil = 栈空。
    func popAbandonForUndo() -> TodoItemData? {
        guard let todo = abandonedStack.popLast() else { return nil }
        processedIDs.remove(todo.id)
        deck.insert(todo, at: 0)
        return todo
    }

    private func removeFromDeck(_ id: UUID) {
        deck.removeAll { $0.id == id }
    }

    /// 洞察腐烂卡深链聚焦:把对应卡片稳定换到卡堆最前(不在卡堆时无操作——
    /// 已处理过的任务没有「对应卡片」可跳)。
    func bringToFrontOfDeck(_ id: UUID) {
        guard let index = deck.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let todo = deck.remove(at: index)
        deck.insert(todo, at: 0)
    }

    /// insightContext 到位后重排卡堆与尾部(2026-09-01 拍板 2 的时序落地:
    /// deck 在 init 用空推迟数据排过一次,context 异步到达后必须用真实
    /// deferCounts 重排,否则冷启动那帧排出来的是错的)。已处理条目不在
    /// deck/tail 里,天然不回流。
    func rankDeck(deferCounts: [UUID: Int], now: Date = Date()) {
        let pool = deck + tail
        guard !pool.isEmpty else { return }
        let ranked = TriageRanking.rank(pool, deferCounts: deferCounts, now: now)
        deck = Array(ranked.prefix(TriageRanking.deckSize))
        tail = Array(ranked.dropFirst(TriageRanking.deckSize))
    }

    // MARK: 第 2 步 · 批量出口(拍板 3:复用「稍后」,不新增 somedayAt 终态)

    /// 尾部里可一键推「稍后」的:停滞 ≥ 21 用户天(v5 拍板 3,与地板 A 的
    /// 21+ 档同尺)**且** AI 识别成功。`.rawFallback` / `.unparsed` 即使清了
    /// 三字段也只落「没能识别」而不是「稍后」,不承诺做不到的落点,排除在外。
    var somedayBatchCandidates: [TodoItemData] {
        tail.filter {
            TriageRanking.stagnationDays(of: $0, now: Date()) >= TriageRanking.batchStagnationDays
                && $0.extractionOutcome == .parsed
        }
    }

    /// 尾部里既不进卡堆也不进批量出口的条数(UI 呈现「其余 N 件先不动」,
    /// 防止用户误以为所有积压都被处理了)。
    var untouchedTailCount: Int {
        tail.count - somedayBatchCandidates.count
    }

    /// 批量出口执行(视图层 store 写库后调用):快照原字段(整批撤销用)、
    /// 计数累加、尾部清掉对应条目。不进 processedIDs / abandonedStack——
    /// 推后不是「决定」(拍板 4),也不是划掉。
    ///
    /// 参数传**实际写入的批**,不在此二次求值 `somedayBatchCandidates`——
    /// 它依赖 `Date()`,与视图侧取批两次求值可能错位(边界跨 21 天门槛时
    /// 快照与落库不是同一批)。部分失败时视图侧只传成功子集:快照严格等于
    /// 已落库的条目,未写入的留在尾部可重推(重推幂等,已清的再清是 no-op)。
    func markSomedayBatchExecuted(batch: [TodoItemData]) {
        guard !batch.isEmpty else { return }
        somedayUndoSnapshot = batch
        somedayCount += batch.count
        let ids = Set(batch.map(\.id))
        tail.removeAll { ids.contains($0.id) }
    }

    /// 整批撤销(视图层把快照原字段写回 store 成功后调用):条目回尾部、
    /// 计数回退、快照清空(一次性,重复撤销无操作)。
    func undoSomedayBatch() {
        guard let batch = somedayUndoSnapshot else { return }
        somedayUndoSnapshot = nil
        somedayCount -= batch.count
        tail.append(contentsOf: batch)
    }

    // MARK: 第 4 步决定

    /// 第 4 步选择切换。选中数已达上限(3)时切换到取消态仍允许(取消不受限)。
    func toggleCommitSelection(_ todo: TodoItemData) {
        if let index = commitSelection.firstIndex(where: { $0.id == todo.id }) {
            commitSelection.remove(at: index)
        } else if commitSelection.count < 3 {
            commitSelection.append(todo)
        }
    }

    // MARK: 第 5 步 · 账本

    /// 账本数字(第 5 步渲染,阶段 4 持久化)。
    struct Ledger: Equatable, Sendable {
        /// 卡堆侧总数 = 逐张决定的 + 仍留在卡堆的。2026-09-01 拍板 1 截断后
        /// 尾部不计入——「N / M」计数器只对用户真正面对过的卡有意义。
        /// **例外**:洞察腐烂卡当场「不做了」的尾部条目走 `abandonFromInsight`
        /// → `markAbandoned`(进 processedIDs),照常计入——用户确实面对并
        /// 决定了它(拍板 4:决定数同理 +1),若从 inputCount 排除会出现
        /// decidedCount > inputCount 的口径倒挂。
        let inputCount: Int
        /// 处理后仍留在卡堆的(M,含撤销回来的)。
        let remainingCount: Int
        let scheduledCount: Int
        let abandonedCount: Int
        let splitCount: Int
        let todayCount: Int
        let pinnedCount: Int
        /// 批量推「稍后」条数(单独一行,不并决定数,拍板 4)。
        let somedayCount: Int
    }

    var ledger: Ledger {
        Ledger(
            inputCount: processedIDs.count + deck.count,
            remainingCount: deck.count,
            scheduledCount: scheduled.count,
            abandonedCount: abandonedStack.count,
            splitCount: splitCount,
            todayCount: todayPicked.count,
            pinnedCount: commitSelection.count,
            somedayCount: somedayCount
        )
    }

    /// 「你决定了 N 件」的 N(2026-09-01 拍板 4):逐张决定的四种去向之和。
    /// 批量推「稍后」**不算**——逐张决定的 28 件 ≠ 一键扫掉的 28 件,
    /// 不能用同一句话庆祝。
    var decidedCount: Int {
        scheduled.count + todayPicked.count + abandonedStack.count + splitCount
    }

    /// ⑤ 屏主卡渲染判定(v3 拍板 10「账本永远在」;四态 = 三态 + 边界不出)。
    /// 视图(`ReviewStepLedger.summaryCard`)按此渲染,**别在视图里重写条件**——
    /// 三态/边界(全零 + 零积压不出)的单测在 `ReviewFlowStateTests`
    /// (docs v3 验证章「ReviewStepLedger 三态」)。
    enum LedgerCardContent: Equatable, Sendable {
        /// 有逐张决定 → 「你决定了 N 件」+ caption(+批量行 / 明细行)。
        case decided
        /// 零决定但有批量推后 → 只出批量行(现状已支持)。
        case batchOnly
        /// 全零但有积压 → 「这次一件都没决定,N 件原样留着」
        /// (N = `initialBacklogCount` init 快照,与 ② 屏 lede 同源;事实陈述,
        /// 不是审判——名叫 Ledger 的屏上不能没有账本)。
        case noneDecided
        /// 全零且零积压(本期本就没有待处理)→ 整卡不出(「0 件原样留着」是噪音)。
        case omitted
    }

    var ledgerCardContent: LedgerCardContent {
        if decidedCount > 0 { return .decided }
        if ledger.somedayCount > 0 { return .batchOnly }
        return initialBacklogCount > 0 ? .noneDecided : .omitted
    }

    // MARK: 阶段 4 · 会话组装

    /// 清空展示快照(runEngine 每次重跑前调用):重试 / 原料重载后,上一轮展示过
    /// 但这一轮被冷却过滤的洞察不该留在历史里——没展示的不进 `shownInsights`。
    func resetShownInsights() {
        shownInsights = []
    }

    /// 记录一条本期展示过的洞察(第 3 步 runEngine 对每张实际展示的卡调用;
    /// 被冷却过滤掉的不记——没展示的不该进冷却历史)。upsert:重试 / 原料重载
    /// 会让 runEngine 再跑一遍,同一洞察只留最后一份快照。
    func recordShownInsight(_ result: InsightResult) {
        let snapshot = InsightSnapshot(id: result.id, effectSize: result.effectSize, strength: result.strength)
        if let index = shownInsights.firstIndex(where: { $0.id == snapshot.id }) {
            shownInsights[index] = snapshot
        } else {
            shownInsights.append(snapshot)
        }
    }

    /// 记录本期取数区间(`loadInsightContext` 调用)。
    func recordPeriod(start: Date, end: Date) {
        periodStart = start
        periodEnd = end
    }

    /// 上次复盘的「问问自己」回答(跨期对照卡数据源)。空白视同没有。
    var lastVoiceNote: String? {
        guard let note = previousSessions.last?.voiceNote?
            .trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
        return note
    }

    /// D2 对质区数据源(v5):最近一条非空复盘笔记——间隔漂移时「最近非空」
    /// 即「上期」的诚实口径;上期没写 → nil(对质区整块隐藏,不放占位)。
    /// 非空判定用 trim 后口径(纯空白的笔记视同没写——否则渲染出看不见
    /// 正文的对质卡,还会遮蔽更早的真实笔记),返回去首尾空白的原文,
    /// 不做长度裁剪(收起=4 行、长文展开由视图层 `lineLimit` 承担)。
    /// 提取为静态纯函数供容器调用与单测(S6:对质区 nil/短/长三态)。
    static func lastConfrontationNote(sessions: [ReviewSession]) -> String? {
        lastConfrontationEntry(sessions: sessions)?.note
    }

    /// D2 对质区的完整数据(v6 §3.2):最近一条非空笔记 + 它是否为原样保存的
    /// AI 草稿(第 1 步「上期你写了」小标题旁挂来源 chip 用)。选择逻辑与
    /// `lastConfrontationNote` 单一来源。
    static func lastConfrontationEntry(sessions: [ReviewSession]) -> (note: String, isUneditedAIDraft: Bool)? {
        guard let session = sessions.last(where: { candidate in
            (candidate.voiceNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }), let note = session.voiceNote?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        return (note: note, isUneditedAIDraft: session.voiceNoteIsUneditedAIDraft ?? false)
    }

    /// 收尾落库:从 State 组装 `ReviewSession`(`ReviewLedger` 从 `ledger` 映射)。
    /// 纯函数,`VoiceTodoTests` 直测账本 → session 的映射。
    /// - Parameter finalTodos: 收尾时刻的 store 工作集快照(与 init 的 `todos`
    ///   同参数形状)——`finalBacklogCount` 在此按 `ReviewAggregator.pendingOneOffCount`
    ///   (与 init 快照同口径)重数(v4 复核修订二轮 N2:地板 B 的跨期基线要
    ///   「上期收尾」快照,与展示窗口起点对齐,见 `ReviewLedger.finalBacklogCount`
    ///   注释)。注入数组而非现成计数:计数是下期「账本差」的唯一基线数据源,
    ///   口径随本函数进测试,容器只剩传快照一行,glue 归零。
    func buildSession(completedAt: Date, finalTodos: [TodoItemData]) -> ReviewSession {
        let finalBacklogCount = ReviewAggregator.pendingOneOffCount(finalTodos)
        let ledger = ledger
        let trimmedNote = voiceAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)
        return ReviewSession(
            completedAt: completedAt,
            periodStart: periodStart,
            periodEnd: periodEnd,
            voiceNote: trimmedNote.isEmpty ? nil : trimmedNote,
            // v6 §3.2:原样保存的 AI 草稿要能被识别——保存的笔记 trim 后与深读
            // 草稿 trim 后完全相同 → true(下期展示端挂「AI 草稿(你保留的)」chip);
            // 改过 → false;没写 → nil(旧 payload 同为 nil,视为用户写的)。
            voiceNoteIsUneditedAIDraft: uneditedAIDraftFlag(note: trimmedNote),
            // 洞察步被降级跳过时原料为 nil → 完成数不可统计,存 nil(2026-08-23)。
            completedCount: insightContextValue?.completedEvents.count,
            ledger: ReviewLedger(
                inputCount: ledger.inputCount,
                // v4 批 4:积压总数落库(趋势线数据源)= **全口径** init 快照
                // (`fullBacklogCount`,与收尾 finalBacklogCount 同口径;v5.1 起
                // 决定人口的 initialBacklogCount 排除已排未来,不能当积压数),
                // 非卡堆口径的 inputCount——三者语义不同,见 ReviewLedger 注释。
                backlogCount: fullBacklogCount,
                finalBacklogCount: finalBacklogCount,
                remainingCount: ledger.remainingCount,
                scheduledCount: ledger.scheduledCount,
                todayCount: ledger.todayCount,
                abandonedCount: ledger.abandonedCount,
                splitCount: ledger.splitCount,
                pinnedCount: ledger.pinnedCount,
                somedayCount: ledger.somedayCount
            ),
            shownInsights: shownInsights,
            // E4(v5):事实行结构化标识落库——D7 下期「与上期相同」比较用。
            // 无事实行存 nil(旧 payload 同为 nil,口径一致)。
            factSignatures: insightFactLines.isEmpty ? nil : insightFactLines.map(\.signature)
        )
    }

    /// §3.2 的三态判定(纯函数供单测):笔记为空 → nil;与深读草稿(同样
    /// trim 后)完全相同 → true;其余 → false。
    private func uneditedAIDraftFlag(note trimmedNote: String) -> Bool? {
        guard !trimmedNote.isEmpty else { return nil }
        guard let draft = deepReadResult?.draft
                .trimmingCharacters(in: .whitespacesAndNewlines), !draft.isEmpty else {
            return false
        }
        return trimmedNote == draft
    }
}

// MARK: - 流程容器

/// 五步复盘流程容器(阶段 3):步骤条、底部主按钮、步骤转场。
///
/// 数据流:`ReviewFlowState` 持本次全部决定;store 写入(dueDate / abandon /
/// split)在视图侧 do-catch,失败走 `coordinator.handleError`(显式 toast,不静默)。
/// 撤销只覆盖划掉(拍板 7);置顶走 `ReviewPinningStore`(拍板 6,不动 sortOrder)。
struct ReviewFlowView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    let store: any ReviewFlowStore
    /// 拆小 sheet 的 AI 候选源(2026-08-23 拆小改版)。nil → sheet 直接手写降级。
    var splitter: (any TodoSplitterProtocol)? = nil
    /// 拆小 sheet 的麦克风(与首页共用同一实例)。nil → 「说一句」行隐藏。
    var voiceInput: (any VoiceInputProtocol)? = nil
    /// 笔记语义对照的提取器(2026-08-23,任务 #4)。nil → 收尾不做 AI 分析,
    /// 笔记照存,下期退化为纯文本。
    var noteAnalyzer: (any ReviewNoteAnalyzerProtocol)? = nil
    /// 深读观察器(v5 T5 批 3)。nil → 第 3 步无 AI 观察卡、第 5 步无草稿
    /// 预填(与 noteAnalyzer 同注入链,AppCoordinator 组装)。
    var deepReader: (any DeepReadObservationProtocol)? = nil

    /// 复盘漏斗 A17 的时长起点(v5 T1/E8):首次创建时记,finishSession 算
    /// durationMS。必须 `@State`——fullScreenCover 的 content 闭包会随父视图
    /// body 重评估重新执行 init(复盘内每次写库都会触发父页状态更新),普通
    /// 存储属性会被重置,时长会塌缩到最后一次决定的时刻。
    @State private var startedAt = Date()
    /// 收尾重入护栏:dismiss 动画完成前连点「完成」会让 finishSession 跑两次
    /// (session 双追加 + `review_flow_finished` 双记),首跑即锁死。
    @State private var hasFinishedSession = false

    /// 第 1 步的统计摘要(2026-10 按窗取数改造:原先挂在 `ReviewStepRecap`
    /// 上的三个全量 `@Query` 移到容器层按窗查——第 2 步每次划卡写库不再触发
    /// 无时间下界的全表重查,回跳第 1 步时经 `.task(id: currentStep)` 只重查
    /// 本期窗口)。nil = 加载中,第 1 步数字块暂不渲染。
    @State private var recapSummary: ReviewSummary?

    @State private var state: ReviewFlowState

    init(
        store: any ReviewFlowStore,
        splitter: (any TodoSplitterProtocol)? = nil,
        voiceInput: (any VoiceInputProtocol)? = nil,
        noteAnalyzer: (any ReviewNoteAnalyzerProtocol)? = nil,
        deepReader: (any DeepReadObservationProtocol)? = nil
    ) {
        self.store = store
        self.splitter = splitter
        self.voiceInput = voiceInput
        self.noteAnalyzer = noteAnalyzer
        self.deepReader = deepReader
        // 工作集快照在 init 一次取齐:卡堆输入不随后续 store 写入回流
        // (拆小产生的子任务不该再弹回卡堆)。历史会话同批注入(冷却 /
        // 跨期对照的数据源,阶段 4);上次置顶 id 同批快照(setPinned 整体
        // 覆写 → 集合即「上次定的重点」,2026-08-25)。
        _state = State(initialValue: ReviewFlowState(
            todos: store.todos,
            previousSessions: ReviewSessionStore.shared.allSessions(),
            lastPinnedIDs: ReviewPinningStore.shared.pinnedIDs()
        ))
        // 复盘漏斗 A16(v5 T1/E8 口径):开始=本视图呈现(用户点入口卡
        // 「开始」→ fullScreenCover 创建)。**不能记在 init**——cover 的
        // content 闭包随父视图 body 重评估会重复执行 init(复盘内每次写库
        // 都触发 ReviewView 的 @Query 更新),记在 init 会让每个决定多记
        // 一枚 started(TELEMETRY.md「每次流程各记一枚」被打破)。埋点
        // 因此移入 body 的 `.task`(每次呈现只跑一次),见 `recordFlowStarted`。
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperTextureBackground()

                VStack(spacing: 0) {
                    stepBar
                        .padding(.horizontal, WarmSpacing.lg)
                        .padding(.top, WarmSpacing.sm)

                    stepContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    bottomBar
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if state.currentStep == .recap {
                            dismiss()
                        } else {
                            withAnimation(WarmAnimation.springStandard) {
                                state.retreat()
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .flipsForRightToLeftLayoutDirection(true)
                    }
                    .accessibilityIdentifier("ReviewFlowBack")
                }
                ToolbarItem(placement: .principal) {
                    Text(stepTitle)
                        .font(WarmFont.headline(15))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityIdentifier("ReviewFlowClose")
                }
            }
        }
        .task { recordFlowStarted() }
        .task { await loadInsightContext() }
        .task(id: state.currentStep) {
            // 第 1 步(重)进入时按窗重查摘要:首次进流程与从后续步骤回跳都
            // 覆盖——划卡/拆小/排期写过库,回跳后的数字要反映这些变化
            // (原先 @Query 自动重跑的行为,现在只重算本期范围)。
            if state.currentStep == .recap {
                await loadRecapSummary()
            }
        }
        // E6 呈现镜像(必须):根级同意 sheet 在本 fullScreenCover 常驻期间
        // 无法呈现(UKit 单 presenter 单模态,实验证实)——不镜像的话,未同意
        // 用户在复盘内点麦克风无任何反应,且 `ensureAIConsent` 的 continuation
        // 永不 resume,重入护栏会把后续所有 gate(含首页录音)判 false 直到重启。
        // 拆小 sheet 场景另有一层镜像(见 `ReviewStepTriage.splitSheet`);决议
        // 仍走 coordinator 统一出口,同一 binding 多层只有最深未占用上下文会弹。
        .sheet(isPresented: $coordinator.showAIConsent, onDismiss: {
            coordinator.handleAIConsentDismissed(granted: false)
        }) {
            AIConsentSheet()
                .environmentObject(coordinator)
        }
        // toast 镜像:根级 toast overlay 被本 cover 全屏遮挡,不镜像则流程内
        // 错误(S2:store 写失败/麦克风失败)用户不可见。绑定同一 coordinator
        // 状态,cover 内这层是唯一可见实例。
        .toast(
            message: coordinator.toastMessage,
            style: coordinator.toastStyle,
            isPresented: $coordinator.showToast,
            actionTitle: coordinator.toastActionTitle,
            action: coordinator.toastAction
        )
    }

    /// 深读拉取(v5 T5 批 3):**第 3 步首次呈现时**触发(挂在
    /// `ReviewStepInsights` 的 `.task` 上)——此刻引擎必已跑完
    /// (`skipsInsightsWhenEmpty` 在进本步前定好),`decidedCount` 也已随
    /// 第 2 步划卡落定;任何失败(网络/未知 mode/不接地/限额 429)→ nil
    /// 不显示,D4 口径。代理未部署 deep-read 时按 invalid mode 400 落
    /// catch,同样静默降级。
    private func loadDeepReadObservation() async {
        guard let deepReader else { return }
        // 一次会话只拉一次:第 3 步回跳重进会重跑 .task,重复拉取白烧
        // E11 限额(10/天);失败不重试(D4 降级口径)。
        guard !state.hasAttemptedDeepRead else { return }
        // E6(三入口同 gate 的深读路):未同意 AI 披露就不发任何内容给代理
        // ——facts 虽是聚合数字,也属「本次会话发往代理的内容」。与录音/
        // 笔记路径同源判 `AppGroupConfig.aiConsentGranted()`(`ensureAIConsent`
        // 内部同一查询);不弹卡打断——深读是后台增强,未同意=本期不显示,
        // 用户日后同意(如首页录音弹卡)后下期自然恢复。
        guard AppGroupConfig.aiConsentGranted() else {
            VoiceTodoLog.coordinator.info("review.deepread.skipped reason=ai_consent")
            return
        }
        // 事实层此刻现收集(decidedCount 等以拉取时点为准);<3 条不值得调
        // (代理侧也有 <3 降级,这里省一次调用)。
        state.refreshDeepReadFacts()
        guard state.deepReadFacts.facts.count >= 3 else { return }
        // 确认要发请求才置位——未同意/事实不足都没消耗限额,不挡「用户
        // 中途同意后回跳重进」的重试路。
        state.markDeepReadAttempted()
        let result = await deepReader.deepReadObservation(
            facts: state.deepReadFacts,
            locale: .current
        )
        state.recordDeepReadResult(result)
    }

    /// 复盘漏斗 A16(v5 T1/E8):开始=流程呈现,`.task` 每次呈现只跑一次
    /// (父 body 重评估不重跑,身份不变)。pendingCount 与入口卡/卡堆输入
    /// 同口径(拍板 4)。参数只数字。
    private func recordFlowStarted() {
        Telemetry.record(.reviewFlowStarted(
            pendingCount: ReviewFlowState.triageInput(from: store.todos).count
        ))
    }

    // MARK: 数据加载

    /// 第 1 步统计摘要的按窗取数(2026-10 改造):窗口 = 上次复盘至今
    /// (v3 拍板 1,首次回落近 7 天),与 `weekSummary` 经 `weekWindow` 单一
    /// 来源;「还挂着」从 `store.todos` 工作集内存过滤(全时段积压口径,
    /// 与入口卡/卡堆三处同源的硬约束),到期数走 `dueTodoCount`。
    /// 失败不静默:error 日志 + toast(现有 `presentError` 路径),摘要保留
    /// 上一份;`.task(id: currentStep)` 回跳本步时自动重试。
    private func loadRecapSummary() async {
        let since = state.previousSessions.last?.completedAt
        let today = Date()
        let calendar = Calendar.current
        let window = RecapSummaryBuilder.weekWindow(since: since, today: today, calendar: calendar)
        do {
            async let inputs = store.reviewWindowInputs(from: window.start, to: window.end)
            let todayStart = DayClock.startOfUserDay(for: today, calendar: calendar)
            let weekEnd = calendar.date(byAdding: .day, value: 7, to: todayStart) ?? todayStart
            async let dueCount = store.dueTodoCount(
                dueOnOrAfter: calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart,
                dueBefore: calendar.date(byAdding: .day, value: 1, to: weekEnd) ?? weekEnd
            )
            let pendingCount = ReviewAggregator.pendingOneOffCount(store.todos)
            let (windowInputs, upcoming) = try await (inputs, dueCount)
            // 过期写回护栏(同 ReviewView.reloadSummaries):`.task(id: currentStep)`
            // 取消的旧任务仍会跑完(取消是协作式的),步骤快速振荡时旧任务的
            // 赋值可能落在新任务之后——第 1 步会显示划卡/拆小**之前**的本期
            // 数字且无自动纠正。赋值前校验仍在第 1 步且任务未被取消。
            guard state.currentStep == .recap, !Task.isCancelled else { return }
            recapSummary = RecapSummaryBuilder.summary(
                calendar: calendar,
                periodLabel: RecapSummaryBuilder.weekWindowLabel(
                    windowStart: window.start, today: today, calendar: calendar
                ),
                start: window.start,
                end: window.end,
                inputs: windowInputs,
                pendingOneOffCount: pendingCount,
                upcomingDueIn7DaysCount: upcoming
            )
        } catch {
            VoiceTodoLog.coordinator.error("review.flow.recap_summary.load.failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            presentError(error)
        }
    }

    /// 洞察原料在流程启动时 await 一次(§1.4:不放 body)。失败显式记错误态,
    /// 洞察步展示错误 + 重试;triage 的推迟斜杠降级为「记下 N 天了」,不静默。
    private func loadInsightContext() async {
        let today = Date()
        let start = Calendar.current.date(byAdding: .month, value: -1, to: DayClock.startOfUserDay(for: today)) ?? today
        let end = Calendar.current.date(byAdding: .day, value: 1, to: DayClock.startOfUserDay(for: today)) ?? today
        do {
            // 地板 B 快照先落(存活判定在 runInsightEngine 里读它)。取数走
            // `reviewFlowRecapInputs` 一次性完成(v4 复盘审阅发现 7:原先的
            // 容器级 @Query 全期常驻,第 2 步每次划卡写库都会重跑无时间下界
            // 的全表查询);失败与洞察原料共用同一条显式错误路径(错误 + 重试)。
            let recapInputs = try await store.reviewFlowRecapInputs()
            snapshotBacklogFlow(now: today, inputs: recapInputs)
            let context = try await store.insightContext(from: start, to: end)
            state.insightContextValue = context
            state.insightLoadError = nil
            state.recordPeriod(start: start, end: end)
            state.configureInsightsLadder()
            // v3 拍板 7:引擎与阶梯同时机跑(失败重试路径随本函数重跑),
            // 空结果在此刻就定 skipsInsightsWhenEmpty——进第 3 步前定好,
            // 不闪屏。
            state.runInsightEngine()
            // 拍板 2 的时序要求:deck 在 init 用空推迟数据排过,真实 deferCounts
            // 到位后重排一次(已处理条目不回流,见 rankDeck)。
            state.rankDeck(deferCounts: context.deferCounts)
        } catch {
            let wrapped = (error as? VoiceTodoError) ?? VoiceTodoError.wrapStorage(error, for: .read)
            VoiceTodoLog.coordinator.error("review.flow.insight_load.failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            state.insightLoadError = wrapped
        }
    }

    /// 地板 B 快照:原料一次取齐后交 `ReviewFlowState.backlogFlowNumbers`
    /// (展示数字与方向的分家理由、路径选择与哨兵处理都在其注释),结果注入 state。
    private func snapshotBacklogFlow(now: Date, inputs: ReviewFlowRecapInputs) {
        let numbers = ReviewFlowState.backlogFlowNumbers(
            inputs: inputs,
            previousSessions: state.previousSessions,
            fullBacklogCount: state.fullBacklogCount,
            now: now,
            calendar: .current
        )
        state.recordBacklogFlow(
            created: numbers.created,
            completed: numbers.completed,
            backlogDelta: numbers.backlogDelta,
            ledgerStart: numbers.ledgerStart,
            ledgerEnd: numbers.ledgerEnd,
            isFirstPeriod: numbers.isFirstPeriod
        )
    }

    // MARK: 错误呈现

    /// 流程内 store 写入失败的显式呈现(错误显式传播:日志 + toast,不静默)。
    /// 复盘里的写失败都是存储类错误,统一走 `ErrorMessages.storageError` 文案。
    private func presentError(_ error: Error) {
        VoiceTodoLog.coordinator.error("review.flow.store_op.failed step=\(state.currentStep.rawValue) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
        coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
    }

    // MARK: 步骤渲染

    private var stepTitle: String {
        switch state.currentStep {
        case .recap: return String(localized: "review.flow.step.recap")
        case .triage: return String(localized: "review.flow.step.triage")
        case .insights: return String(localized: "review.flow.step.insights")
        case .commit: return String(localized: "review.flow.step.commit")
        case .ledger: return String(localized: "review.flow.step.ledger")
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch state.currentStep {
        case .recap:
            // 对质区数据一次取全(note + §3.2 草稿标记同源,别重复遍历会话)。
            let lastEntry = ReviewFlowState.lastConfrontationEntry(sessions: state.previousSessions)
            ReviewStepRecap(
                lastReviewDate: state.previousSessions.last?.completedAt,
                lastPinnedOutcome: state.lastPinnedOutcome.map { outcome in
                    (completed: outcome.completed, pending: outcome.pending)
                },
                // v6:主卡逐条列表的数据源(init 快照派生,与结局计数同口径)。
                lastPinnedTasks: state.lastPinnedTasks,
                // D2(v5):上期笔记原话对质(提取逻辑收口在
                // `lastConfrontationEntry(sessions:)`,供单测 S6 三态;
                // §3.2 连带把「是否原样 AI 草稿」一起带给第 1 步)。
                lastNote: lastEntry?.note,
                lastNoteIsUneditedAIDraft: lastEntry?.isUneditedAIDraft ?? false,
                // 2026-10 按窗取数:摘要由容器 `loadRecapSummary` 查好传入,
                // 视图不再挂全量 @Query(数字口径不变,护栏 ReviewWindowQueryParityTests)。
                summary: recapSummary
            )
        case .triage:
            ReviewStepTriage(
                state: state,
                store: store,
                onError: { presentError($0) },
                onUndoToast: { coordinator.showToast(message: $0, style: .info) },
                splitter: splitter,
                voiceInput: voiceInput,
                ensureConsent: { await coordinator.ensureAIConsent() }
            )
        case .insights:
            ReviewStepInsights(
                state: state,
                onRetryInsights: { Task { await loadInsightContext() } },
                onJumpToTriage: {
                    withAnimation(WarmAnimation.springStandard) {
                        state.retreat(toTriage: true)
                    }
                },
                // 腐烂卡当场「不做了」:先写库后改状态,与第 2 步 abandon 同序
                // (失败只报错,状态不动)。id 已不在卡堆/尾部(处理过)时
                // 状态侧无操作——重复 abandon 只会刷新时间戳,无事件重复。
                onAbandonTask: { todoId in
                    do {
                        try store.abandon(todoId)
                        _ = state.abandonFromInsight(id: todoId)
                        HapticFeedback.light()
                    } catch {
                        presentError(error)
                    }
                },
                // 地板 A 当场「排下周」(v4 批 1):与第 2 步右滑同一落点/同一
                // origin(复盘排期不记推迟);payload 从卡堆 ∪ 尾部找,其余
                // 字段原样回写。先写库后改状态,失败只报错。
                onScheduleTask: { todoId in
                    guard let todo = state.todo(withId: todoId),
                          let dueDate = ReviewFlowState.nextMondayUserDayStart(
                              now: Date(), calendar: Calendar.current
                          ) else { return }
                    do {
                        try store.updateFull(
                            todo.id,
                            update: TodoDetailUpdate(
                                title: todo.title,
                                detail: todo.detail,
                                category: todo.category,
                                priority: todo.priority,
                                dueDate: dueDate,
                                hasDueTime: false,
                                timeBucket: todo.timeBucket,
                                dueHint: todo.dueHint,
                                recurrenceRule: todo.recurrenceRule
                            ),
                            origin: .review
                        )
                        _ = state.scheduleFromInsight(todo)
                        HapticFeedback.light()
                    } catch {
                        presentError(error)
                    }
                },
                // 地板 A「拆小」深链:跳回第 2 步聚焦对应卡片并自动开拆小
                // sheet(复用既有链路,v4 实施注记)。
                onSplitTask: { todoId in
                    state.triageFocusID = todoId
                    state.triageAutoSplitID = todoId
                    withAnimation(WarmAnimation.springStandard) {
                        state.retreat(toTriage: true)
                    }
                }
            )
            // 深读(v5 T5):第 3 步呈现时拉——此刻引擎已跑完、decidedCount 已
            // 随划卡落定(事实不失真);不能挂在根视图 .task(与
            // loadInsightContext 并发启动时事实层恒空,深读永不触发)。
            // D4 无骨架屏,回来才整体出现;回跳重进由 hasAttemptedDeepRead 挡。
            .task { await loadDeepReadObservation() }
        case .commit:
            ReviewStepCommit(state: state)
        case .ledger:
            ReviewStepLedger(
                state: state,
                voiceInput: voiceInput,
                onError: { presentError($0) },
                ensureConsent: { await coordinator.ensureAIConsent() }
            )
        }
    }

    /// 步骤条:5 段胶囊,当前及已过的段填充主色。insights 被跳过时该段显示为
    /// 跳过态(v3 拍板 7:降级跳过与空结果跳过走同一视觉)。
    private var stepBar: some View {
        HStack(spacing: WarmSpacing.xxs) {
            ForEach(ReviewFlowState.Step.allCases, id: \.rawValue) { step in
                Capsule()
                    .fill(stepBarFill(step))
                    .frame(height: 4)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private func stepBarFill(_ step: ReviewFlowState.Step) -> Color {
        if step == .insights && state.skipsInsightsStep {
            return WarmTheme.divider.opacity(0.5)
        }
        return step.rawValue <= state.currentStep.rawValue
            ? WarmTheme.primary
            : WarmTheme.divider
    }

    // MARK: 底部主按钮

    /// 硬闸门的原因文案(实施审阅发现 4):按步骤选键,与
    /// `ReviewFlowState.canAdvanceCurrentStep` 的闸门一一对应——**给新步骤
    /// 加硬闸门时必须同步在此加分支**,否则闸门原因静默不显示(注释拦不住
    /// 人,分支才拦得住)。nil = 该步骤无硬闸门或闸门已放行,不渲染。
    private var gateHintText: String? {
        switch state.currentStep {
        case .commit:
            return state.canPassCommit ? nil : String(localized: "review.flow.commit.gate_hint")
        case .recap, .triage, .insights, .ledger:
            return nil
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: WarmSpacing.xs) {
            // 闸门原因常驻(v3 拍板 9,修发现 F):步骤内的 hint 在屏幕顶端,
            // 滚一屏就看不见,按钮禁用又无说明是「④ 屏像死路」的直接来源。
            // 流程级改法——任何步骤的硬闸门都必须在按钮旁说明原因,文案键
            // 按步骤选(见 `gateHintText`;Step.commit 是目前唯一有硬闸门的步骤)。
            if let gateHint = gateHintText {
                Text(gateHint)
                    .font(WarmFont.caption(12))
                    .foregroundColor(WarmTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Button {
                advanceFromCurrentStep()
            } label: {
                Text(bottomButtonTitle)
                    .font(WarmFont.headline(16))
                    .foregroundColor(bottomUsesSecondaryStyle ? WarmTheme.textPrimary : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .frame(height: WarmSize.touch)
                    .padding(.horizontal, WarmSpacing.lg)
                    .background(
                        Capsule()
                            .fill(bottomButtonFill)
                            .shadow(
                                color: bottomUsesSecondaryStyle ? WarmTheme.shadowLight : .clear,
                                radius: 6, x: 0, y: 3
                            )
                    )
                    .padding(.horizontal, WarmSpacing.lg)
            }
            .buttonStyle(.plain)
            .disabled(!state.canAdvanceCurrentStep)
            .accessibilityIdentifier("ReviewFlowPrimary")
        }
        .padding(.bottom, WarmSpacing.md)
    }

    private var bottomButtonTitle: String {
        switch state.currentStep {
        case .ledger: return String(localized: "review.flow.done")
        // v6 §2 第 2 步:卡堆未清空时主按钮换次级文案「剩下 N 张先留着,
        // 下一步」(N=卡堆剩余张数);点击行为不变(R5:随时可进下一步)。
        // 判定复用 `bottomUsesSecondaryStyle`——文案与样式必须同源,两处
        // 各写一份会漂移成「次级文案配珊瑚主色」。
        case .triage where bottomUsesSecondaryStyle:
            return String(localized: "review.flow.triage.next_leave_\(state.deck.count)")
        default: return String(localized: "review.flow.next")
        }
    }

    /// 仅第 2 步的两态:卡堆未清空 → 白底次级样式;清空后(及其他步骤)→
    /// 珊瑚色主按钮。
    private var bottomUsesSecondaryStyle: Bool {
        state.currentStep == .triage && !state.deck.isEmpty
    }

    private var bottomButtonFill: Color {
        if !state.canAdvanceCurrentStep {
            return WarmTheme.divider
        }
        return bottomUsesSecondaryStyle ? WarmTheme.cardBackground : WarmTheme.primary
    }

    private func advanceFromCurrentStep() {
        if state.currentStep == .ledger {
            finishSession()
            return
        }
        // 第 4 步过闸时落地置顶(拍板 6:独立标记,不动 sortOrder)。
        if state.currentStep == .commit {
            ReviewPinningStore.shared.setPinned(Set(state.commitSelection.map(\.id)))
        }
        withAnimation(WarmAnimation.springStandard) {
            state.advance()
        }
    }

    // MARK: 收尾落库(阶段 4)

    /// 第 5 步「完成」:组装 session 落库 + 用**全量**任务 id
    /// prune 置顶集合(`TodoIDListing`,不用窗口化 `store.todos`——窗口外的置顶
    /// id 会被误删)。prune 与落库都走 UserDefaults 同步写,失败显式记日志
    /// (error/warning)不阻塞收尾;流程内的 store 写失败另有 toast(见 presentError)。
    private func finishSession() {
        // 重入护栏:dismiss 动画窗口内的双击只允许跑一次(见属性注释)。
        guard !hasFinishedSession else { return }
        hasFinishedSession = true
        // v4 复核修订二轮 N2:收尾积压在 buildSession 内按 init 同口径
        // (`pendingOneOffCount`)从收尾时刻快照重数,容器只传 store.todos。
        // 它是窗口化工作集,但窗口含**全部 pending**,开放性一次性任务全在
        // 窗内,与 init 快照同一总体——划掉/拆小/推稍后的写库都已反映。此
        // 计数是地板 B 下期「账本差」的基线,必须与展示窗口(上次复盘完成
        // 时刻起)对齐,见 `ReviewLedger.finalBacklogCount` 注释。
        let session = state.buildSession(completedAt: Date(), finalTodos: store.todos)
        ReviewSessionStore.shared.append(session)
        // 复盘漏斗 A17(v5 T1/E8 口径):完成=finishSession。decidedCount 用
        // 账本同口径(排下周+今天就做+不做了+拆小,拍板 4);durationMS 从
        // 首次创建(@State 快照,不随重置)起算。参数只数字,无笔记文本。
        Telemetry.record(.reviewFlowFinished(
            decidedCount: state.decidedCount,
            durationMS: Int(Date().timeIntervalSince(startedAt) * 1000)
        ))
        Task { @MainActor in
            do {
                let allIDs = Set(try await store.allTodoIDs())
                ReviewPinningStore.shared.prune(existingIDs: allIDs)
            } catch {
                VoiceTodoLog.coordinator.error("review.flow.finish.prune_failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        Task { @MainActor in
            // E6(v5 三入口同 gate 的第三路):键盘/语音笔记发往代理前过同意。
            // gate 必须在 dismiss **之前**——同意卡唯一可靠的呈现路径是本
            // cover 常驻期间的镜像 sheet(实验证实);dismiss 动画进行中根层
            // 与镜像层都弹不出(UIKit 过渡死区),事后 binding 停在 true 也
            // 不重试,挂起的 continuation 会把重入护栏武装——后续所有 gate
            // (含首页录音)判 false 直到重启。拒绝则本期不做语义对照(笔记
            // 照存,下期退化纯文本,与离线失败同口径)。
            if noteAnalysisWillRun(session) {
                guard await coordinator.ensureAIConsent() else {
                    VoiceTodoLog.coordinator.info("review.note.analyze_skipped reason=ai_consent")
                    dismiss()
                    return
                }
            }
            dismiss()
            analyzeNoteTopicsInBackground(session: session)
        }
    }

    /// 收尾 gate 的前置判定:笔记语义对照是否会实际发起。提取器缺失 / 没写
    /// 笔记 / 洞察原料缺失(降级跳过)时本期不调用代理,也就不该弹同意卡——
    /// gate 只在「确有内容要发往代理」时出现(E6 按本次会话是否有内容发往
    /// 代理收口),与 `analyzeNoteTopicsInBackground` 的入参 guard 同条件。
    private func noteAnalysisWillRun(_ session: ReviewSession) -> Bool {
        noteAnalyzer != nil
            && (session.voiceNote ?? "").isEmpty == false
            && state.insightContextValue != nil
    }

    /// 收尾后的语义对照提取(2026-08-23 拍板,任务 #4):存完会话立刻异步做
    /// 一次 AI 分析(不计费),把「关注点 + 当期计数」按 id 回写进会话;下次
    /// 复盘纯本地拼对照。失败只记日志——对照是增强,离线/失败退化为纯文本
    /// 笔记(拍板口径);洞察原料缺失(降级跳过)时本期计数算不了,同样跳过。
    /// E6(v5)同意 gate 在调用方(`finishSession`)dismiss 前已过——本函数
    /// 只做网络调用,不再呈现任何 UI。
    private func analyzeNoteTopicsInBackground(session: ReviewSession) {
        guard let noteAnalyzer,
              let note = session.voiceNote,
              let context = state.insightContextValue else { return }
        let calendar = Calendar.current
        Task { @MainActor in
            do {
                let drafts = try await noteAnalyzer.analyzeNoteTopics(note: note, locale: .current)
                let topics = drafts.prefix(3).map { draft in
                    ReviewTopic(
                        text: draft.text,
                        category: draft.category,
                        timeBucket: draft.timeBucket,
                        periodCount: ReviewTopicMatching.periodCount(
                            category: draft.category,
                            timeBucket: draft.timeBucket,
                            in: context.completedEvents,
                            calendar: calendar
                        ) ?? 0
                    )
                }
                guard !topics.isEmpty else { return }
                ReviewSessionStore.shared.updateTopics(sessionID: session.id, topics: Array(topics))
            } catch {
                // 降级不弹错:笔记本体已存好,对照行下期自然不出现。
                VoiceTodoLog.coordinator.warning("review.flow.note_analyze.failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
    }
}

extension ReviewFlowState {
    /// 洞察卡「跳回第 2 步对应卡片」(§阶段 3:指出腐烂却不给处理入口是最糟的设计)。
    /// 集中在 State 上而不是直接改 currentStep,让导航规则单一来源。
    func retreat(toTriage: Bool) {
        guard toTriage else { return }
        currentStep = .triage
    }
}

// MARK: - 降级阶梯便捷取值

extension InsightEngine.Ladder {
    /// rottingOnly 档的 needMore(其他档 nil)。
    var rottingOnlyNeedMore: Int? {
        if case .rottingOnly(let needMore) = self { return needMore }
        return nil
    }
}
