import XCTest
import Foundation
#if canImport(VoiceTodoProtocols)
@testable import VoiceTodoProtocols
#else
@testable import VoiceTodo
#endif

/// `ReviewFlowState` 纯逻辑验收(阶段 3):
/// triage 输入过滤 / 步骤闸门(至少选 1 件,2026-08-22 放宽)/ 撤销栈(只覆盖划掉)/ 账本计数。
/// 见 docs/todo-review-flow-design.md「验证」与「阶段 3」。
///
/// fixture 注意:`todo(_:)` 每次调用生成新 UUID,决定必须作用于**同一实例**
/// (从 `state.deck` 取),否则 id 对不上。
@MainActor
final class ReviewFlowStateTests: XCTestCase {

    private func todo(
        _ title: String,
        isCompleted: Bool = false,
        abandoned: Bool = false,
        recurring: Bool = false,
        category: TodoCategory = .other,
        daysOld: Int = 0,
        dueDate: Date? = nil,
        extractionOutcome: ExtractionOutcome = .parsed
    ) -> TodoItemData {
        TodoItemData(
            title: title,
            dueDate: dueDate,
            recurrenceRule: recurring ? RecurrenceRule(frequency: .daily) : nil,
            category: category,
            isCompleted: isCompleted,
            createdAt: Calendar.current.date(byAdding: .day, value: -daysOld, to: Date())!,
            extractionOutcome: extractionOutcome,
            abandonedAt: abandoned ? Date() : nil
        )
    }

    // MARK: triage 输入过滤(拍板 4)

    func testTriageInputFiltersCompletedAbandonedAndRecurring() {
        let input = [
            todo("open one-shot"),               // ✓ 保留
            todo("done", isCompleted: true),      // ✗ 已完成
            todo("abandoned", abandoned: true),   // ✗ 已划掉
            todo("recurring", recurring: true),   // ✗ 规律任务(刷屏,拍板 4)
            todo("another open"),                 // ✓ 保留
        ]
        let result = ReviewFlowState.triageInput(from: input)
        XCTAssertEqual(result.map(\.title), ["open one-shot", "another open"])
    }

    /// 大任务和拿进今天的那一步只处理一个。
    func testTriageInputShowsOnlyOneOfParentAndItsStep() throws {
        var step = todo("step", dueDate: Date())
        var parent = todo("parent")
        step.parentTodoId = parent.id
        parent.stepPlanRaw = try LaterStepPlan(steps: [LaterStep(title: "step", taskID: step.id)]).encoded()
        XCTAssertEqual(ReviewFlowState.triageInput(from: [parent, step]).map(\.title), ["step"])
        step.dueDate = Calendar.current.date(byAdding: .day, value: -2, to: Date())
        XCTAssertEqual(ReviewFlowState.triageInput(from: [parent, step]).map(\.title), ["parent"])
    }

    // MARK: triage 输入过滤(v5.1 冷启动拍板:已排未来用户日不进决定人口)

    /// 已排到未来用户日(冷启动典型:刚排好明天)的不进决定人口——已排期
    /// =已有去向,复盘不再问;今天到点(哪怕 23:59)与无日期的照进。
    func testTriageInputExcludesFutureDatedTasks() {
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now)!
        let todayLate = cal.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!

        let input = [
            todo("no date"),                              // ✓ 无日期=漂着
            todo("due today late", dueDate: todayLate),   // ✓ 今天到点不算未来
            todo("overdue", daysOld: 3, dueDate: yesterday), // ✓ 过期
            todo("due tomorrow", dueDate: tomorrow),      // ✗ 已排未来(v5.1)
        ]
        let result = ReviewFlowState.triageInput(from: input, now: now)
        XCTAssertEqual(result.map(\.title), ["no date", "due today late", "overdue"])

        // 冷启动场景:全部已排未来 → 决定人口为空,第 2 步走既有空态。
        let coldStart = [todo("tomorrow a", dueDate: tomorrow), todo("tomorrow b", dueDate: tomorrow)]
        XCTAssertTrue(ReviewFlowState.triageInput(from: coldStart, now: now).isEmpty)

        // 谓词单点:用户日口径(startHour>0 时 0 点边界不漂)。
        XCTAssertFalse(TriageRanking.isFutureDated(dueDate: nil, now: now))
        XCTAssertFalse(TriageRanking.isFutureDated(dueDate: todayLate, now: now, calendar: cal))
        XCTAssertTrue(TriageRanking.isFutureDated(dueDate: tomorrow, now: now, calendar: cal))
    }

    /// v5.1 口径分家:`initialBacklogCount`(决定人口,② 屏 lede / noneDecided)
    /// 排除已排未来;`fullBacklogCount`(地板 B 账本差端点 / 落库 backlogCount)
    /// 全口径不排除——账本差两端(本期端点 vs 上期 finalBacklogCount)必须同
    /// 口径,否则已排未来会被跨期相减算成「清单在缩」的幻影(v5.1 审阅发现 1,
    /// 拍板:地板 A/B 总数与净变化维持全口径不动)。
    func testBacklogCountsSplitCalibers() {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date())!
        let state = ReviewFlowState(todos: [
            todo("漂着"),
            todo("已排明天", dueDate: tomorrow),
        ])
        XCTAssertEqual(state.initialBacklogCount, 1, "决定人口:已排未来不进")
        XCTAssertEqual(state.fullBacklogCount, 2, "全口径:地板 B 端点/落库口径含已排未来")
    }

    // MARK: 步骤闸门(2026-08-22 拍板放宽:至少选 1 件)

    func testCommitGateRequiresAtLeastOneSelection() {
        let state = ReviewFlowState(todos: (0..<5).map { todo("t\($0)") })
        // 没有任何决定时:候选池空 → 闸门放行(无从选起,见 State 注释)。
        XCTAssertTrue(state.canPassCommit)

        for item in state.deck { state.markScheduled(item) }
        // 候选池非空:0 件不过,1 件即过(不再强制选满 3)。
        XCTAssertFalse(state.canPassCommit)
        state.toggleCommitSelection(state.scheduled[0])
        XCTAssertTrue(state.canPassCommit)
        // 第 4 件:已达上限 3,不可再选。
        for item in state.scheduled.dropFirst() { state.toggleCommitSelection(item) }
        state.toggleCommitSelection(state.scheduled[3])
        XCTAssertEqual(state.commitSelection.count, 3)
        XCTAssertTrue(state.canPassCommit)
    }

    func testCommitGateWhenFewerThanThreeScheduled() {
        let state = ReviewFlowState(todos: [todo("a"), todo("b")])
        let items = state.deck
        state.markScheduled(items[0])
        state.markScheduled(items[1])
        XCTAssertFalse(state.canPassCommit)
        state.toggleCommitSelection(state.scheduled[0])
        XCTAssertTrue(state.canPassCommit)
    }

    func testToggleCommitSelectionDeselectsBeyondCap() {
        let state = ReviewFlowState(todos: (0..<4).map { todo("t\($0)") })
        for item in state.deck { state.markScheduled(item) }
        for item in state.scheduled.prefix(3) { state.toggleCommitSelection(item) }
        // 取消到 0 件 → 闸门重新关上。
        for item in state.scheduled.prefix(3) { state.toggleCommitSelection(item) }
        XCTAssertEqual(state.commitSelection.count, 0)
        XCTAssertFalse(state.canPassCommit)
    }

    // MARK: 撤销栈只覆盖划掉(拍板 7)

    func testUndoOnlyRestoresAbandoned() {
        // 2026-09-01 拍板 2 后 init 按停滞天数重排,固定顺序需错开 createdAt。
        let state = ReviewFlowState(todos: [
            todo("a", daysOld: 30),
            todo("b", daysOld: 20),
            todo("c", daysOld: 10),
        ])
        let a = state.deck[0], b = state.deck[1], c = state.deck[2]
        // 排进下周:不进撤销栈。
        state.markScheduled(a)
        // 今天就做:不进撤销栈。
        state.markToday(b)
        // 划掉:进撤销栈。
        state.markAbandoned(c)

        let restored = state.popAbandonForUndo()
        XCTAssertEqual(restored?.title, "c")
        // 划掉撤销后任务回卡堆最前,栈清空。
        XCTAssertEqual(state.deck.map(\.title), ["c"])
        XCTAssertNil(state.popAbandonForUndo())
        // 已处理集合里只剩 a / b(撤销只回滚 c)。
        XCTAssertEqual(state.abandonedStack.count, 0)
        XCTAssertEqual(state.processedIDs.count, 2)
    }

    func testSplitNotUndoable() {
        let state = ReviewFlowState(todos: [todo("big")])
        state.markSplit(state.deck[0])
        XCTAssertTrue(state.deck.isEmpty)
        XCTAssertNil(state.popAbandonForUndo())
    }

    // MARK: 步骤跳转(v4 拍板 5:整步跳过只保留给「零积压 + 零完成」;
    // <5 完成的 skipStep 档改为只出地板 A,不再整步跳)

    /// 零积压 + 零完成(真空态)→ 引擎前就整步跳过,advance/retreat 对称。
    func testAdvanceSkipsInsightsWhenZeroBacklogAndZeroCompletions() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        state.insightContextValue = InsightContext(
            from: Date(), to: Date(), now: Date(),
            completedEvents: [], openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        XCTAssertTrue(state.skipsInsights, "零积压 + 零完成 → 整步跳过")
        state.advance()
        XCTAssertEqual(state.currentStep, .commit)
        state.retreat()
        XCTAssertEqual(state.currentStep, .triage)
    }

    /// <5 条完成 + 有积压(v1 会整步跳,矩阵档 2):**不再整步跳**——
    /// 第 3 步只出地板 A,规则层照旧不跑(腐烂单条 21+ 也不触发)。
    /// 这是拍板 5 的核心:「洞察 = 完成记录的函数」假设被推翻。
    func testSkipStepWithBacklogShowsFloorAOnly() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let now = Date()
        let staleSince = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now
        let events = (0..<3).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events,
            openTasks: [InsightOpenTask(todoId: UUID(), createdAt: staleSince, dueDate: nil, title: "烂尾", category: .work)],
            dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        XCTAssertFalse(state.skipsInsights, "有积压 → skipStep 不再整步跳(拍板 5)")

        state.runInsightEngine()
        XCTAssertTrue(state.rankedResults.isEmpty, "规则层照旧不跑(腐烂照跑会非空)")
        XCTAssertTrue(state.shownInsights.isEmpty, "从未展示 → 冷却历史必须为空")
        XCTAssertTrue(state.buildSession(completedAt: now, finalTodos: []).shownInsights.isEmpty, "会话落库不带幽灵记录")
        XCTAssertNotNil(state.backlogAgeFact, "只出地板 A")
        XCTAssertEqual(state.backlogAgeFact?.oldCount, 1)
        XCTAssertFalse(state.skipsInsightsWhenEmpty, "地板 A 在——不跳")
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "第 3 步出现,只出地板 A")
    }

    func testAdvanceKeepsInsightsWhenEnoughCompletions() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let events = (0..<15).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: Date(), completedAt: Date(),
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: Date(), to: Date(), now: Date(),
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        XCTAssertFalse(state.skipsInsights)
        state.advance()
        XCTAssertEqual(state.currentStep, .insights)
    }

    // MARK: 空洞察整步跳过(v4 拍板 5 连带:判定 = 「地板层与规则层是否
    // 都空」,整体取代 2026-09-07 拍板①的三块判定——占位行/最小事实行
    // 降级为地板块下方的脚注,退出判据)

    /// 15 条完成(进 .full 档)、救火占比落中间带(1/3)、零积压:四条规则
    /// 一条卡都不出,但 03 中间地带降级成**一行事实**(v4 拍板 3)——规则层
    /// 非空 → **不跳整步**。v3 时代该夹具靠占位行撑屏(退出判据)、批 2
    /// 一度整步跳过,批 3 后由事实行接住(断言随拍板 3 翻转)。
    func testEmptyRulesWithZeroBacklogKeepsStepViaReactiveFact() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let now = Date()
        let threeDaysAgo = Calendar.current.date(byAdding: .day, value: -3, to: now) ?? now
        let events = (0..<15).map { index in
            InsightCompletedEvent(
                todoId: UUID(),
                createdAt: index < 5 ? now : threeDaysAgo,
                completedAt: now,
                category: .other, priority: .normal, hasDueTime: false, dueDate: nil
            )
        }
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        state.runInsightEngine()
        XCTAssertFalse(state.skipsInsights, "15 条完成,非零完成不整步降级")
        XCTAssertTrue(state.rankedResults.isEmpty, "四条规则零卡(1/3 落中间带、无高优、无钟点)")
        // v5 D5:01 占位(高优组缺口)被隐藏——规则层已有事实行,再冒「样本不足」
        // 自相矛盾;数据仍收集,展示层为空。
        XCTAssertTrue(state.insightPlaceholders.isEmpty, "D5:规则层非空 → 占位行隐藏")
        // v5 3-lite:05 峰值事实行(无钟点高优→峰值腿)+ 03 中间地带事实,共两行。
        XCTAssertEqual(state.insightFactLines.count, 2, "03 中间 + 05 峰值(v5 全档事实)")
        XCTAssertEqual(Set(state.insightFactLines.map(\.id)), [.reactiveVsPlanned, .energyWindow])
        XCTAssertNil(state.backlogAgeFact, "零积压 → 地板 A 空")
        XCTAssertNil(state.backlogCategoryFact, "零积压 → 地板 C 空")
        XCTAssertFalse(state.skipsInsightsWhenEmpty, "规则层有事实行——不跳(拍板 3)")
        // 拍板 6:事实行不进冷却历史——shownInsights 必须为空。
        XCTAssertTrue(state.shownInsights.isEmpty, "事实行不记 shownInsights(拍板 6)")
        XCTAssertTrue(state.buildSession(completedAt: now, finalTodos: []).shownInsights.isEmpty)
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "第 3 步由事实行撑住")
        state.retreat()
        XCTAssertEqual(state.currentStep, .triage, "反向对称")
    }

    /// 同上一夹具但**有积压**(规则全 hidden):地板 A 在 → 不跳,占位行
    /// 作地板块下方的脚注出现(矩阵档 3 的判定面)。
    func testEmptyRulesWithBacklogKeepsStepViaFloor() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let now = Date()
        let threeDaysAgo = Calendar.current.date(byAdding: .day, value: -3, to: now) ?? now
        let events = (0..<15).map { index in
            InsightCompletedEvent(
                todoId: UUID(),
                createdAt: index < 5 ? now : threeDaysAgo,
                completedAt: now,
                category: .other, priority: .normal, hasDueTime: false, dueDate: nil
            )
        }
        let open = (1...5).map { age in InsightOpenTask(
            todoId: UUID(),
            createdAt: Calendar.current.date(byAdding: .day, value: -age, to: now)!,
            dueDate: nil,
            title: "t\(age)",
            category: .life
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: open, dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        state.runInsightEngine()
        XCTAssertTrue(state.rankedResults.isEmpty, "规则全 hidden(救火 1/3 落中间带)")
        XCTAssertNotNil(state.backlogAgeFact, "有积压 → 地板 A 在")
        XCTAssertFalse(state.skipsInsightsWhenEmpty, "地板非空——不跳,占位行作脚注")
        state.advance()
        XCTAssertEqual(state.currentStep, .insights)
    }

    /// .full 档零积压(批 3 后的语义):n ≥ 15 时 03 **永远有话可说**——
    /// ratio 落两端出卡、落中间带出一行事实(拍板 3),第 3 步不再可能
    /// 「.full 档 + 零积压 + 整步跳过」。本夹具(高优/普通中位 3 vs 2 →
    /// effort hidden;救火 1/3 → 事实行;无钟点 → energy hidden)四卡全空,
    /// 由事实行撑住第 3 步;「地板空 + 规则空才跳」的可跳路径只剩
    /// skipStep/rottingOnly 档零积压(见上方两例)与零积压零完成。
    func testFullLadderZeroBacklogNeverSkips() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let now = Date()
        let cal = Calendar.current
        let threeDaysAgo = cal.date(byAdding: .day, value: -3, to: now) ?? now
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: now) ?? now
        // 高优 3 条(跨度 3,中位 3)——注意 hasDueTime 全 false,energy 不触发。
        var events = (0..<3).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: threeDaysAgo, completedAt: now,
            category: .other, priority: .high, hasDueTime: false, dueDate: nil
        )}
        // 普通 12 条:5 条当天记当天完(救火,跨度 0)+ 7 条跨度 2(中位 2;
        // 5 个 0 与 7 个 2 排序后中间两位都是 2)。
        events += (0..<5).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        events += (0..<7).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: twoDaysAgo, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        state.runInsightEngine()
        XCTAssertFalse(state.skipsInsights, "15 条完成,非零完成不整步降级")
        XCTAssertTrue(state.rankedResults.isEmpty, "四条规则全 hidden(零卡)")
        XCTAssertTrue(state.insightPlaceholders.isEmpty, "两组各 ≥3,effort 无占位")
        XCTAssertNil(state.ladderNeedMore, ".full 档无阶梯提示")
        // v5 3-lite:01 中间地带(高优 3 天 vs 其他 2 天)+ 05 峰值 + 03 中间,三行。
        XCTAssertEqual(state.insightFactLines.count, 3, "01 中间 + 05 峰值 + 03 中间(v5 全档事实)")
        XCTAssertEqual(Set(state.insightFactLines.map(\.id)),
                       [.effortOrdering, .energyWindow, .reactiveVsPlanned])
        XCTAssertFalse(state.skipsInsightsWhenEmpty, ".full 档零积压由 03 事实行撑住(批 3 语义)")
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "第 3 步由事实行撑住")
    }

    /// 5–14 档 + 零积压(v5 3-lite 改口径):05 峰值事实行全档在场——该态
    /// 规则层不再为空,第 3 步由事实行撑住,不再整步跳过(推翻拍板 5 时代的
    /// 「空地板+空规则→跳」;零积压+零完成的真空态仍被 skipsInsights 拦)。
    /// ladderNeedMore 仍算出(作脚注)。
    func testRottingOnlyLadderNoBacklogKeepsStepViaEnergyFact() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let events = (0..<8).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: Date(), completedAt: Date(),
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: Date(), to: Date(), now: Date(),
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        state.runInsightEngine()
        XCTAssertFalse(state.skipsInsights, "8 条完成(非零)→ 不整步降级")
        XCTAssertTrue(state.rankedResults.isEmpty, "腐烂不触发(无未完成任务)")
        XCTAssertTrue(state.insightPlaceholders.isEmpty, "占位行兜底只在规则层整空——此处 05 事实在场")
        XCTAssertEqual(state.ladderNeedMore, 7, "15 − 8 = 7(数据仍算,作脚注)")
        XCTAssertNil(state.backlogAgeFact, "零积压 → 地板空")
        // v5:05 峰值事实行(n=8 ≥3)在场 → 规则层非空 → 不跳
        XCTAssertFalse(state.skipsInsightsWhenEmpty, "05 事实行撑住第 3 步(v5)")
        XCTAssertEqual(state.insightFactLines.first?.id, .energyWindow)
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "第 3 步由 05 事实行撑住(v5)")
    }

    /// 引擎有结果 → 第 3 步照常出现(15 条全部「记下当天做完」→ 救火占比
    /// 100% ≥ 50%,reactive 触发)。
    func testNonEmptyInsightResultsKeepInsightsStep() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let events = (0..<15).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: Date(), completedAt: Date(),
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: Date(), to: Date(), now: Date(),
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.configureInsightsLadder()
        state.runInsightEngine()
        XCTAssertFalse(state.skipsInsightsWhenEmpty)
        XCTAssertFalse(state.rankedResults.isEmpty)
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "有洞察正常停第 3 步")
    }

    // MARK: 账本计数

    func testLedgerCounts() {
        let state = ReviewFlowState(todos: (0..<6).map { todo("t\($0)") })
        // 先快照再逐个决定:markXxx 会从 deck 移除条目,索引会漂移。
        let items = state.deck
        state.markScheduled(items[0])
        state.markScheduled(items[1])
        state.markToday(items[2])
        state.markAbandoned(items[3])
        state.markSplit(items[4])
        state.toggleCommitSelection(state.scheduled[0])
        state.toggleCommitSelection(state.scheduled[1])

        let ledger = state.ledger
        XCTAssertEqual(ledger.inputCount, 6)
        XCTAssertEqual(ledger.remainingCount, 1)
        XCTAssertEqual(ledger.scheduledCount, 2)
        XCTAssertEqual(ledger.todayCount, 1)
        XCTAssertEqual(ledger.abandonedCount, 1)
        XCTAssertEqual(ledger.splitCount, 1)
        XCTAssertEqual(ledger.pinnedCount, 2)
    }

    // MARK: 深链聚焦

    func testBringToFrontOfDeck() {
        // 2026-09-01 拍板 2 后 init 会按停滞天数重排,同日创建的条目退化为
        // id 决胜——测试要固定顺序必须错开 createdAt(a 最久 → 排最前)。
        let state = ReviewFlowState(todos: [
            todo("a", daysOld: 30),
            todo("b", daysOld: 20),
            todo("c", daysOld: 10),
        ])
        XCTAssertEqual(state.deck.map(\.title), ["a", "b", "c"])
        state.bringToFrontOfDeck(state.deck[2].id)
        XCTAssertEqual(state.deck.map(\.title), ["c", "a", "b"])
        // 不在卡堆的 id:无操作。
        state.bringToFrontOfDeck(UUID())
        XCTAssertEqual(state.deck.map(\.title), ["c", "a", "b"])
    }
}

// MARK: - 阶段 4 · 会话组装 / 跨期对照数据源

extension ReviewFlowStateTests {

    private func reviewSession(
        completedAt: Date,
        voiceNote: String? = nil
    ) -> ReviewSession {
        ReviewSession(
            completedAt: completedAt,
            periodStart: completedAt,
            periodEnd: completedAt,
            voiceNote: voiceNote,
            ledger: ReviewLedger(
                inputCount: 1, remainingCount: 0, scheduledCount: 1, todayCount: 0,
                abandonedCount: 0, splitCount: 0, pinnedCount: 0
            ),
            shownInsights: []
        )
    }

    func testLastVoiceNoteFromMostRecentSession() {
        var state = ReviewFlowState(todos: [], previousSessions: [
            reviewSession(completedAt: Date(timeIntervalSinceNow: -86_400), voiceNote: "旧的"),
            reviewSession(completedAt: Date(), voiceNote: "  想把晚上留给八字 App  "),
        ])
        XCTAssertEqual(state.lastVoiceNote, "想把晚上留给八字 App")

        state = ReviewFlowState(todos: [], previousSessions: [
            reviewSession(completedAt: Date(), voiceNote: "   "),
        ])
        XCTAssertNil(state.lastVoiceNote, "空白回答视同没有")
    }

    /// `ReviewNotesEntry.make`(2026-08-23 拍板「全量可见」):空白过滤 / 新→旧 /
    /// 处理数取 ledger.inputCount。与 `lastVoiceNote` 同口径但不过滤条数。
    func testReviewNotesEntryMakeFiltersBlanksAndSortsNewestFirst() {
        let old = reviewSession(completedAt: Date(timeIntervalSinceNow: -7 * 86_400), voiceNote: "上周的话")
        let blank = reviewSession(completedAt: Date(timeIntervalSinceNow: -86_400), voiceNote: "  \n ")
        let newest = ReviewSession(
            completedAt: Date(),
            periodStart: Date(),
            periodEnd: Date(),
            voiceNote: "  这周想把上午留给重要的事  ",
            ledger: ReviewLedger(
                inputCount: 5, remainingCount: 0, scheduledCount: 1, todayCount: 0,
                abandonedCount: 0, splitCount: 0, pinnedCount: 0
            ),
            shownInsights: []
        )

        let entries = ReviewNotesEntry.make(from: [old, blank, newest])

        XCTAssertEqual(entries.map(\.id), [newest.id, old.id], "空白视同没有,其余新→旧")
        XCTAssertEqual(entries.map(\.note), ["这周想把上午留给重要的事", "上周的话"])
        XCTAssertEqual(entries.map(\.handledCount), [5, 1])
        XCTAssertTrue(ReviewNotesEntry.make(from: []).isEmpty)
    }

    /// `ReviewNotesEntry.make` 透传 AI 草稿标记(v6 §3.2):true 的条目带
    /// chip;nil(旧 payload)按 false——展示端单一口径「有标记才挂 chip」。
    /// 夹具日期拉开一天,避开同刻 tie-break 的 id 定序(排序是新→旧)。
    func testReviewNotesEntryMakeCarriesAIDraftFlag() {
        func flaggedSession(_ note: String, flag: Bool?, daysAgo: Int) -> ReviewSession {
            ReviewSession(
                completedAt: Date(timeIntervalSinceNow: -Double(daysAgo) * 86_400),
                periodStart: Date(),
                periodEnd: Date(),
                voiceNote: note,
                voiceNoteIsUneditedAIDraft: flag,
                ledger: ReviewLedger(
                    inputCount: 1, remainingCount: 0, scheduledCount: 1, todayCount: 0,
                    abandonedCount: 0, splitCount: 0, pinnedCount: 0
                ),
                shownInsights: []
            )
        }
        let entries = ReviewNotesEntry.make(from: [
            flaggedSession("旧会话", flag: nil, daysAgo: 2),
            flaggedSession("用户写的", flag: false, daysAgo: 1),
            flaggedSession("草稿原样", flag: true, daysAgo: 0),
        ])
        XCTAssertEqual(entries.map(\.note), ["草稿原样", "用户写的", "旧会话"], "新→旧")
        XCTAssertEqual(entries.map(\.isUneditedAIDraft), [true, false, false], "nil(旧 payload)按用户写的处理")
    }

    /// buildSession 的 AI 草稿三态(v6 §3.2):原样草稿 true / 改过 false /
    /// 空 nil。比对口径 = trim 后完全相同。
    func testBuildSessionFlagsUneditedAIDraft() {
        let draft = DeepReadObservationData(observation: "obs", draft: "  工作占了 12 件,下周先放下 ")

        // 没写笔记 → nil。
        let empty = ReviewFlowState(todos: [])
        XCTAssertNil(empty.buildSession(completedAt: Date(), finalTodos: []).voiceNoteIsUneditedAIDraft)

        // 预填原样保存(空白差异不算改动,trim 后相同)→ true。
        let kept = ReviewFlowState(todos: [])
        kept.recordDeepReadResult(draft)
        kept.voiceAnswerText = " 工作占了 12 件,下周先放下 \n"
        XCTAssertTrue(kept.buildSession(completedAt: Date(), finalTodos: []).voiceNoteIsUneditedAIDraft!)

        // 用户改过 → false。
        let edited = ReviewFlowState(todos: [])
        edited.recordDeepReadResult(draft)
        edited.voiceAnswerText = "工作占了 12 件,下周想先放下别的"
        XCTAssertEqual(edited.buildSession(completedAt: Date(), finalTodos: []).voiceNoteIsUneditedAIDraft, false)

        // 没有深读草稿(降级)但写了笔记 → false(用户写的)。
        let noDraft = ReviewFlowState(todos: [])
        noDraft.voiceAnswerText = "全是自己写的"
        XCTAssertEqual(noDraft.buildSession(completedAt: Date(), finalTodos: []).voiceNoteIsUneditedAIDraft, false)
    }

    func testBuildSessionMapsLedgerNoteAndInsights() {
        let now = Date()
        let state = ReviewFlowState(todos: [])
        let a = TodoItemData(title: "a")
        let b = TodoItemData(title: "b")
        let c = TodoItemData(title: "c")
        state.markScheduled(a)
        state.markToday(b)
        state.markAbandoned(c)
        state.toggleCommitSelection(a)
        state.recordShownInsight(InsightResult(
            id: .rotting, strength: .high, tone: .observation, headline: "h", body: "b",
            viz: .rotting(items: []), sampleNote: "n",
            score: 0.7, effectSize: 0.42, sampleCount: 30
        ))
        state.recordPeriod(start: now.addingTimeInterval(-86_400), end: now)
        state.voiceAnswerText = "  这周想把上午留给重要的事  "

        let session = state.buildSession(completedAt: now, finalTodos: [])

        XCTAssertEqual(session.voiceNote, "这周想把上午留给重要的事")
        XCTAssertEqual(session.shownInsights, [InsightSnapshot(id: .rotting, effectSize: 0.42, strength: .high)])
        // backlogCount = initialBacklogCount init 快照(v4 批 4;本夹具 todos 为空 → 0)。
        // finalBacklogCount = 收尾快照重数(空快照 → 0);−1 哨兵只来自旧 payload 解码。
        XCTAssertEqual(session.ledger, ReviewLedger(
            inputCount: 3, backlogCount: 0, finalBacklogCount: 0, remainingCount: 0, scheduledCount: 1, todayCount: 1,
            abandonedCount: 1, splitCount: 0, pinnedCount: 1
        ))
        XCTAssertEqual(session.periodStart, now.addingTimeInterval(-86_400))
        XCTAssertEqual(session.periodEnd, now)
    }

    func testRecordShownInsightUpsertsOnRetry() {
        let state = ReviewFlowState(todos: [])
        func result(effectSize: Double) -> InsightResult {
            InsightResult(id: .rotting, strength: .medium, tone: .observation, headline: "h",
                          body: "b", viz: .rotting(items: []), sampleNote: "n",
                          score: 0.5, effectSize: effectSize, sampleCount: 20)
        }
        state.recordShownInsight(result(effectSize: 0.4))
        state.recordShownInsight(result(effectSize: 0.6))

        XCTAssertEqual(state.shownInsights.count, 1)
        XCTAssertEqual(state.shownInsights.first?.effectSize, 0.6)
    }
}

// MARK: - 上次定的重点 / 领域提示(2026-08-25 轻修)

extension ReviewFlowStateTests {

    // MARK: 上次定的重点结局

    func testLastPinnedOutcomeNilWhenNoPins() {
        let state = ReviewFlowState(todos: [todo("a")])
        XCTAssertNil(state.lastPinnedOutcome, "上次没置顶过 → 结局行隐藏")
        XCTAssertTrue(state.lastPinnedIDs.isEmpty)
    }

    func testLastPinnedOutcomeCountsFromRawSnapshotNotDeck() {
        let done = todo("done", isCompleted: true)
        let open = todo("open")
        let recurringOpen = todo("recurring", recurring: true)
        let state = ReviewFlowState(
            todos: [done, open, recurringOpen],
            lastPinnedIDs: [done.id, open.id, recurringOpen.id]
        )
        // 完成的 done 不在 deck 里,但照样数得出来——计数基于原始快照而非 deck。
        // (生产中置顶池只可能含一次性任务:commit 候选 = scheduled,全部来自卡堆;
        // recurringOpen 进 pending 只是夹具造出来的边界,口径仍是纯 isCompleted 切分。)
        XCTAssertEqual(state.lastPinnedOutcome, .init(completed: 1, pending: 2))
    }

    func testLastPinnedOutcomeIgnoresDeletedIDs() {
        let open = todo("open")
        let deletedID = UUID()
        let state = ReviewFlowState(todos: [open], lastPinnedIDs: [open.id, deletedID])
        // 已删除的 id 两边都不计,数字与当前库对得上。
        XCTAssertEqual(state.lastPinnedOutcome, .init(completed: 0, pending: 1))
    }

    func testLastPinnedOutcomeNilWhenAllDeleted() {
        let state = ReviewFlowState(todos: [todo("other")], lastPinnedIDs: [UUID()])
        // 上次定的重点全删了 → 0/0 是误导噪音(读起来像一件没动),结局行隐藏。
        XCTAssertNil(state.lastPinnedOutcome)
    }

    /// v6 逐条列表快照:与结局计数同口径(已删除不列);排序 = 已完成在前
    /// (A2 原型示例序),组内保持快照序。
    func testLastPinnedTasksSnapshotAndOrdering() {
        let openFirst = todo("还开着的 A")
        let done = todo("做完的", isCompleted: true)
        let openSecond = todo("还开着的 B")
        let deletedID = UUID()
        let state = ReviewFlowState(
            todos: [openFirst, done, openSecond],
            lastPinnedIDs: [openFirst.id, done.id, openSecond.id, deletedID]
        )

        XCTAssertEqual(
            state.lastPinnedTasks.map(\.title),
            ["做完的", "还开着的 A", "还开着的 B"],
            "已完成在前,组内保持快照序;已删除的置顶 id 不列(与计数同口径)"
        )
        XCTAssertEqual(state.lastPinnedTasks.map(\.isCompleted), [true, false, false])
        XCTAssertEqual(state.lastPinnedTasks.count, state.lastPinnedOutcome!.completed + state.lastPinnedOutcome!.pending)
    }

    // MARK: 领域提示(v4 批 3 改口:问积压最集中的领域,与地板 C 同口径;
    // 2026-08-25 的历史会话数轮换退役)

    /// focus = 未完成一次性任务里条数最多的分类;已完成/已划掉/规律任务
    /// 不进统计(triageInput 口径,与地板 C 同源)。
    func testAskDomainHintPicksMostConcentratedBacklog() {
        let todos = [
            todo("w1", category: .work),
            todo("w2", category: .work),
            todo("l1", category: .life),
            todo("done", isCompleted: true, category: .life),
            todo("gone", abandoned: true, category: .life),
            todo("recurring", recurring: true, category: .life),
        ]
        XCTAssertEqual(ReviewFlowState.askDomainHintCategory(todos: todos), .work,
                       "work 2 条在积压,life 的 3 条已完成/划掉/规律——不算")
        XCTAssertNil(ReviewFlowState.askDomainHintCategory(todos: []),
                     "空快照无分类可问 → 提示行隐藏")
    }

    /// 积压不变则连续几期问同一领域——**有意的**(问题还在,plan-do-review
    /// 闭环),取代轮换后「上次问过就换一个」的行为随本测试固化。
    func testAskDomainHintSticksWhileBacklogUnchanged() {
        let todos = [todo("w1", category: .work), todo("l1", category: .life)]
        let first = ReviewFlowState(todos: todos)
        let second = ReviewFlowState(
            todos: todos,
            previousSessions: [reviewSession(completedAt: Date())]
        )
        XCTAssertEqual(first.askDomainHintCategory, .work)
        XCTAssertEqual(second.askDomainHintCategory, .work, "不随会话数轮换")
    }

    /// v3 拍板 11 保留:`.other` 排除——兜底分类(AI 解析失败的落点),
    /// 「其他方面怎么样」不是问题;快照全为 `.other` → nil(提示行隐藏)。
    /// 批 3 加码:`.other` 条数再多也不抢焦点(与地板 C 同排除口径)。
    func testAskDomainHintExcludesOtherBucket() {
        let onlyOther = [todo("x", category: .other), todo("y", category: .other)]
        XCTAssertNil(ReviewFlowState.askDomainHintCategory(todos: onlyOther),
                     "只有兜底分类 → 无可问,提示行隐藏")

        let mixed = [todo("w", category: .work), todo("o1", category: .other), todo("o2", category: .other)]
        XCTAssertEqual(
            ReviewFlowState.askDomainHintCategory(todos: mixed),
            .work,
            ".other 条数再多也不当提问对象"
        )
    }
}

// MARK: - v2 · 排序截断 + 批量出口(2026-09-01 拍板 1/2/3,docs/todo-review-flow-v2.md)

extension ReviewFlowStateTests {

    /// 35 条积压:卡堆只取前 8,尾部 27;最该决定的(停滞最久)在卡堆最前。
    func testInitTruncatesDeckAndRanksByStagnation() {
        // t34 最久(35 天)、t0 最新(1 天):daysOld = index + 1。
        let todos = (0..<35).map { index in
            todo("t\(index)", daysOld: index + 1)
        }
        let state = ReviewFlowState(todos: todos)

        XCTAssertEqual(state.deck.count, TriageRanking.deckSize)
        XCTAssertEqual(state.tail.count, 35 - TriageRanking.deckSize)
        XCTAssertEqual(state.deck.first?.title, "t34", "停滞最久的排最前")
        XCTAssertEqual(state.tail.first?.title, "t26", "第 9 名起进尾部")
    }

    /// 不足 8 条:全部进卡堆,尾部空(批量出口整块不出)。
    func testInitKeepsSmallBacklogEntirelyInDeck() {
        let state = ReviewFlowState(todos: (0..<5).map { todo("t\($0)", daysOld: $0 + 1) })
        XCTAssertEqual(state.deck.count, 5)
        XCTAssertTrue(state.tail.isEmpty)
        XCTAssertTrue(state.somedayBatchCandidates.isEmpty)
        XCTAssertEqual(state.untouchedTailCount, 0)
    }

    /// insightContext 到位后重排:尾部高推迟条目顶进卡堆,原卡堆末位换到尾部
    /// (拍板 2 的时序要求——冷启动那帧排序是错的,必须重排)。
    func testRankDeckPromotesDeferredTailItem() {
        // 9 条:t8 最久(9 天)→ 卡堆,t0 最新(1 天)→ 尾部。
        let todos = (0..<9).map { index in todo("t\(index)", daysOld: index + 1) }
        let state = ReviewFlowState(todos: todos)
        XCTAssertEqual(state.tail.map(\.title), ["t0"])

        state.rankDeck(deferCounts: [state.tail[0].id: 5], now: Date())

        XCTAssertEqual(state.deck.first?.title, "t0", "推迟 5 次的尾部条目顶到最前")
        XCTAssertEqual(state.deck.count, TriageRanking.deckSize)
        XCTAssertEqual(state.tail.count, 1, "原卡堆末位换到尾部")

        // 已处理的条目不在 deck/tail,重排不回流——哪怕给它最高的推迟次数。
        let processed = state.deck[1]
        state.markScheduled(processed)
        state.rankDeck(deferCounts: [processed.id: 99], now: Date())
        XCTAssertFalse(state.deck.contains { $0.id == processed.id })
        XCTAssertFalse(state.tail.contains { $0.id == processed.id })
        XCTAssertEqual(state.processedIDs.count, 1)
    }

    /// 批量候选门槛:停滞 ≥ 21 用户天(v5 拍板 3,supersede 30 天)**且** AI 识别成功(.parsed)。
    /// `.rawFallback` 清了三字段也只落「没能识别」,不进候选。
    /// 批量候选只看尾部(排序后第 9 名起),不满 8 条没有尾部也就没有候选。
    func testSomedayBatchCandidatesFilter() {
        // 8 条「更久」的占位把目标条目挤进尾部。
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let full = ReviewFlowState(todos: fillers + [
            todo("古董-parsed", daysOld: 40),
            todo("古董-rawFallback", daysOld: 40, extractionOutcome: .rawFallback),
            todo("古董-unparsed", daysOld: 40, extractionOutcome: .unparsed),
            todo("新-10天", daysOld: 10),
        ])

        XCTAssertEqual(full.somedayBatchCandidates.map(\.title), ["古董-parsed"])
        XCTAssertEqual(full.untouchedTailCount, 3, "rawFallback/unparsed 与 10 天的都原样留着")
    }

    /// 执行 → 整批撤销 的状态闭环:快照、计数、尾部进出;不进 processedIDs /
    /// abandonedStack(推后不是决定,也不是划掉)。
    func testSomedayBatchExecuteUndoRoundtrip() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let oldies = (0..<3).map { todo("old\($0)", daysOld: 40 + $0) }
        let state = ReviewFlowState(todos: fillers + oldies + [todo("新", daysOld: 5)])
        let batchIDs = Set(oldies.map(\.id))

        state.markSomedayBatchExecuted(batch: state.somedayBatchCandidates)
        XCTAssertEqual(state.somedayCount, 3)
        XCTAssertEqual(state.somedayUndoSnapshot?.count, 3)
        XCTAssertTrue(state.somedayBatchCandidates.isEmpty, "尾部已清,出口行消失")
        XCTAssertEqual(state.untouchedTailCount, 1, "不满 30 天的说明行还在")
        XCTAssertTrue(state.processedIDs.isEmpty)
        XCTAssertTrue(state.abandonedStack.isEmpty)
        XCTAssertEqual(state.ledger.somedayCount, 3)

        state.undoSomedayBatch()
        XCTAssertEqual(state.somedayCount, 0)
        XCTAssertNil(state.somedayUndoSnapshot)
        XCTAssertEqual(Set(state.somedayBatchCandidates.map(\.id)), batchIDs, "原字段条目回尾部")
        state.undoSomedayBatch() // 重复撤销:无操作
        XCTAssertEqual(state.somedayCount, 0)
    }

    /// 部分成功补偿的 state 契约(2026-09-03 审阅修正:视图层批量写库中途
    /// 失败时只对成功子集调用):快照 = 实际写入的子集(可整批撤销),未写入
    /// 的留在尾部仍是候选(出口行可重推,重推幂等)。
    func testSomedayBatchExecuteWithPartialBatch() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let oldies = (0..<3).map { todo("old\($0)", daysOld: 40 + $0) }
        let state = ReviewFlowState(todos: fillers + oldies + [todo("新", daysOld: 5)])
        let succeeded = [oldies[0], oldies[1]] // 第 3 条写库失败

        state.markSomedayBatchExecuted(batch: succeeded)
        XCTAssertEqual(state.somedayCount, 2)
        XCTAssertEqual(state.somedayUndoSnapshot?.count, 2)
        XCTAssertEqual(state.somedayBatchCandidates.map(\.title), ["old2"], "未写入的仍是候选,出口行可重推")
        XCTAssertEqual(state.untouchedTailCount, 1)

        state.undoSomedayBatch()
        XCTAssertEqual(state.somedayCount, 0)
        XCTAssertNil(state.somedayUndoSnapshot)
        XCTAssertEqual(Set(state.somedayBatchCandidates.map(\.title)), ["old0", "old1", "old2"], "撤销只回滚成功子集")
    }

    /// buildSession 把 somedayCount 写进持久化账本。
    func testBuildSessionCarriesSomedayCount() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let state = ReviewFlowState(todos: fillers + [todo("old", daysOld: 40)])
        state.markSomedayBatchExecuted(batch: state.somedayBatchCandidates)

        let session = state.buildSession(completedAt: Date(), finalTodos: [])
        XCTAssertEqual(session.ledger.somedayCount, 1)
    }

    /// 「决定了 N 件」= 逐张决定四去向之和;批量推后不算,划掉撤销会回退(拍板 4)。
    /// 全零时 ⑤ 屏主卡走 v3「原样留着」文案(decidedCount == 0 是它的前提)。
    func testDecidedCountExcludesSomedayAndRespectsUndo() {
        let state = ReviewFlowState(todos: [
            todo("a", daysOld: 30), todo("b", daysOld: 20),
            todo("c", daysOld: 10), todo("d", daysOld: 5),
        ])
        XCTAssertEqual(state.decidedCount, 0, "全零——⑤ 屏主卡走「原样留着」文案(v3 拍板 10)")

        let items = state.deck
        state.markScheduled(items[0])
        state.markToday(items[1])
        state.markAbandoned(items[2])
        XCTAssertEqual(state.decidedCount, 3)

        // 划掉撤销:决定数回退(撤销栈是净额)。
        _ = state.popAbandonForUndo()
        XCTAssertEqual(state.decidedCount, 2)

        // 批量推后不进决定数。
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let batchState = ReviewFlowState(todos: fillers + (0..<3).map { todo("old\($0)", daysOld: 40 + $0) })
        batchState.markSomedayBatchExecuted(batch: batchState.somedayBatchCandidates)
        XCTAssertEqual(batchState.decidedCount, 0)
        XCTAssertEqual(batchState.ledger.somedayCount, 3)
    }

    /// initialBacklogCount(v3 ②/⑤):init 一次算好的快照——逐张决定(deck 缩、
    /// processedIDs 涨)与批量推「稍后」(tail 缩水)都不改变它;它存在的理由
    /// 就是防「渲染期动态求值导致同屏跳数」。与 ① 屏实时 @Query 的有意分叉
    /// 见 `ReviewFlowState.initialBacklogCount` 注释。
    func testInitialBacklogCountIsInitSnapshot() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let olds = (0..<3).map { todo("old\($0)", daysOld: 40 + $0) }
        let state = ReviewFlowState(todos: fillers + olds)
        XCTAssertEqual(state.initialBacklogCount, 11, "排序前 triageInput 总数(deck 8 + tail 3)")

        if let top = state.deck.first {
            state.markAbandoned(top)
        }
        state.markSomedayBatchExecuted(batch: state.somedayBatchCandidates)
        XCTAssertEqual(state.initialBacklogCount, 11, "处理后快照恒定——deck/tail/ledger 怎么动都不影响")
    }

    /// ⑤ 屏主卡四态(v3 拍板 10,docs v3 验证章「ReviewStepLedger 三态」):
    /// 全零 + 有积压 → noneDecided(「这次一件都没决定,N 件原样留着」——
    /// 名叫 Ledger 的屏上不能没有账本);全零 + 零积压 → omitted(N==0 边界,
    /// 审阅修订一:「0 件原样留着」是噪音);有决定 → decided;零决定 +
    /// 批量 → batchOnly。视图只按态渲染,别在视图里重写条件。
    func testLedgerCardContentFourStates() {
        // 全零 + 有积压 → noneDecided(复用 testDecidedCount 的夹具口径)。
        let state = ReviewFlowState(todos: [
            todo("a", daysOld: 30), todo("b", daysOld: 20),
            todo("c", daysOld: 10), todo("d", daysOld: 5),
        ])
        XCTAssertEqual(state.ledgerCardContent, .noneDecided, "全零但有积压——「原样留着」")

        // 有决定 → decided(批量照常另起一行,不改变态)。
        if let top = state.deck.first {
            state.markAbandoned(top)
        }
        XCTAssertEqual(state.ledgerCardContent, .decided)

        // 零决定 + 批量 → batchOnly(tail 需 ≥30 天 parsed 候选才出批量)。
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let batchState = ReviewFlowState(todos: fillers + (0..<3).map { todo("old\($0)", daysOld: 40 + $0) })
        batchState.markSomedayBatchExecuted(batch: batchState.somedayBatchCandidates)
        XCTAssertEqual(batchState.ledgerCardContent, .batchOnly, "零决定但有批量——只出批量行")

        // 全零 + 零积压(本期本就没有待处理)→ omitted,整卡不出。
        let empty = ReviewFlowState(todos: [])
        XCTAssertEqual(empty.ledgerCardContent, .omitted, "N == 0 边界——不渲染主卡")
    }

    /// 第 4 步候选池排序(v3 拍板 8):preexistingNextWeek 按停滞天数降序
    /// (原实现是 store.todos 原始序,连排都没排);同天数 id 决胜。
    func testPreexistingNextWeekSortedByStagnation() {
        let calendar = Calendar.current
        var components = DateComponents()
        components.weekday = 2 // 周一,与 nextWeekCommitted 同一取窗
        let nextMonday = calendar.nextDate(after: Date(), matching: components, matchingPolicy: .nextTime)!
        let due = DayClock.userDayStart(onNaturalDay: nextMonday, calendar: calendar)

        let state = ReviewFlowState(todos: [
            todo("young", daysOld: 1, dueDate: due),
            todo("mid", daysOld: 10, dueDate: due),
            todo("old", daysOld: 30, dueDate: due),
            todo("nodue", daysOld: 5), // 无日期,不进候选池
        ])
        XCTAssertEqual(
            state.preexistingNextWeek.map(\.title),
            ["old", "mid", "young"],
            "停滞天数降序——放得最久的排最前"
        )

        // 同停滞天数:id 升序决胜(确定性,与 TriageRanking.rank 同款)。
        let sameAge = [todo("a", daysOld: 7, dueDate: due), todo("b", daysOld: 7, dueDate: due)]
        let ranked = TriageRanking.sortByStagnation(sameAge, now: Date())
        XCTAssertEqual(ranked.map(\.id.uuidString), sameAge.map(\.id.uuidString).sorted())
    }

    /// 旧 payload(无 somedayCount / backlogCount 键)解码 → somedayCount 默认 0、
    /// backlogCount 默认 **-1 哨兵**(0 是「本期零积压」的有效事实,默认 0 会把
    /// 旧会话画成零积压污染趋势);混排列表不拖垮整体。失败半径:自动合成的
    /// Codable 遇缺键是抛错,一条失败会污染整个 allSessions(),自定义
    /// init(from:) 兜底(docs v2 实施补注)。
    func testReviewLedgerDecodesOldPayloadWithoutSomedayCount() throws {
        let oldJSON = """
        {"inputCount":3,"remainingCount":1,"scheduledCount":1,"todayCount":1,
        "abandonedCount":0,"splitCount":0,"pinnedCount":1}
        """
        let old = try JSONDecoder().decode(ReviewLedger.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(old.somedayCount, 0)
        XCTAssertEqual(old.backlogCount, -1, "旧 payload 无积压总数——哨兵,不进趋势")
        XCTAssertEqual(old.inputCount, 3)

        // 新 payload 正常读出。
        let newJSON = """
        {"inputCount":3,"backlogCount":35,"remainingCount":1,"scheduledCount":1,"todayCount":1,
        "abandonedCount":0,"splitCount":0,"pinnedCount":1,"somedayCount":27}
        """
        let new = try JSONDecoder().decode(ReviewLedger.self, from: Data(newJSON.utf8))
        XCTAssertEqual(new.somedayCount, 27)
        XCTAssertEqual(new.backlogCount, 35)

        // 编码往返:新字段写入后再读不丢。
        let roundtrip = try JSONDecoder().decode(
            ReviewLedger.self, from: JSONEncoder().encode(new)
        )
        XCTAssertEqual(roundtrip, new)
    }
}

// MARK: - v2 · 第 4 步候选池并集(2026-09-01 拍板,docs/todo-review-flow-v2.md)

extension ReviewFlowStateTests {

    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func at(_ year: Int, _ month: Int, _ day: Int) -> Date {
        fixedCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// 窗口语义:下一个周一(2026-09-07,周三参照)起 7 天,闭开区间;
    /// 与「排下周」写库落点同坐标系。本周/下下周/无日期都不进。
    func testNextWeekCommittedWindow() {
        // 2026-09-02 是周三 → 下一个周一是 09-07,窗口 [09-07, 09-14)。
        let now = at(2026, 9, 2)
        let input = [
            todo("本周四", dueDate: at(2026, 9, 3)),
            todo("下周一", dueDate: at(2026, 9, 7)),
            todo("下周日", dueDate: at(2026, 9, 13)),
            todo("下下周一", dueDate: at(2026, 9, 14)),
            todo("无日期"),
            todo("下周但已完成", isCompleted: true, dueDate: at(2026, 9, 9)),
        ]
        let committed = ReviewFlowState.nextWeekCommitted(
            from: input, now: now, calendar: fixedCalendar
        )
        XCTAssertEqual(committed.map(\.title), ["下周一", "下周日"])
    }

    /// startHour > 0 的周窗落点(2026-09-03 审阅修正):`nextDate` 返回的是
    /// 自然日 0 点,抬用户日必须用 `userDayStart(onNaturalDay:)`——对 0 点调
    /// `startOfUserDay(for:)` 会判回前一用户日,窗口左移一天(周一凌晨的进得
    /// 来、下周日深夜的被挤出去)。startHour=3 → 窗口 [周一 03:00, 下周一 03:00)。
    /// 改共享 UserDefaults,defer 复位。
    func testNextWeekCommittedWindowWithNonZeroStartHour() {
        DayClock.setStartHour(3)
        defer { DayClock.setStartHour(0) }

        // 2026-09-02 是周三 → 下一个周一是 09-07。
        let now = at(2026, 9, 2)
        let mondayEarly = fixedCalendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 1))!
        let sundayLate = fixedCalendar.date(from: DateComponents(year: 2026, month: 9, day: 13, hour: 23))!
        let input = [
            todo("周一凌晨1点", dueDate: mondayEarly), // 属周日用户日 → 窗外
            todo("周一半", dueDate: at(2026, 9, 7)),   // 周一用户日 → 窗内
            todo("上周日", dueDate: at(2026, 9, 6)),    // 周日用户日 → 窗外
            todo("下周日深夜", dueDate: sundayLate),    // 周日用户日,仍在窗内
        ]
        let committed = ReviewFlowState.nextWeekCommitted(
            from: input, now: now, calendar: fixedCalendar
        )
        XCTAssertEqual(committed.map(\.title), ["周一半", "下周日深夜"])
    }

    /// 候选池并集 + 去重:本来就在下周的未处理条目进池;本会话「今天就做/
    /// 不做了/拆小」处理过的下周条目退出;右滑即时写库不产生双行(审阅缺口 B)。
    /// v5.1 口径:已排未来不进卡堆——「处理过的下周条目」改由 state 直驱
    /// (`markToday`/`markAbandoned` 本就不要求条目在卡堆;任何 UI 路径调
    /// 它们都该被池子的 processedIDs 去重挡下,不变量与取条途径无关)。
    func testCommitPoolUnionsAndDedups() {
        let calendar = Calendar.current
        let nextMonday = calendar.nextDate(
            after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime
        )!
        let nextWednesday = calendar.date(byAdding: .day, value: 2, to: nextMonday)!
        let preexisting = todo("本来就在下周", daysOld: 20, dueDate: nextWednesday)
        let todayPicked = todo("今天做-原本在下周", daysOld: 8, dueDate: nextWednesday)
        let dropped = todo("划掉-原本在下周", daysOld: 6, dueDate: nextWednesday)
        let state = ReviewFlowState(todos: [
            preexisting, todayPicked, dropped,
            todo("swipeA", daysOld: 15),
            todo("swipeB", daysOld: 10),
        ])

        // 口径前提(v5.1):已排未来的三条不进卡堆,决定人口只剩两张无日期卡。
        XCTAssertEqual(state.deck.map(\.title).sorted(), ["swipeA", "swipeB"])

        // 第 2 步:右滑两张(按标题取);下周条目 state 直驱(见方法注释)。
        func deckItem(_ title: String) -> TodoItemData {
            state.deck.first { $0.title == title }!
        }
        state.markScheduled(deckItem("swipeA"))
        state.markScheduled(deckItem("swipeB"))
        state.markToday(todayPicked)
        state.markAbandoned(dropped)

        XCTAssertEqual(state.scheduled.map(\.title).sorted(), ["swipeA", "swipeB"])
        XCTAssertEqual(state.preexistingNextWeek.map(\.title), ["本来就在下周"])
        XCTAssertEqual(state.commitPool.count, 3, "2 张刚排 + 1 张本来就在,无重复")
        XCTAssertFalse(state.commitPool.contains { $0.title == "今天做-原本在下周" })
        XCTAssertFalse(state.commitPool.contains { $0.title == "划掉-原本在下周" })
    }

    /// 闸门随池子走:第 2 步整步跳过(scheduled 空)但下周本有排期时,
    /// 空池死路消失——池子非空,至少选 1 件(2026-08-22 闸门口径不变)。
    func testCommitGateWithPreexistingOnly() {
        let calendar = Calendar.current
        let nextMonday = calendar.nextDate(
            after: Date(), matching: DateComponents(weekday: 2), matchingPolicy: .nextTime
        )!
        let state = ReviewFlowState(todos: [todo("本来就在下周", daysOld: 20, dueDate: nextMonday)])

        XCTAssertTrue(state.scheduled.isEmpty, "前提:第 2 步没排任何一张")
        XCTAssertFalse(state.commitPool.isEmpty)
        XCTAssertFalse(state.canPassCommit, "池子非空 → 至少选 1 件")
        state.toggleCommitSelection(state.commitPool[0])
        XCTAssertTrue(state.canPassCommit)
    }

    /// 洞察腐烂卡当场「不做了」(v2 洞察卡带当场动作):卡堆条目与尾部条目
    /// 都能删,决定数照常累计;已处理/未知 id 无操作。
    func testAbandonFromInsightCoversDeckAndTail() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let state = ReviewFlowState(todos: fillers + [todo("tail-old", daysOld: 40)])

        let tailID = state.tail[0].id
        XCTAssertTrue(state.abandonFromInsight(id: tailID))
        XCTAssertTrue(state.tail.isEmpty)
        XCTAssertEqual(state.decidedCount, 1)

        XCTAssertTrue(state.abandonFromInsight(id: state.deck[0].id))
        XCTAssertEqual(state.decidedCount, 2)

        XCTAssertFalse(state.abandonFromInsight(id: tailID), "已处理的不重复计")
        XCTAssertFalse(state.abandonFromInsight(id: UUID()))
        XCTAssertEqual(state.decidedCount, 2)
    }

    /// 洞察地板 A 当场「排下周」(v4 批 1):与 abandonFromInsight 同构——
    /// 卡堆与尾部都清、进 scheduled(→ 第 4 步候选池)、决定数 +1;已处理/
    /// 未知 id 返回 false。`todo(withId:)` 是写库 payload 的查找源。
    func testScheduleFromInsightCoversDeckAndTail() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let state = ReviewFlowState(todos: fillers + [todo("tail-old", daysOld: 40)])

        XCTAssertEqual(state.todo(withId: state.tail[0].id)?.title, "tail-old")
        XCTAssertEqual(state.todo(withId: state.deck[0].id)?.title, "filler7", "最久的 filler 在 deck[0]")
        XCTAssertNil(state.todo(withId: UUID()))

        let tailTodo = state.todo(withId: state.tail[0].id)!
        XCTAssertTrue(state.scheduleFromInsight(tailTodo))
        XCTAssertTrue(state.tail.isEmpty)
        XCTAssertEqual(state.scheduled.map(\.title), ["tail-old"], "排进的进第 4 步候选池")
        XCTAssertEqual(state.decidedCount, 1)

        XCTAssertTrue(state.scheduleFromInsight(state.deck[0]))
        XCTAssertEqual(state.scheduled.count, 2)

        XCTAssertFalse(state.scheduleFromInsight(tailTodo), "已处理的不重复计")
        XCTAssertFalse(state.scheduleFromInsight(TodoItemData(title: "unknown")))
    }

    /// 地板 A「拆小」深链指向尾部条目(v4 批 1):markSplit 同步清尾部,
    /// 拆小计数照常;卡堆口径的既有调用行为不变(testSplitNotUndoable)。
    func testMarkSplitClearsTailItem() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let state = ReviewFlowState(todos: fillers + [todo("tail-old", daysOld: 40)])

        let tailTodo = state.todo(withId: state.tail[0].id)!
        state.markSplit(tailTodo)
        XCTAssertTrue(state.tail.isEmpty)
        XCTAssertEqual(state.splitCount, 1)
        XCTAssertTrue(state.processedIDs.contains(tailTodo.id))
    }

    /// `liveTriageIDs`(地板 A 点名行的过滤集,v4 复盘审阅发现 1):批量推
    /// 「稍后」**不进 processedIDs**(拍板 4)但必须离开点名行——否则三个
    /// 当场动作在卡堆/尾部都找不到条目,全部静默失灵。已处理的四类去向
    /// 同样离开;整批撤销后随尾部回流。
    func testLiveTriageIDsExcludesSomedayBatchAndProcessed() {
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        let state = ReviewFlowState(todos: fillers + [todo("tail-old", daysOld: 40)])

        let tailID = state.tail[0].id
        XCTAssertTrue(state.liveTriageIDs.contains(tailID), "前提:尾部条目在过滤集内")

        // 批量推「稍后」:不进 processedIDs,但离开卡堆 ∪ 尾部 → 点名行消失。
        state.markSomedayBatchExecuted(batch: [state.todo(withId: tailID)!])
        XCTAssertFalse(state.processedIDs.contains(tailID), "拍板 4:推后不是决定")
        XCTAssertFalse(state.liveTriageIDs.contains(tailID), "已推稍后——不再点名")
        XCTAssertNil(state.todo(withId: tailID), "当场动作的写库 payload 找不到它(失灵根因)")

        // 逐张决定同样离开。
        let deckID = state.deck[0].id
        state.markScheduled(state.deck[0])
        XCTAssertFalse(state.liveTriageIDs.contains(deckID))

        // 整批撤销:条目回尾部 → 点名行随 liveTriageIDs 重现。
        state.undoSomedayBatch()
        XCTAssertTrue(state.liveTriageIDs.contains(tailID))
    }
}

// MARK: - v4 批 1 · 地板 A 状态侧接线

extension ReviewFlowStateTests {

    private func backlogContext(
        now: Date,
        open: [InsightOpenTask],
        completedCount: Int = 15
    ) -> InsightContext {
        InsightContext(
            from: now, to: now, now: now,
            completedEvents: (0..<completedCount).map { _ in InsightCompletedEvent(
                todoId: UUID(), createdAt: now, completedAt: now,
                category: .other, priority: .normal, hasDueTime: false, dueDate: nil
            )},
            openTasks: open, dueTasks: [], deferCounts: [:]
        )
    }

    private func openTask(daysOld: Int, now: Date, title: String = "t", category: TodoCategory = .life) -> InsightOpenTask {
        InsightOpenTask(
            todoId: UUID(),
            createdAt: Calendar.current.date(byAdding: .day, value: -daysOld, to: now)!,
            dueDate: nil,
            title: title,
            category: category
        )
    }

    /// runInsightEngine 同批计算地板 A:零积压 nil;有积压出事实;腐烂卡
    /// 触发且未被冷却 → 点名让位;skipStep 路径(rottingShown=false)也出事实
    /// (批 2 的前置:skipStep 档将改为「只出地板 A」)。
    func testBacklogAgeFactComputedWithEngine() {
        let state = ReviewFlowState(todos: [])
        let now = Date()

        // 零积压 → nil。
        state.insightContextValue = backlogContext(now: now, open: [])
        state.runInsightEngine()
        XCTAssertNil(state.backlogAgeFact)

        // 19 条全新(全 ≤20 天):腐烂不触发 → 点名在场,真话行条件成立。
        let fresh = (1...19).map { openTask(daysOld: $0, now: now) }
        state.insightContextValue = backlogContext(now: now, open: fresh)
        state.runInsightEngine()
        let fact = state.backlogAgeFact
        XCTAssertNotNil(fact)
        XCTAssertEqual(fact?.oldCount, 0)
        XCTAssertEqual(fact?.oldestItems.count, 3)
        XCTAssertTrue(fact?.showsNoOldLine == true)
        XCTAssertFalse(state.rankedResults.contains { $0.id == .rotting }, "前提:腐烂卡未触发")

        // 含 21+ 条目:腐烂卡触发且首期无冷却 → 实际展示 → 点名让位。
        let withOld = fresh + [openTask(daysOld: 25, now: now)]
        state.insightContextValue = backlogContext(now: now, open: withOld)
        state.runInsightEngine()
        XCTAssertTrue(state.rankedResults.contains { $0.id == .rotting }, "前提:腐烂卡触发")
        XCTAssertEqual(state.backlogAgeFact?.oldCount, 1)
        XCTAssertTrue(state.backlogAgeFact?.oldestItems.isEmpty == true, "腐烂卡展示——点名让位")

        // skipStep 路径(<5 完成):引擎不跑,但地板事实照算(规则没跑 =
        // 腐烂卡没展示,rottingShown=false)。
        let coldState = ReviewFlowState(todos: [])
        coldState.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: [],
            openTasks: [openTask(daysOld: 9, now: now)],
            dueTasks: [], deferCounts: [:]
        )
        coldState.runInsightEngine()
        XCTAssertEqual(coldState.backlogAgeFact?.total, 1, "skipStep 也算事实(批 2 改口的输入)")
        XCTAssertTrue(coldState.rankedResults.isEmpty)
    }
}

// MARK: - v4 批 4 · 地板 B(本期进出)+ backlogCount 落库

extension ReviewFlowStateTests {

    /// recordBacklogFlow:零进零出 → nil(整块不渲染、不参与判定);有进出
    /// → 展示数字与方向**分开存**(v4 复盘审阅发现 2:方向不再从展示数相减——
    /// createdCount 不过滤规律、completedCount 含规律 occurrence,两个总体)。
    func testRecordBacklogFlowZeroActivityYieldsNil() {
        let state = ReviewFlowState(todos: [])
        state.recordBacklogFlow(created: 0, completed: 0, backlogDelta: 0, ledgerStart: nil, ledgerEnd: nil, isFirstPeriod: false)
        XCTAssertNil(state.backlogFlowFact, "零进零出——「新增 0 完成 0」是噪音行")

        state.recordBacklogFlow(
            created: 12, completed: 9, backlogDelta: 3,
            ledgerStart: 7, ledgerEnd: 10, isFirstPeriod: false
        )
        XCTAssertEqual(state.backlogFlowFact?.createdCount, 12)
        XCTAssertEqual(state.backlogFlowFact?.completedCount, 9)
        XCTAssertEqual(state.backlogFlowFact?.backlogDelta, 3, "净涨 3")
        // 账本两端原样透传(复核修订二轮 N1:第二行「积压 7 → 10(+3)」的数据源)
        XCTAssertEqual(state.backlogFlowFact?.ledgerStart, 7)
        XCTAssertEqual(state.backlogFlowFact?.ledgerEnd, 10)
        XCTAssertEqual(state.backlogFlowFact?.isFirstPeriod, false)
        // 方向与展示数的朴素差**允许背离**(规律完成抬高 completed、划掉只进
        // delta)——修前 net = created − completed 会把这类用户的方向说反。
        state.recordBacklogFlow(created: 4, completed: 21, backlogDelta: -5, ledgerStart: nil, ledgerEnd: nil, isFirstPeriod: false)
        XCTAssertEqual(state.backlogFlowFact?.backlogDelta, -5, "净缩 5(不是 4−21)")
        XCTAssertNil(state.backlogFlowFact?.ledgerStart, "窗口法路径无账本两端")
        state.recordBacklogFlow(created: 5, completed: 5, backlogDelta: 0, ledgerStart: nil, ledgerEnd: nil, isFirstPeriod: false)
        XCTAssertEqual(state.backlogFlowFact?.backlogDelta, 0, "相抵")
        state.recordBacklogFlow(created: 0, completed: 0, backlogDelta: 0, ledgerStart: nil, ledgerEnd: nil, isFirstPeriod: false)
        XCTAssertNil(state.backlogFlowFact, "重跑(重试路径)回落零进零出 → 清空")
    }

    /// 拍板 5 的边缘态闭合:1–4 条完成 + 零积压(skipStep 档、A/C 全空)
    /// 此前会被 skipsInsightsWhenEmpty 跳过,批 4 后由地板 B 的净变化保住
    /// 第 3 步——「整步跳过只留零积压+零完成」至此字面成立。
    func testSkipStepZeroBacklogFewCompletionsKeptByFloorB() {
        let state = ReviewFlowState(todos: [])
        state.currentStep = .triage
        let now = Date()
        let events = (0..<3).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        // 容器层顺序:快照 B 在 runInsightEngine 之前(存活判定要读它)。
        state.recordBacklogFlow(created: 0, completed: 3, backlogDelta: -3, ledgerStart: nil, ledgerEnd: nil, isFirstPeriod: false)
        state.configureInsightsLadder()
        XCTAssertFalse(state.skipsInsights, "非零完成——引擎前不整步跳")
        state.runInsightEngine()
        XCTAssertNil(state.backlogAgeFact, "零积压 → A 空")
        XCTAssertNil(state.backlogCategoryFact, "零积压 → C 空")
        XCTAssertNotNil(state.backlogFlowFact, "完成 3 → B 有净变化可说")
        XCTAssertFalse(state.skipsInsightsWhenEmpty, "地板 B 在——不跳(拍板 5 字面闭合)")
        state.advance()
        XCTAssertEqual(state.currentStep, .insights, "第 3 步只出地板 B 一行")
    }

    /// 取数决策 backlogFlowNumbers(v4 复盘审阅发现 2 的 glue,State 侧纯函数):
    /// 有效基线走跨期账本差(展示数的朴素差/窗口法都不对——规律 21 条完成
    /// 会被说成「在缩 −21」);哨兵与无历史回落窗口法;展示数字始终
    /// weekSummary 同源(规律父任务进 created、规律 occurrence 进 completed)。
    /// 时间戳选位:窗口内事件落在 −2 天内(哨兵窗口 [−3d, 明日) 与首评回落
    /// [−7d, 明日) 都含),窗口外创建落 −10 天(两个下界之外)——三路断言同值。
    func testBacklogFlowNumbersLedgerDeltaAndWindowFallback() {
        let now = Date()
        let calendar = Calendar.current
        // helper 不透传 completedAt(init 也不从 isCompleted 派生),完成时刻
        // 必须直构;划掉的 abandonedAt 落「现在」即窗口内,helper 语义正好。
        let completedInWindow = TodoItemData(
            title: "窗口外记下窗口内完成",
            isCompleted: true,
            completedAt: calendar.date(byAdding: .day, value: -2, to: now)!,
            createdAt: calendar.date(byAdding: .day, value: -10, to: now)!
        )
        let inputs = ReviewFlowRecapInputs(
            allTodos: [
                todo("窗口内记下的一次性", daysOld: 1),
                todo("规律父", recurring: true, daysOld: 2),
                completedInWindow,
                todo("窗口外记下窗口内划掉", abandoned: true, daysOld: 10),
            ],
            completedTodos: [completedInWindow],
            recurringCompletions: (0..<21).map { _ in
                (id: UUID(), todoId: UUID(), completedAt: calendar.date(byAdding: .day, value: -1, to: now)!)
            }
        )

        // 有效基线 = 上期**收尾**积压 finalBacklogCount = 7(复核修订二轮 N2:
        // init 快照 backlogCount=19 错位一个会话——上期复盘内划掉的 12 条落在
        // 错位区间,用它当基线会把上期自己干的活记成本期「在缩」)。
        // 账本差:10 − 7 = +3;不是窗口法(+1 新挂 −1 完成 −1 划掉 = −1),
        // 更不是展示数朴素差(2 − 22 = −20)——三条路三个答案,断言锁住账本差。
        let ledgerSession = ReviewSession(
            completedAt: calendar.date(byAdding: .day, value: -3, to: now)!,
            periodStart: now, periodEnd: now,
            voiceNote: nil,
            ledger: ReviewLedger(
                inputCount: 7, backlogCount: 19, finalBacklogCount: 7,
                remainingCount: 0, scheduledCount: 0,
                todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0
            ),
            shownInsights: []
        )
        let ledgerNumbers = ReviewFlowState.backlogFlowNumbers(
            inputs: inputs, previousSessions: [ledgerSession],
            fullBacklogCount: 10, now: now, calendar: calendar
        )
        XCTAssertEqual(ledgerNumbers.backlogDelta, 3, "账本差优先:本期 init 10 − 上期收尾 7,规律/划掉不干扰")
        XCTAssertEqual(ledgerNumbers.created, 2, "展示新增与第 1 步同源:规律父也计入")
        XCTAssertEqual(ledgerNumbers.completed, 22, "展示完成含规律 occurrence(1 + 21)")
        // 账本两端 = 上期收尾 → 本期开始(第二行「积压 7 → 10(+3)」的数据源)
        XCTAssertEqual(ledgerNumbers.ledgerStart, 7)
        XCTAssertEqual(ledgerNumbers.ledgerEnd, 10)
        XCTAssertFalse(ledgerNumbers.isFirstPeriod)

        // 旧 payload 只有 init 快照(backlogCount=19、finalBacklogCount 哨兵):
        // **不用已知错位的它兜底**,直接落窗口法(N2 过渡规则)。
        let legacyLedgerOnlySession = ReviewSession(
            completedAt: calendar.date(byAdding: .day, value: -3, to: now)!,
            periodStart: now, periodEnd: now,
            voiceNote: nil,
            ledger: ReviewLedger(
                inputCount: 7, backlogCount: 19, remainingCount: 0, scheduledCount: 0,
                todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0
            ),
            shownInsights: []
        )

        // 哨兵(旧 payload 无积压键 → 双哨兵)、只有 init 快照的旧 payload、
        // 无历史(首评)都回落窗口法:+1 记下 −1 完成 −1 划掉 = −1。
        let sentinelSession = reviewSession(
            completedAt: calendar.date(byAdding: .day, value: -3, to: now)!
        )
        let windowCases: [(label: String, sessions: [ReviewSession], firstPeriod: Bool)] = [
            ("双哨兵", [sentinelSession], false),
            ("仅 init 快照的旧 payload", [legacyLedgerOnlySession], false),
            ("首评无历史", [], true)
        ]
        for testCase in windowCases {
            let windowNumbers = ReviewFlowState.backlogFlowNumbers(
                inputs: inputs, previousSessions: testCase.sessions,
                fullBacklogCount: 10, now: now, calendar: calendar
            )
            XCTAssertEqual(windowNumbers.backlogDelta, -1, "\(testCase.label):无有效基线 → 一次性口径窗口法")
            XCTAssertEqual(windowNumbers.created, 2)
            XCTAssertEqual(windowNumbers.completed, 22)
            XCTAssertNil(windowNumbers.ledgerStart, "\(testCase.label):窗口法无账本两端")
            XCTAssertEqual(windowNumbers.isFirstPeriod, testCase.firstPeriod, testCase.label)
        }
    }

    /// buildSession 落库双积压字段(复核修订二轮 N2):backlogCount = **全口径**
    /// init 快照(`fullBacklogCount`,趋势线数据源,整个会话恒定;v5.1 起与
    /// 决定人口的 `initialBacklogCount` 分家——已排未来计入积压、不进决定);
    /// finalBacklogCount = 收尾时刻从注入快照按 `pendingOneOffCount` 同口径
    /// 重数(地板 B 下期基线,与展示窗口起点对齐)——计数在 buildSession 内,
    /// 容器只传快照。两者与卡堆口径的 inputCount 三方分野(35 条积压截断后
    /// inputCount 只数面对过的)。
    func testBuildSessionCarriesBacklogCountSnapshot() {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!
        let fillers = (0..<8).map { todo("filler\($0)", daysOld: 100 + $0) }
        // 已排明天的一条:全口径(36)计入、决定人口(35)不进——锁住 v5.1 分家。
        let items = fillers + (0..<27).map { todo("t\($0)", daysOld: 40 + $0) }
            + [todo("已排明天", daysOld: 1, dueDate: tomorrow)]
        let state = ReviewFlowState(todos: items)
        XCTAssertEqual(state.initialBacklogCount, 35, "决定人口:已排未来不进卡堆口径")
        XCTAssertEqual(state.fullBacklogCount, 36, "全口径:含已排未来")

        let top = state.deck.first!
        state.markAbandoned(top)
        // 收尾快照(容器传 store.todos 的形状):划掉的一条已带 abandonedAt
        // 落库;再混一条已完成与一条规律任务锁住口径——两者同样不算积压。
        var abandonedRow = top
        abandonedRow.abandonedAt = Date()
        let finalTodos = items.map { $0.id == top.id ? abandonedRow : $0 }
            + [todo("已完成", isCompleted: true, daysOld: 3), todo("规律父", recurring: true, daysOld: 3)]
        let session = state.buildSession(completedAt: Date(), finalTodos: finalTodos)
        XCTAssertEqual(session.ledger.backlogCount, 36, "期初积压·全口径 init 快照(含已排未来),与收尾同口径")
        XCTAssertEqual(session.ledger.finalBacklogCount, 35, "收尾积压(注入快照重数:36 − 划掉 1;已完成/规律不计入)")
        XCTAssertEqual(session.ledger.inputCount, 8, "卡堆口径:7 留卡 + 1 决定——三数语义不同")
    }
}

// MARK: - v5 3-lite 阶梯门控(E1 冷却不变量 / D5 占位兜底 / D6 极瘦屏 / D7 跨期标注)

extension ReviewFlowStateTests {
    /// E1 + C1 验收夹具:skipStep 档(3 条完成+有积压)——rotting 不评估
    /// (shownInsights 空,冷却不变量),但 05 峰值事实行照出(n≥3)。
    func testSkipStep_collectsEnergyFactButNotRotting() {
        let state = ReviewFlowState(todos: [])
        let now = Date()
        let staleSince = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now
        let events = (0..<3).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events,
            openTasks: [InsightOpenTask(todoId: UUID(), createdAt: staleSince, dueDate: nil, title: "烂尾", category: .work)],
            dueTasks: [], deferCounts: [:]
        )
        state.runInsightEngine()
        // C1:05 峰值事实行(n=3 ≥ 3)
        XCTAssertEqual(state.insightFactLines.count, 1, "3 条完成应出 05 峰值事实行")
        XCTAssertEqual(state.insightFactLines.first?.id, .energyWindow)
        XCTAssertTrue(state.insightFactLines.first!.signature.hasPrefix("energyWindow.peak|"), "结构化标识(E4)")
        // E1:rotting 不评估,fired 收集为零 → 冷却历史为空
        XCTAssertTrue(state.rankedResults.isEmpty, "skipStep 档 fired 丢弃")
        XCTAssertTrue(state.shownInsights.isEmpty, "<5 完成+21 天积压 → shownInsights 必须为空数组")
        XCTAssertFalse(state.showsSparseWindowNote, "n=3 ≥ 3 → 非 D6 极瘦屏")
        XCTAssertNotNil(state.backlogAgeFact, "地板 A 在")
    }

    /// D6:skipStep 且完成 <3 条——窗口声明行开,事实行为空,占位不出现。
    func testSkipStep_sparseWindowNoteWhenFewerThan3Completions() {
        let state = ReviewFlowState(todos: [])
        let now = Date()
        let events = (0..<2).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.runInsightEngine()
        XCTAssertTrue(state.showsSparseWindowNote, "n<3 → D6 窗口声明行")
        XCTAssertTrue(state.insightFactLines.isEmpty, "05 事实阈值未到")
        XCTAssertTrue(state.insightPlaceholders.isEmpty, "D5/D6:占位行不属该档口径")
    }

    /// D5:规则层有内容(fired 或 fact)→ 占位行隐藏;整空才兜底。
    func testFullTier_placeholdersHiddenWhenFactsPresent() {
        let state = ReviewFlowState(todos: [])
        let now = Date()
        // 15 条普通完成(高优组 0 <3 → 01 出 placeholder);同刻完成 → 03 ratio 100% fired。
        let events = (0..<15).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.runInsightEngine()
        // .full 档:03 fired + 05 峰值事实行在场
        XCTAssertFalse(state.rankedResults.isEmpty, "03 同刻完成应 fired")
        XCTAssertFalse(state.insightFactLines.isEmpty, "05 峰值事实行(n=15)")
        XCTAssertTrue(state.insightPlaceholders.isEmpty, "D5:01 的 placeholder 被隐藏(规则层非空)")
    }

    /// D7 + E4:上期会话 factSignatures 命中本期 signature → sameAsPrevious;
    /// buildSession 把本期 signatures 落库。
    func testSameAsPrevious_markedViaStructuredSignature() {
        let now = Date()
        let events = (0..<3).map { _ in InsightCompletedEvent(
            todoId: UUID(), createdAt: now, completedAt: now,
            category: .other, priority: .normal, hasDueTime: false, dueDate: nil
        )}
        let peakHour = Calendar.current.component(.hour, from: now)
        let lastSig = "energyWindow.peak|\(peakHour)|3"
        let previous = ReviewSession(
            completedAt: now, periodStart: now, periodEnd: now, voiceNote: nil,
            ledger: ReviewLedger(inputCount: 0, remainingCount: 0, scheduledCount: 0, todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0),
            shownInsights: [],
            factSignatures: [lastSig, "effortOrdering|3|2|3|3"]
        )
        let state = ReviewFlowState(todos: [], previousSessions: [previous], lastPinnedIDs: [])
        state.insightContextValue = InsightContext(
            from: now, to: now, now: now,
            completedEvents: events, openTasks: [], dueTasks: [], deferCounts: [:]
        )
        state.runInsightEngine()
        XCTAssertEqual(state.insightFactLines.first?.sameAsPrevious, true, "signature 命中上期 → 标记")

        // 变了一个数字(上期 n=3→本期仍 3,但换 hour 即不命中):直接换上期集合验证不命中
        let previousDifferent = ReviewSession(
            completedAt: now, periodStart: now, periodEnd: now, voiceNote: nil,
            ledger: ReviewLedger(inputCount: 0, remainingCount: 0, scheduledCount: 0, todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0),
            shownInsights: [],
            factSignatures: ["energyWindow.peak|\((peakHour + 1) % 24)|3"]
        )
        let state2 = ReviewFlowState(todos: [], previousSessions: [previousDifferent], lastPinnedIDs: [])
        state2.insightContextValue = state.insightContextValue
        state2.runInsightEngine()
        XCTAssertEqual(state2.insightFactLines.first?.sameAsPrevious, false, "数字不同 → 不标记")

        // 落库:buildSession 写入本期 signatures(E4)
        let session = state.buildSession(completedAt: now, finalTodos: [])
        XCTAssertEqual(session.factSignatures, [lastSig])
    }

    // MARK: D2 对质区数据源(v5 S6:nil/短/长三态)

    /// S6:「对质区 nil/短/长三态」——nil 态(无会话/全部没写笔记 → nil;
    /// 最近一期没写但更早写过 → 取更早那期,「最近非空」即上期的诚实口径)。
    func testLastConfrontationNoteNilStates() {
        let now = Date()
        func session(_ note: String?) -> ReviewSession {
            ReviewSession(
                completedAt: now, periodStart: now, periodEnd: now, voiceNote: note,
                ledger: ReviewLedger(inputCount: 0, remainingCount: 0, scheduledCount: 0, todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0),
                shownInsights: []
            )
        }
        XCTAssertNil(ReviewFlowState.lastConfrontationNote(sessions: []), "无会话 → nil")
        XCTAssertNil(ReviewFlowState.lastConfrontationNote(sessions: [session(nil), session(nil)]), "全部没写 → nil")
        XCTAssertNil(
            ReviewFlowState.lastConfrontationNote(sessions: [session("   \n\t")]),
            "纯空白笔记视同没写(判定 trim 后非空),不渲染空对质卡"
        )
        XCTAssertEqual(
            ReviewFlowState.lastConfrontationNote(sessions: [session(nil), session("上期写过")]),
            "上期写过",
            "最近一期没写、更早写过 → 取最近非空(间隔漂移的诚实口径)"
        )
    }

    /// S6:短态/长态——提取函数返回去首尾空白的原文,不截断(收起 4 行是
    /// 渲染层 `lineLimit` 的职责,对质价值在完整原话,数据层不得先剪)。
    func testLastConfrontationNoteShortAndLongReturnVerbatim() {
        let now = Date()
        func session(_ note: String) -> ReviewSession {
            ReviewSession(
                completedAt: now, periodStart: now, periodEnd: now, voiceNote: note,
                ledger: ReviewLedger(inputCount: 0, remainingCount: 0, scheduledCount: 0, todayCount: 0, abandonedCount: 0, splitCount: 0, pinnedCount: 0),
                shownInsights: []
            )
        }
        XCTAssertEqual(ReviewFlowState.lastConfrontationNote(sessions: [session("少记一点")]), "少记一点", "短笔记原样")
        XCTAssertEqual(
            ReviewFlowState.lastConfrontationNote(sessions: [session("  上期写过 \n")]),
            "上期写过",
            "仅去首尾空白,不动内容"
        )

        let longNote = (0..<20).map { "第 \($0) 行:这期想专注在最重要的事上,少开新坑。" }.joined(separator: "\n")
        XCTAssertEqual(ReviewFlowState.lastConfrontationNote(sessions: [session(longNote)]), longNote, "长笔记全文原样,不在数据层截断")
        XCTAssertEqual(
            ReviewFlowState.lastConfrontationNote(sessions: [session("很早的一期"), session(longNote)]),
            longNote,
            "多期都有笔记 → 取最近一期"
        )
    }
}
