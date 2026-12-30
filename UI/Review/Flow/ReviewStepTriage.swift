import SwiftUI
import UIKit

/// 第 2 步 · 处理没做完的一次性任务(卡片堆;阶段 3,2026-08-22 交互改版落地)。
///
/// 输入(拍板 4):未完成 && abandonedAt == nil && recurrenceRule == nil——
/// 规律父任务永远 isCompleted == false 会刷屏,右滑「排下周」语义不明,排除。
///
/// 三通道冗余(用户 swipe 目标形态,行业惯例):
/// 1. **拖动 stamp 印章**——越过 24pt 起淡入(24→85 归一化),松手前就确认方向;
///    静止时 opacity 0,零成本。
/// 2. **底部按钮 pad**——✕「不做了」(左圆钮)/ 今天就做·拆小(中)/ →「排下周」
///    (右圆钮),按钮空间位置即手势方向教学,也是没发现手势的人的完整通路。
/// 3. **长按 0.5s** → confirmationDialog 全动作菜单(Gmail 备用入口)。
/// 另:首卡 nudge 教学(每次进入第 2 步一次)、拖拽微旋转(dx×0.03°)、推迟时间轴、
/// 语音原文引号(rawTranscript,无假波形)、双层 ghost 卡堆、「N / M」计数器。
///
/// 文案口径(2026-08-22):「划掉」→「不做了」(账本行同步);abandon 写
/// abandonedAt 不是 delete,仍在完成率分母(拍板 1)。撤销只覆盖「不做了」(拍板 7)。
struct ReviewStepTriage: View {
    @Bindable var state: ReviewFlowState
    let store: any ReviewFlowStore
    let onError: (Error) -> Void
    let onUndoToast: (String) -> Void
    /// 披露卡/toast 的镜像挂载需要(见 `splitSheet` 内两段镜像注释);
    /// 步骤视图经环境取 coordinator 与 HomeView 同惯例(CLAUDE.md DI 节)。
    @EnvironmentObject private var coordinator: AppCoordinator

    /// 滑动触发阈值:位移 85pt **或**速度 800pt/s 任一达标;stamp 从 24pt 起淡入。
    private static let distanceThreshold: CGFloat = 85
    private static let velocityThreshold: CGFloat = 800
    private static let stampInDistance: CGFloat = 24
    /// 飞出动画:距离与时长(动画 duration 与状态落地的 asyncAfter deadline 必须一致)。
    private static let flyOutDistance: CGFloat = 520
    private static let flyOutDuration: TimeInterval = 0.25
    /// 时间轴推迟节点的显示上限(防 10+ 次推迟挤爆行宽)。
    private static let timelineNodeCap = 8

    /// 拆小 sheet 依赖(2026-08-23 改版:AI 候选 + 说一句 + 动态加条)。
    /// splitter nil(测试/preview 未注入)→ sheet 直接降级为手写路径。
    let splitter: (any TodoSplitterProtocol)?
    /// 复盘内麦克风(与首页共用同一实例——复盘全屏时首页录音不可能并发,无会话冲突)。
    /// nil 时「说一句」行隐藏。
    let voiceInput: (any VoiceInputProtocol)?
    /// AI 同意 gate(E6):录音起步前过 coordinator.ensureAIConsent。
    var ensureConsent: (() async -> Bool)? = nil

    /// AX 字号判定(v6 §1.6:第 2 步四钮在大字号下排 2×2)。
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 撤销提示条的深色模式描边判定(二轮 review 可选 3)。
    @Environment(\.colorScheme) private var colorScheme

    @State private var splitTarget: TodoItemData?
    /// 候选加载状态机:idle(未打开)→ loading → ready / failed(AI 失败 → 降级手写)。
    @State private var splitPhase: SplitPhase = .idle
    /// 候选来源(决定标题文案):ai = 打开/换一批;voice = 「说一句」切条。
    @State private var splitSource: SplitSource = .ai
    @State private var splitCandidates: [SplitCandidate] = []
    @State private var splitTask: Task<Void, Never>?
    @State private var customFieldText = ""
    /// 拖拽跟手偏移(手势进行中)。
    @State private var dragOffset: CGFloat = 0
    /// 飞出动画期间置 0(状态更新在动画结束后进行,提前改会掐断动画)。
    @State private var cardOpacity: CGFloat = 1
    /// 长按备用菜单。
    @State private var showsActionMenu = false
    /// 卡片飞出动画进行中(250ms 窗口):期间 deck 尚未更新,禁用 pad/菜单/二次滑动,
    /// 防止对同一张卡双重落地(abandonedStack 重复入栈、账本虚高)。
    @State private var isFlying = false
    /// 首卡 nudge 教学(每次进入第 2 步一次:步骤切换会重建视图、@State 随之重置;
    /// 不持久化,拍板口径)。
    @State private var nudgeOffset: CGFloat = 0
    @State private var nudgePlayed = false

    private let calendar = Calendar.current

    var body: some View {
        // review 修订:任何字号都放 ScrollView——固定 VStack 在小屏(iPhone SE)
        // 或带撤销条/长引文时总高会超过一屏,把底部主按钮挤出屏幕;常规大屏
        // 下内容顶部对齐、观感与原固定布局一致(Spacer 在滚动容器内退化为
        // 最小间距,空态改用 padding 居中补偿)。
        // basedOnSize(二轮 review):内容放得下时不回弹——否则左右滑卡片的
        // 手势一歪就带着整页上下晃。
        ScrollView {
            triageContent
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .sheet(item: $splitTarget) { todo in
            splitSheet(todo)
        }
        .confirmationDialog(
            String(localized: "review.flow.triage.menu.title"),
            isPresented: $showsActionMenu,
            titleVisibility: .visible
        ) {
            if let top = state.deck.first {
                Button(String(localized: "review.flow.triage.action.today")) { if !isFlying { doToday(top) } }
                Button(String(localized: "review.flow.triage.action.split")) { if !isFlying { openSplit(top) } }
                Button(String(localized: "review.flow.triage.action.keep")) { if !isFlying { scheduleToNextWeek(top) } }
                Button(String(localized: "review.flow.triage.action.drop"), role: .destructive) { if !isFlying { abandon(top) } }
            }
            Button(String(localized: "review.flow.split.cancel"), role: .cancel) {}
        }
        .onAppear {
            applyFocusReorder()
            playNudgeOnce()
        }
        .onChange(of: state.triageFocusID) { _, _ in applyFocusReorder() }
    }

    /// 第 2 步主体(常规字号 = 固定布局;AX 字号由 body 包进 ScrollView)。
    private var triageContent: some View {
        VStack(spacing: WarmSpacing.md) {
            headerRow
            poolIntroRow
            ledeText

            if state.deck.isEmpty {
                emptyDeck
            } else {
                Spacer(minLength: WarmSpacing.xs)
                deckView
                pad
                Spacer(minLength: WarmSpacing.xs)
            }

            // v6:撤销从独立文字按钮改成卡堆下方的深色提示条(见 droppedToastBar)。
            if !state.abandonedStack.isEmpty {
                droppedToastBar
            }

            batchSection
        }
    }

    // MARK: 头部(标题 + 计数)

    private var headerRow: some View {
        let ledger = state.ledger
        let current = min(ledger.inputCount - ledger.remainingCount + 1, max(ledger.inputCount, 1))
        return HStack(alignment: .firstTextBaseline) {
            Text(String(localized: "review.flow.triage.title"))
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)

            Spacer(minLength: WarmSpacing.xs)

            // 零输入(deck 本就为空)时不显示计数,避免出现「1 / 0」。
            if ledger.inputCount > 0 {
                Text(verbatim: "\(current) / \(ledger.inputCount)")
                    .font(WarmFont.mono(12))
                    .foregroundColor(WarmTheme.textMuted)
            }
        }
        .padding(.horizontal, WarmSpacing.lg)
    }

    /// 卡堆入选理由(v3 拍板 5):把「为什么是这 8 张」说出口——排序规则
    /// (推迟次数 desc → 停滞天数 desc)浓缩成一句人话,接上 ① 屏的
    /// `Still open`。数字用 **init 快照**(`initialBacklogCount` 恒定;积压
    /// ≤ 8 张全在卡堆里,这行没有「里面/外面」的分别,不出)。文案写「本次
    /// 共 N 件」不写「现在还有 N 件」——回看 ① 屏是实时口径,允许有差。
    /// 8 张全部处理完(deck 空)后这行也不出——「8 件在这儿」对着
    /// 「都处理完了」空态是自相矛盾的事实陈述。
    @ViewBuilder
    private var poolIntroRow: some View {
        // 渲染分支保证积压 > deckSize 时卡堆必满 8 张(rank/rankDeck 取 prefix);
        // deck 清空 = 本会话已把卡堆处理完。
        if !state.deck.isEmpty, state.initialBacklogCount > TriageRanking.deckSize {
            Text(String(
                localized: "review.flow.triage.pool_intro_\(state.initialBacklogCount)_\(TriageRanking.deckSize)"
            ))
                .font(WarmFont.caption(12))
                .foregroundColor(WarmTheme.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WarmSpacing.lg)
        }
    }

    private var ledeText: some View {
        Text(String(localized: "review.flow.triage.lede"))
            .font(WarmFont.caption(12))
            .foregroundColor(WarmTheme.textMuted)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WarmSpacing.lg)
    }

    // MARK: 撤销

    /// 「已划掉:任务名」深色提示条 + 右侧「撤销上一张」(v6 A2:撤销只覆盖
    /// 「不做了」,R3/拍板 7 不变;样式从独立文字按钮换成卡堆下方的提示条,
    /// 撤销成功后沿用现有 toast「已恢复」)。
    /// 底色是**两种外观模式共用的固定深墨蓝**(review 修订:原先用自适应
    /// `textPrimary`,深色模式下变浅灰底,珊瑚色「撤销」对比度不足 4.5:1;
    /// 固定 #1E2A3A 上白字 ≈14.5:1、珊瑚字 ≈6.3:1,均达标)。
    private var droppedToastBar: some View {
        let lastDropped = state.abandonedStack.last
        return HStack(spacing: WarmSpacing.md) {
            Text(String(
                localized: "review.flow.triage.dropped_\(lastDropped?.title ?? "")"
            ))
                .font(WarmFont.body(14))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: WarmSpacing.xs)

            Button {
                undoLastAbandon()
            } label: {
                Text(String(localized: "review.flow.triage.undo"))
                    .font(WarmFont.headline(14))
                    .foregroundColor(WarmTheme.primary)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ReviewFlowTriageUndo")
        }
        .padding(.horizontal, WarmSpacing.md)
        .padding(.vertical, WarmSpacing.sm)
        .background(
            // 深色模式下 #1E2A3A 与页面底 #1A1C1E 明度接近,加一圈细描边
            // 区分轮廓(二轮 review 可选 3);浅色模式本身强对比,不加。
            RoundedRectangle(cornerRadius: WarmRadius.section, style: .continuous)
                .fill(Color(hex: "1E2A3A"))
                .overlay(
                    RoundedRectangle(cornerRadius: WarmRadius.section, style: .continuous)
                        .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : .clear, lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
    }

    /// unabandon 最近一次划掉(拍板 7:只覆盖「不做了」)。
    private func undoLastAbandon() {
        guard let todo = state.popAbandonForUndo() else { return }
        do {
            try store.unabandon(todo.id)
            HapticFeedback.light()
            onUndoToast(String(localized: "review.flow.triage.undo_done"))
        } catch {
            // 写库失败:状态回滚(重新入栈、移出卡堆前端之外的位置保持一致),
            // 错误如实上报,不静默。
            state.markAbandoned(todo)
            onError(error)
        }
    }

    @ViewBuilder
    private var emptyDeck: some View {
        // ScrollView 内弹性 Spacer 会塌陷,改固定留白让空态不贴顶。
        EmptyStateView(
            icon: "checkmark.seal",
            message: String(localized: "review.flow.triage.empty"),
            iconSize: 40,
            opacity: 0.6
        )
        .padding(.top, WarmSpacing.xxxl)
        .padding(.bottom, WarmSpacing.xxl)
    }

    // MARK: 批量出口(v5 拍板 3:尾部停滞 ≥ 21 用户天的一键推「稍后」,与地板 A 同尺)

    /// 尾部三态:可推「稍后」的一批 → 出口行;刚推完 → 结果 + 整批撤销行;
    /// 两种都没有 → 只剩「其余 N 件先不动」的说明行(防误以为全处理了)。
    /// 没有尾部时整块不出。
    @ViewBuilder
    private var batchSection: some View {
        let candidates = state.somedayBatchCandidates
        if !candidates.isEmpty || state.somedayUndoSnapshot != nil || state.untouchedTailCount > 0 {
            VStack(spacing: WarmSpacing.sm) {
                if !candidates.isEmpty {
                    batchExitRow(count: candidates.count)
                } else if state.somedayUndoSnapshot != nil {
                    batchDoneRow
                }

                if state.untouchedTailCount > 0 {
                    Text(String(localized: "review.flow.triage.batch.untouched_\(state.untouchedTailCount)"))
                        .font(WarmFont.caption(11))
                        .foregroundColor(WarmTheme.textMuted)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, WarmSpacing.lg)
        }
    }

    /// 出口行:条数写明在标题里(「另外 27 件超过 21 天没碰过」,键
    /// `review.flow.triage.batch.title_`,门槛=`TriageRanking.batchStagnationDays`),
    /// 尾部胶囊是动作暗示(与回顾页入口卡同一模式)。
    private func batchExitRow(count: Int) -> some View {
        Button {
            pushBatchToSomeday()
        } label: {
            RecapCard {
                HStack(spacing: WarmSpacing.md) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 20))
                        .foregroundColor(WarmTheme.primary)

                    Text(String(localized: "review.flow.triage.batch.title_\(count)"))
                        .font(WarmFont.headline(14))
                        .foregroundColor(WarmTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: WarmSpacing.xs)

                    HStack(spacing: WarmSpacing.xxs) {
                        Text(String(localized: "review.flow.triage.batch.action"))
                            .fixedSize()
                    }
                    .font(WarmFont.headline(13))
                    .foregroundColor(.white)
                    .padding(.horizontal, WarmSpacing.md)
                    .padding(.vertical, WarmSpacing.xs)
                    .background(Capsule().fill(WarmTheme.primary))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ReviewFlowTriageBatchExit")
    }

    /// 刚推完:结果一行 + 整批撤销(拍板 7 的唯一扩展——一键操作没有 undo
    /// 不可接受)。撤销入口只在此处,会话收尾后不再提供。v6:包进卡片
    /// (A2 原型:与出口行同款容器),文案与逻辑不变。
    private var batchDoneRow: some View {
        let count = state.somedayUndoSnapshot?.count ?? 0
        return RecapCard {
            HStack(spacing: WarmSpacing.md) {
                Label(
                    String(localized: "review.flow.triage.batch.done_\(count)"),
                    systemImage: "tray.and.arrow.down"
                )
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)

                Spacer(minLength: WarmSpacing.xs)

                Button {
                    undoBatchSomeday()
                } label: {
                    Text(String(localized: "review.flow.triage.batch.undo"))
                        .font(WarmFont.headline(13))
                        .foregroundColor(WarmTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ReviewFlowTriageBatchUndo")
            }
        }
    }

    // MARK: 卡片堆

    /// 深链聚焦:洞察腐烂卡跳回时,把对应卡片换到卡堆最前(若仍在卡堆)。
    /// 地板 A「拆小」深链(v4 批 1)同路抵达:聚焦后自动打开该条目的拆小
    /// sheet——条目可能在尾部(不在卡堆),此时对原条目直接开,不再依赖
    /// 卡堆位置。
    private func applyFocusReorder() {
        guard let focus = state.triageFocusID else { return }
        state.triageFocusID = nil
        state.bringToFrontOfDeck(focus)
        if state.triageAutoSplitID == focus {
            state.triageAutoSplitID = nil
            if let target = state.deck.first(where: { $0.id == focus }) ?? state.todo(withId: focus) {
                openSplit(target)
            }
        }
    }

    /// 首卡 nudge 教学:进场后向右轻推一下,示范滑动方向(每次进入第 2 步一次)。
    private func playNudgeOnce() {
        guard !nudgePlayed, !state.deck.isEmpty else { return }
        nudgePlayed = true
        withAnimation(.easeInOut(duration: 0.35).delay(0.6)) { nudgeOffset = 24 }
        withAnimation(.easeInOut(duration: 0.35).delay(1.05)) { nudgeOffset = 0 }
    }

    private var deckView: some View {
        ZStack {
            // v6 A2:卡堆背后只露一条底边(纯色块,不透出下一张的内容)——
            // 原双层 ghost 卡(第二层透出下一张文字)弃用。
            if state.deck.count > 1 {
                RoundedRectangle(cornerRadius: WarmRadius.section, style: .continuous)
                    .fill(WarmTheme.rowHairline)
                    .frame(height: 22)
                    .padding(.horizontal, WarmSpacing.sm)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .offset(y: WarmSpacing.sm)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if let top = state.deck.first {
                topCard(top)
            }
        }
        .padding(.horizontal, WarmSpacing.lg)
    }

    private func topCard(_ todo: TodoItemData) -> some View {
        cardContent(todo)
            .overlay(alignment: .topLeading) { stamp(isDrop: true) }
            .overlay(alignment: .topTrailing) { stamp(isDrop: false) }
            .opacity(cardOpacity)
            .offset(x: dragOffset + nudgeOffset)
            .rotationEffect(.degrees(Double(dragOffset) * 0.03))
            .allowsHitTesting(!isFlying)
            .gesture(
                SimultaneousDragGesture(
                    minimumDistance: 24,
                    direction: .horizontal,
                    onChanged: { drag in
                        guard !isFlying else { return }
                        nudgeOffset = 0 // 用户开始拖拽即停 nudge,避免两 offset 叠加导致跟手偏移不准
                        HapticFeedback.selection()
                        dragOffset = drag.translation.width
                    },
                    onEnded: { drag in
                        guard !isFlying else { return }
                        handleSwipe(drag, on: todo)
                    },
                    onCancelled: {
                        guard !isFlying else { return }
                        settleBack()
                    }
                )
            )
            .onLongPressGesture(minimumDuration: 0.5) {
                guard !isFlying else { return }
                settleBack()
                showsActionMenu = true
            }
            .transition(.asymmetric(
                insertion: .scale(scale: 0.92).combined(with: .opacity),
                removal: .scale(scale: 1.05).combined(with: .opacity)
            ))
            .accessibilityIdentifier("ReviewFlowTriageCard")
    }

    // MARK: Stamp 印章

    /// 拖动方向印章:越过 24pt 起淡入,透明度随 24→85 位移归一化;静止时为 0。
    /// 倾斜 ±13°,左「不做了」红 / 右「排下周」橙。装饰性,a11y 隐藏。
    private func stamp(isDrop: Bool) -> some View {
        let progress = min(
            max((abs(dragOffset) - Self.stampInDistance) / (Self.distanceThreshold - Self.stampInDistance), 0),
            1
        )
        let active = isDrop ? dragOffset < -Self.stampInDistance : dragOffset > Self.stampInDistance
        let color = isDrop ? WarmTheme.urgentText : WarmTheme.primaryText
        return Text(String(localized: isDrop ? "review.flow.triage.action.drop" : "review.flow.triage.action.keep"))
            .font(WarmFont.headline(19))
            .tracking(2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundColor(color)
            .padding(.horizontal, WarmSpacing.md - 4)
            .padding(.vertical, 6)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color, lineWidth: 3)
            )
            .rotationEffect(.degrees(isDrop ? -13 : 13))
            .opacity(active ? progress : 0)
            .accessibilityHidden(true)
            .padding(WarmSpacing.md)
    }

    /// 阈值判定:位移或速度任一达标即触发;否则弹回。
    private func handleSwipe(_ drag: DragTranslation, on todo: TodoItemData) {
        let dx = drag.translation.width
        let speed = abs(drag.velocity.dx)
        let distanceHit = abs(dx) >= Self.distanceThreshold
        let velocityHit = speed >= Self.velocityThreshold

        guard distanceHit || velocityHit else {
            settleBack()
            return
        }
        // 位移方向优先;纯速度触发时用速度方向。
        let rightward = distanceHit ? dx > 0 : drag.velocity.dx > 0
        HapticFeedback.medium()

        // 印章满显 + 沿滑动方向旋转飞出;250ms 后再写 store / 改状态,
        // 提前改会因卡堆重建掐断飞出动画。窗口内 isFlying=true,禁一切二次动作。
        isFlying = true
        withAnimation(.easeIn(duration: Self.flyOutDuration)) {
            dragOffset = rightward ? Self.flyOutDistance : -Self.flyOutDistance
            cardOpacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flyOutDuration) {
            if rightward {
                scheduleToNextWeek(todo)
            } else {
                abandon(todo)
            }
            dragOffset = 0
            cardOpacity = 1
            isFlying = false
        }
    }

    private func settleBack() {
        withAnimation(WarmAnimation.springStandard) { dragOffset = 0 }
    }

    // MARK: 卡面

    private func cardContent(_ todo: TodoItemData) -> some View {
        RecapCard {
            VStack(alignment: .leading, spacing: WarmSpacing.md) {
                cardHead(todo)

                Text(todo.title)
                    .font(WarmFont.headline(19))
                    .foregroundColor(WarmTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                timeline(todo)

                if let quote = voiceQuote(todo) {
                    quoteRow(quote)
                }
            }
        }
    }

    /// 卡头:分类标签 +「上次重点」标记(上次复盘置顶、还没做完的)+ 主线索
    /// (「记下 N 天了」/「已推迟 N 次」,2026-09-01 拍板:走查说「已推迟 4 次
    /// 是全 App 最有洞见的数据,别藏」——有推迟数据时它顶上来;事件表 2026-08-21
    /// 建且不回填,冷启动恒 0,主线索退化为停滞天数,数据长出来自动接管)。
    /// 卡头挤时压主线索的优先级,不压标记——「这是你上次自己定的重点」比
    /// 停滞数字重要(plan-do-review 闭环,2026-08-25 口径不变)。
    private func cardHead(_ todo: TodoItemData) -> some View {
        HStack(spacing: WarmSpacing.xs) {
            Text(todo.category.displayName)
                .font(WarmFont.caption(12))
                .foregroundColor(WarmTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, WarmSpacing.sm)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                        .fill(WarmTheme.subtleControlBackground)
                )

            if state.lastPinnedIDs.contains(todo.id) {
                Label(String(localized: "review.flow.triage.last_pinned"), systemImage: "pin.fill")
                    .font(WarmFont.caption(12))
                    .foregroundColor(WarmTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, WarmSpacing.sm)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                            .fill(WarmTheme.subtleControlBackground)
                    )
            }

            Text(leadLabel(todo))
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(-1)
        }
    }

    /// 推迟时间轴:记下日 →(每次推迟一个节点)→ 现在,推迟次数高亮在右端。
    /// v3 拍板 6:零推迟**整块不渲染**——「一个点 + 一条线 + 一个圈」不携带
    /// 任何信息;「放了多久」由卡头 leadLabel(「记下 N 天了」)承载,不重复
    /// (tl_nodefer 键随删)。
    @ViewBuilder
    private func timeline(_ todo: TodoItemData) -> some View {
        let deferCount = state.insightContextValue?.deferCounts[todo.id] ?? 0
        if deferCount > 0 {
            let nodes = min(deferCount, Self.timelineNodeCap)
            VStack(alignment: .leading, spacing: WarmSpacing.xxs) {
                HStack(spacing: WarmSpacing.xs) {
                    Circle()
                        .fill(WarmTheme.textMuted)
                        .frame(width: 6, height: 6)

                    ForEach(0..<nodes, id: \.self) { _ in
                        timelineSegment
                        Circle()
                            .fill(WarmTheme.textMuted.opacity(0.45))
                            .frame(width: 6, height: 6)
                    }

                    timelineSegment

                    Circle()
                        .strokeBorder(WarmTheme.primaryText, lineWidth: 2)
                        .background(Circle().fill(WarmTheme.cardBackground))
                        .frame(width: 11, height: 11)
                }

                HStack {
                    // 记下日已在卡头展示,此处不重复;底行只承载右端推迟计数。
                    Spacer(minLength: WarmSpacing.xs)

                    Text(String(localized: "review.flow.triage.tl_deferred_\(deferCount)"))
                        .font(WarmFont.headline(11))
                        .foregroundColor(WarmTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var timelineSegment: some View {
        Rectangle()
            .fill(WarmTheme.rowHairline)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }

    /// 语音原文(创建这条任务时说的话)。无转写原文(键盘输入等)时整行隐藏;
    /// 不做假波形/假时长——真实数据只有文字。
    private func voiceQuote(_ todo: TodoItemData) -> String? {
        guard let raw = todo.rawTranscript?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private func quoteRow(_ quote: String) -> some View {
        HStack(alignment: .top, spacing: WarmSpacing.xs) {
            Image(systemName: "quote.opening")
                .font(.system(size: 13))
                .foregroundColor(WarmTheme.primaryText)

            Text(quote)
                .font(WarmFont.caption(12))
                .foregroundColor(WarmTheme.textMuted)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .padding(.top, WarmSpacing.xxs)
    }

    private func bornLabel(_ todo: TodoItemData) -> String {
        String(localized: "review.flow.triage.born_\(todo.createdAt.formatted(.dateTime.month().day()))")
    }

    /// 卡面主线索(2026-09-01 拍板):推迟次数 > 0 → 「已推迟 N 次」;
    /// 否则 → 停滞天数「记下 N 天了」(createdAt 立即可算,冷启动的主线索);
    /// 今天记的仍用「M月d日记下」——「记下 0 天」是噪音。
    private func leadLabel(_ todo: TodoItemData) -> String {
        let deferCount = state.insightContextValue?.deferCounts[todo.id] ?? 0
        if deferCount > 0 {
            return String(localized: "review.flow.triage.tl_deferred_\(deferCount)")
        }
        let days = TriageRanking.stagnationDays(of: todo, now: Date(), calendar: calendar)
        if days >= 1 {
            return String(localized: "review.flow.triage.born_days_\(days)")
        }
        return bornLabel(todo)
    }

    // MARK: 底部按钮 pad(位置 = 手势方向)

    /// 四钮同尺寸(v6 A2,推翻 v3 拍板 4 的「靠尺寸分层级」:统一 56pt,
    /// 层级靠颜色分——「不做了」红 `urgentText`,其余三个深灰 `ink`,
    /// 不再用 `primaryText`,浅色下它与红色太近)。标签不截断;
    /// AX 字号下排 2×2(先例 HomeSelectedDayListView)。
    @ViewBuilder
    private var pad: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: WarmSpacing.md) {
                    HStack(spacing: WarmSpacing.xl) {
                        padDropButton
                        padTodayButton
                    }
                    HStack(spacing: WarmSpacing.xl) {
                        padSplitButton
                        padKeepButton
                    }
                }
            } else {
                HStack(spacing: WarmSpacing.md) {
                    padDropButton
                    padTodayButton
                    padSplitButton
                    padKeepButton
                }
            }
        }
        .padding(.horizontal, WarmSpacing.lg)
    }

    private var padDropButton: some View {
        padRoundButton(
            icon: "xmark",
            label: String(localized: "review.flow.triage.action.drop"),
            color: WarmTheme.urgentText,
            id: "ReviewFlowTriageDrop"
        ) {
            if let top = state.deck.first, !isFlying { abandon(top) }
        }
    }

    private var padTodayButton: some View {
        padRoundButton(
            icon: "sun.max",
            label: String(localized: "review.flow.triage.action.today"),
            color: WarmTheme.ink,
            id: "ReviewFlowTriageToday"
        ) {
            if let top = state.deck.first, !isFlying { doToday(top) }
        }
    }

    private var padSplitButton: some View {
        padRoundButton(
            icon: LaterStepIcon.name,
            label: String(localized: "review.flow.triage.action.split"),
            color: WarmTheme.ink,
            id: "ReviewFlowTriageSplit"
        ) {
            if let top = state.deck.first, !isFlying { openSplit(top) }
        }
    }

    private var padKeepButton: some View {
        padRoundButton(
            icon: "arrow.right",
            label: String(localized: "review.flow.triage.action.keep"),
            color: WarmTheme.ink,
            id: "ReviewFlowTriageKeep"
        ) {
            if let top = state.deck.first, !isFlying { scheduleToNextWeek(top) }
        }
    }

    /// 圆钮(56pt 白底圆 + 图标 + 底部小标签;v6:四钮同尺寸,标签不截断)。
    private func padRoundButton(
        icon: String,
        label: String,
        color: Color,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 56, height: 56)
                    .background(
                        Circle()
                            .fill(WarmTheme.cardBackground)
                            .shadow(color: WarmTheme.shadowLight, radius: 8, x: 0, y: 3)
                    )
                    .flipsForRightToLeftLayoutDirection(true)

                Text(label)
                    .font(WarmFont.caption(11))
                    .foregroundColor(WarmTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: 决定落地

    /// 右滑/「排下周」:dueDate = 下周一(用户日起点),origin = .review——
    /// `insightContext` 的推迟计数排除 review origin,复盘排期不算推迟(§1.3)。
    private func scheduleToNextWeek(_ todo: TodoItemData) {
        let nextMonday = nextMondayStart()
        do {
            try store.updateFull(
                todo.id,
                update: detailUpdate(for: todo, dueDate: nextMonday),
                origin: .review
            )
            withAnimation(WarmAnimation.springBouncy) { state.markScheduled(todo) }
        } catch {
            onError(error)
        }
    }

    /// 「今天就做」:dueDate = 今天(用户日起点)。不提供 undo(拍板 7)。
    private func doToday(_ todo: TodoItemData) {
        let today = DayClock.startOfUserDay(for: Date(), calendar: calendar)
        do {
            try store.updateFull(
                todo.id,
                update: detailUpdate(for: todo, dueDate: today),
                origin: .review
            )
            withAnimation(WarmAnimation.springBouncy) { state.markToday(todo) }
            HapticFeedback.light()
        } catch {
            onError(error)
        }
    }

    /// 左滑/「不做了」:写 abandonedAt,不是 delete;仍在完成率分母(拍板 1)。
    private func abandon(_ todo: TodoItemData) {
        do {
            try store.abandon(todo.id)
            withAnimation(WarmAnimation.springBouncy) { state.markAbandoned(todo) }
        } catch {
            onError(error)
        }
    }

    /// 批量推「稍后」(拍板 3:复用「稍后」抽屉,不新增 somedayAt 终态)。
    /// 每条**三个字段一起清**:dueDate + timeBucket + dueHint——「稍后」的命中
    /// 条件是三者皆无信号;`hasTimeSignal` 不看 dueDate,只清日期的条目会落
    /// 「待定日期」(另一个照样催你选日期的抽屉),出口等于白做(docs v2
    /// 「批量出口的实现细节」)。`dueHint` 传空串不是 nil:nil 是保留原值。
    ///
    /// 部分失败补偿:逐条写库并累计成功条目,中途失败时**成功子集照常落地
    /// state**(快照 + 计数 + 出尾部,可整批撤销),失败条目留在尾部,错误
    /// 如实上报——「报错但前 N 条已静默生效、又无撤销路径」不可接受。
    /// 重推幂等(已清的再清是 no-op)。origin = .review:insightContext 的
    /// 推迟计数排除 review 来源,批量推后不记 deferred(推后不是推迟)。
    private func pushBatchToSomeday() {
        let batch = state.somedayBatchCandidates
        guard !batch.isEmpty else { return }
        var succeeded: [TodoItemData] = []
        do {
            for todo in batch {
                try store.updateFull(
                    todo.id,
                    update: TodoDetailUpdate(
                        title: todo.title,
                        detail: todo.detail,
                        category: nil,                      // nil = 保留原值
                        priority: nil,                      // nil = 保留原值
                        dueDate: nil,                       // nil = 清除日期
                        hasDueTime: false,
                        timeBucket: nil,                    // 清模糊时段
                        dueHint: "",                        // 空串 = 清除(nil 是保留)
                        recurrenceRule: todo.recurrenceRule // 卡堆口径恒 nil,原样回写
                    ),
                    origin: .review
                )
                succeeded.append(todo)
            }
            withAnimation(WarmAnimation.springBouncy) {
                state.markSomedayBatchExecuted(batch: batch)
            }
            HapticFeedback.success()
        } catch {
            if !succeeded.isEmpty {
                withAnimation(WarmAnimation.springBouncy) {
                    state.markSomedayBatchExecuted(batch: succeeded)
                }
            }
            onError(error)
        }
    }

    /// 整批撤销:按快照把 dueDate / hasDueTime / timeBucket / dueHint 原值写回
    /// (其余字段同值回写)。原值本就是空的字段,恢复后仍空——与清除语义闭环。
    /// state 只在全部写成功后更新,重复撤销无操作(快照一次性)。
    private func undoBatchSomeday() {
        guard let batch = state.somedayUndoSnapshot else { return }
        do {
            for todo in batch {
                try store.updateFull(
                    todo.id,
                    update: TodoDetailUpdate(
                        title: todo.title,
                        detail: todo.detail,
                        category: todo.category,
                        priority: todo.priority,
                        dueDate: todo.dueDate,
                        hasDueTime: todo.hasDueTime,
                        timeBucket: todo.timeBucket,
                        dueHint: todo.dueHint,
                        recurrenceRule: todo.recurrenceRule
                    ),
                    origin: .review
                )
            }
            withAnimation(WarmAnimation.springBouncy) { state.undoSomedayBatch() }
            HapticFeedback.light()
            onUndoToast(String(localized: "review.flow.triage.batch.undo_done"))
        } catch {
            onError(error)
        }
    }

    private func openSplit(_ todo: TodoItemData) {
        splitTarget = todo
        splitCandidates = []
        customFieldText = ""
        splitSource = .ai
        startSplitLoad(
            input: todo.title,
            locale: Locale(identifier: todo.localeIdentifier ?? Locale.current.identifier),
            wantsAlternative: false
        )
    }

    /// 发起候选加载。成功替换 AI 候选、保留手写行;失败置 failed(降级为手写路径,
    /// 拍板口径:AI 失败不弹错,「自己写一条」始终可用;失败明细在 service 层日志)。
    private func startSplitLoad(input: String, locale: Locale, wantsAlternative: Bool) {
        splitTask?.cancel()
        guard let splitter else {
            splitPhase = .failed
            return
        }
        // 5.1.1:没同意当前披露就不发标题(从旧版本升级的用户)。
        // 不在这里直接弹披露卡——拆小 sheet 正在弹出,两张 sheet 会抢位置;
        // 改为在 sheet 里放一个按钮,由用户点开。手写路照常可用。
        // 打开 / 换一批 / 说一句都经过本方法,这一处就管住全部发送。
        guard AppGroupConfig.aiConsentGranted() else {
            VoiceTodoLog.ui.info("review.split.ai_skipped reason=no_consent")
            splitPhase = ensureConsent == nil ? .failed : .needsConsent
            return
        }
        // loading 期间麦克风行会隐藏——若正在录音(如 ready 态下边录音边点「换一批」),
        // 先按用户取消收掉,否则录音失去 UI 挂在后台,只能等关 sheet 才停。
        if voiceInput?.isRecording == true {
            voiceInput?.cancelRecordingByUser()
        }
        splitPhase = .loading
        splitTask = Task { @MainActor in
            do {
                let steps = try await splitter.splitSteps(
                    for: input,
                    locale: locale,
                    wantsAlternative: wantsAlternative
                )
                guard !Task.isCancelled else { return }
                let customs = splitCandidates.filter(\.custom)
                splitCandidates = steps.map { SplitCandidate(text: $0, checked: true, custom: false) } + customs
                splitPhase = .ready
            } catch is CancellationError {
                return // 换目标/关 sheet/再次发起:新流程已接管,状态不动
            } catch {
                guard !Task.isCancelled else { return }
                splitPhase = .failed
            }
        }
    }

    /// 「说一句」完成:转写文本作为 split 输入按内容切条,替换 AI 候选(手写行保留)。
    private func adoptVoiceTranscript(_ transcript: String) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let target = splitTarget else { return }
        splitSource = .voice
        let locale = voiceInput?.currentLocale ?? Locale(identifier: target.localeIdentifier ?? Locale.current.identifier)
        startSplitLoad(input: trimmed, locale: locale, wantsAlternative: false)
    }

    private func addCustomCandidate() {
        let text = customFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        splitCandidates.append(SplitCandidate(text: text, checked: true, custom: true))
        customFieldText = ""
    }

    /// 已勾选且非空的候选标题(提交与按钮文案共用)。
    private var selectedSplitTitles: [String] {
        splitCandidates.compactMap { candidate in
            guard candidate.checked else { return nil }
            let text = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    /// 拆小提交:建 N 条 TodoItem(parentTodoId 指向原任务)+ 原任务 abandon +
    /// 记 split 事件——三步在 `TodoStore.splitTodo` 同事务落地。
    /// 2026-08-23 改版:条数动态(≥1 即可,旧版两条必填的闸门废除)。
    private func submitSplit(_ todo: TodoItemData) {
        let titles = selectedSplitTitles
        guard !titles.isEmpty else { return }
        splitTask?.cancel()
        do {
            let children = titles.map { title in
                TodoItemData(
                    title: title,
                    dueDate: todo.dueDate,
                    hasDueTime: todo.hasDueTime,
                    timeBucket: todo.timeBucket,
                    priority: todo.priority,
                    category: todo.category,
                    localeIdentifier: todo.localeIdentifier,
                    parentTodoId: todo.id
                )
            }
            try store.splitTodo(todo.id, children: children)
            withAnimation(WarmAnimation.springBouncy) { state.markSplit(todo) }
            HapticFeedback.success()
            splitTarget = nil
        } catch {
            // sheet 不关:输入保留,用户可重试或手动取消;错误如实呈现。
            onError(error)
        }
    }

    // MARK: 工具

    /// 从现有 todo 拼 full update(仅改 dueDate,其余字段原样回写)。
    private func detailUpdate(for todo: TodoItemData, dueDate: Date) -> TodoDetailUpdate {
        TodoDetailUpdate(
            title: todo.title,
            detail: todo.detail,
            category: todo.category,
            priority: todo.priority,
            dueDate: dueDate,
            hasDueTime: false,
            timeBucket: todo.timeBucket,
            dueHint: todo.dueHint,
            recurrenceRule: todo.recurrenceRule
        )
    }

    /// 下一个周一的用户日起点(「排进下周」的落点)。实现收口到
    /// `ReviewFlowState.nextMondayUserDayStart`(v4 批 1:洞察地板 A 的
    /// 「排下周」用同一落点,坐标系单一来源);`nextDate` 返回自然日 0 点,
    /// 抬用户日的坑见其注释。
    private func nextMondayStart() -> Date {
        ReviewFlowState.nextMondayUserDayStart(now: Date(), calendar: calendar) ?? Date()
    }

    // MARK: 拆小 sheet(2026-08-23 改版)

    /// 三通道冗余:① AI 候选(点选/可改/换一批) ② 说一句(转写自动切条)
    /// ③ 自己写一条(动态数量,可删)。至少选 1 条即可提交;AI 失败 → ②③ 兜底。
    private func splitSheet(_ todo: TodoItemData) -> some View {
        NavigationStack {
            ZStack {
                PaperTextureBackground()

                VStack(spacing: WarmSpacing.md) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: WarmSpacing.lg) {
                            splitOrigRow(todo)

                            switch splitPhase {
                            case .idle, .loading:
                                splitLoadingSection
                            case .ready:
                                splitCandidatesHeader
                            case .failed:
                                splitFailedNote
                            case .needsConsent:
                                splitConsentSection(todo)
                            }

                            if !splitCandidates.isEmpty {
                                splitRows
                            }

                            if let voiceInput, splitPhase != .loading {
                                ReviewMicRow(
                                    voiceInput: voiceInput,
                                    hint: String(localized: "review.flow.split.mic.hint"),
                                    onError: onError,
                                    onAdopt: { adoptVoiceTranscript($0) },
                                    ensureConsent: ensureConsent
                                )
                            }

                            splitCustomSection
                        }
                        .padding(.horizontal, WarmSpacing.lg)
                        .padding(.top, WarmSpacing.sm)
                        .padding(.bottom, WarmSpacing.lg)
                    }

                    splitSubmitRow(todo)
                }
            }
            .navigationTitle(String(localized: "review.flow.split.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "review.flow.split.cancel")) {
                        stopSplitSession()
                    }
                }
            }
            .onDisappear {
                stopSplitSession()
            }
            // E6 呈现镜像(第二层):拆小 sheet 本身占了复盘 cover 的 presenting
            // 上下文——cover 层镜像在这里也弹不出来,披露卡必须镜像到拆小内容
            // 里才能呈现(实验证实:拆小内容内镜像可正常弹出)。决议仍走
            // coordinator 统一出口。
            .sheet(isPresented: $coordinator.showAIConsent, onDismiss: {
                coordinator.handleAIConsentDismissed(granted: false)
            }) {
                AIConsentSheet()
                    .environmentObject(coordinator)
            }
            // toast 镜像(第二层):cover 层 toast 被拆小 sheet 遮挡,麦克风
            // 错误(S2)须在拆小内容里镜像才可见。
            .toast(
                message: coordinator.toastMessage,
                style: coordinator.toastStyle,
                isPresented: $coordinator.showToast,
                actionTitle: coordinator.toastActionTitle,
                action: coordinator.toastAction
            )
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("ReviewFlowSplitSheet")
    }

    /// 取消/关闭 sheet 时收尾:取消在途 AI 请求、停掉可能还在跑的录音。
    /// splitTarget 同步清空——SplitMicRow 的延迟采纳(onDisappear 后才跑的
    /// adoptVoiceTranscript)靠它拦截,否则会对已关闭的 sheet 多发一次拆小请求。
    private func stopSplitSession() {
        splitTask?.cancel()
        if voiceInput?.isRecording == true {
            voiceInput?.cancelRecordingByUser()
        }
        splitTarget = nil
    }

    /// 原任务行(引号 + 标题)。
    private func splitOrigRow(_ todo: TodoItemData) -> some View {
        HStack(alignment: .top, spacing: WarmSpacing.xs) {
            Image(systemName: "quote.opening")
                .font(.system(size: 14))
                .foregroundColor(WarmTheme.primaryText)
                .flipsForRightToLeftLayoutDirection(true)

            Text(todo.title)
                .font(WarmFont.headline(15))
                .foregroundColor(WarmTheme.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
    }

    private var splitLoadingSection: some View {
        VStack(alignment: .leading, spacing: WarmSpacing.sm) {
            Text(String(localized: "review.flow.split.loading"))
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                    .fill(WarmTheme.inputFieldBackground)
                    .frame(height: 44)
            }
        }
    }

    /// 候选区头:标题随来源变化(AI 候选 vs 按你说的切条)+ 换一批。
    private var splitCandidatesHeader: some View {
        HStack {
            Text(String(localized: splitSource == .ai
                ? "review.flow.split.candidates.title"
                : "review.flow.split.candidates.voice_title"))
                .font(WarmFont.headline(14))
                .foregroundColor(WarmTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)

            Spacer(minLength: WarmSpacing.xs)

            Button(String(localized: "review.flow.split.regen")) {
                guard let target = splitTarget else { return }
                splitSource = .ai
                startSplitLoad(
                    input: target.title,
                    locale: Locale(identifier: target.localeIdentifier ?? Locale.current.identifier),
                    wantsAlternative: true
                )
            }
            .font(WarmFont.caption(13))
            .foregroundColor(WarmTheme.primaryText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .buttonStyle(.plain)
        }
    }

    private var splitFailedNote: some View {
        Text(String(localized: "review.flow.split.failed"))
            .font(WarmFont.caption(13))
            .foregroundColor(WarmTheme.textSecondary)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 还没同意当前的 AI 处理说明:点按钮看说明,同意后接着拆;不同意就留在手写路。
    private func splitConsentSection(_ todo: TodoItemData) -> some View {
        VStack(alignment: .leading, spacing: WarmSpacing.xs) {
            Text(String(localized: "aiconsent.split.message"))
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(String(localized: "aiconsent.review_action")) {
                Task { @MainActor in
                    guard let ensureConsent, await ensureConsent() else { return }
                    // 看说明期间 sheet 可能已关或换了目标。
                    guard splitTarget?.id == todo.id, splitPhase == .needsConsent else { return }
                    startSplitLoad(
                        input: todo.title,
                        locale: Locale(identifier: todo.localeIdentifier ?? Locale.current.identifier),
                        wantsAlternative: false
                    )
                }
            }
            .font(WarmFont.headline(14))
            .foregroundColor(WarmTheme.primaryText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .buttonStyle(.plain)
            .padding(.vertical, WarmSpacing.xs)
            .accessibilityIdentifier("ReviewSplitConsentButton")
        }
    }

    /// 候选行列表(AI 候选 + 手写行混排;手写行带删除)。
    private var splitRows: some View {
        VStack(spacing: WarmSpacing.sm) {
            ForEach($splitCandidates) { $candidate in
                splitCandidateRow($candidate)
            }
        }
    }

    private func splitCandidateRow(_ candidate: Binding<SplitCandidate>) -> some View {
        HStack(spacing: WarmSpacing.sm) {
            Button {
                candidate.wrappedValue.checked.toggle()
                HapticFeedback.selection()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            candidate.wrappedValue.checked ? WarmTheme.primary : WarmTheme.divider,
                            lineWidth: 2
                        )
                        .background(
                            Circle().fill(candidate.wrappedValue.checked ? WarmTheme.primary : .clear)
                        )
                    if candidate.wrappedValue.checked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 22, height: 22)
                .animation(WarmAnimation.springStandard, value: candidate.wrappedValue.checked)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: candidate.wrappedValue.checked
                ? "review.flow.split.a11y.deselect"
                : "review.flow.split.a11y.select"))

            // 同详情页标题/备注:原生 TextField(axis: .vertical) 在编辑期重渲染
            // (每次按键写 splitCandidates @State → 整步视图重算)会重铺文本、光标
            // 跳末尾。FocusableTextView 编辑期不回写 .text,选区保留(含 IME 守卫)。
            // 字体对齐 WarmFont.body(15):Avenir Next medium = AvenirNext-Medium(默认)。
            // 文字颜色随勾选态切换:textColor 支持动态值(updateUIView 对比同步)。
            // 原生版 lineLimit(1...2) 的封顶改为 autoHeight 随内容增高,长候选全文可见。
            FocusableTextView(
                text: candidate.text,
                fontSize: 15,
                accessibilityIdentifier: "ReviewSplitCandidateField",
                autoFocusOnAttach: false,
                autoHeight: true,
                textColor: candidate.wrappedValue.checked
                    ? UIColor(WarmTheme.textPrimary)
                    : UIColor(WarmTheme.textMuted)
            )
            .padding(WarmSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                    .fill(WarmTheme.inputFieldBackground)
            )

            if candidate.wrappedValue.custom {
                Button {
                    splitCandidates.removeAll { $0.id == candidate.wrappedValue.id }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(WarmTheme.textMuted)
                        .padding(WarmSpacing.xs)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "review.flow.split.a11y.delete"))
            }
        }
    }

    private var splitCustomSection: some View {
        VStack(alignment: .leading, spacing: WarmSpacing.sm) {
            Text(String(localized: "review.flow.split.custom.title"))
                .font(WarmFont.headline(14))
                .foregroundColor(WarmTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            HStack(spacing: WarmSpacing.sm) {
                TextField(
                    String(localized: "review.flow.split.custom.placeholder"),
                    text: $customFieldText
                )
                .font(WarmFont.body(15))
                .foregroundColor(WarmTheme.textPrimary)
                .lineLimit(1)
                .padding(WarmSpacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                        .fill(WarmTheme.inputFieldBackground)
                )
                .onSubmit { addCustomCandidate() }

                Button {
                    addCustomCandidate()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(WarmTheme.primaryText)
                        .frame(width: 42, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: WarmRadius.chip, style: .continuous)
                                .fill(WarmTheme.subtleControlBackground)
                        )
                }
                .buttonStyle(.plain)
                .disabled(customFieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(String(localized: "review.flow.split.custom.add"))
            }
        }
    }

    /// 提交行:实时报数「拆成 N 条」;0 条时禁用并说明「至少选一条」。
    private func splitSubmitRow(_ todo: TodoItemData) -> some View {
        let count = selectedSplitTitles.count
        return Button {
            submitSplit(todo)
        } label: {
            Text(String(localized: count > 0
                ? "review.flow.split.submit_\(count)"
                : "review.flow.split.submit_disabled"))
                .font(WarmFont.headline(15))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: WarmSize.touch)
                .background(
                    Capsule().fill(count > 0 ? WarmTheme.primary : WarmTheme.divider)
                )
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .padding(.horizontal, WarmSpacing.lg)
    }
}

// MARK: - 拆小 sheet 数据类型

/// 候选加载状态。failed = AI/网络失败 → 降级为「自己写一条」路径(拍板:失败降级手写)。
enum SplitPhase {
    case idle
    case loading
    case ready
    case failed
    /// 没同意当前的 AI 处理说明,标题没有发出去。
    case needsConsent
}

/// 候选来源:ai = 打开/换一批;voice = 「说一句」切条(候选区标题文案不同)。
enum SplitSource {
    case ai
    case voice
}

/// 一条候选步骤。custom = 用户手写(带删除按钮;换候选/语音切条时保留)。
struct SplitCandidate: Identifiable {
    let id = UUID()
    var text: String
    var checked: Bool
    let custom: Bool
}

/// sheet 内「说一句」行(2026-08-23 拆小改版):复用全局 `VoiceInputProtocol` 实例。
/// 说完(手动停 / 静音自动停)把本次转写交给 `onAdopt` 切条;取消不留痕。
/// 转写走本地 SFSpeechRecognizer,不经代理、不耗 AI 额度(与首页录音同一成本结构)。
///
/// 观察方式:手写订阅三个 Publisher 镜像进 @State——`any VoiceInputProtocol`
/// 存在类型满足不了 `@ObservedObject` 的泛型约束(Swift 限制),协议已把状态
/// 全部暴露为 Publisher,镜像订阅是等价且唯一干净的路。
/// 注意:录音只能在真机验证(CLAUDE.md 模拟器限制)。

// MARK: - 首页过期汇总:逐张处理(2026-12)

/// 今日页横幅「之前还有 N 件没做完 · 处理」打开的卡堆。**直接复用**复盘第 2 步
/// (`ReviewStepTriage`):同样的四个出口(今天就做 / 拆小 / 排下周 / 不做了)、
/// 同样的写库与撤销口径,只是卡堆只装首页传进来的这几条(最近 7 天的过期任务,
/// 见 `HomeCalendarState.overdueTodos`),不走复盘的其余步骤,也不写复盘会话。
///
/// 呈现镜像与 `ReviewFlowView` 同理:根级 toast overlay 和 AI 同意 sheet 都被本 sheet
/// 遮住,不镜像的话撤销条 / 存储错误 / 「拆小」里的麦克风同意卡都看不到。
struct OverdueCatchUpSheet: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    let store: any ReviewFlowStore
    var splitter: (any TodoSplitterProtocol)? = nil
    var voiceInput: (any VoiceInputProtocol)? = nil

    /// `@State`:sheet 的 content 闭包随父视图 body 重评估会重建本视图,
    /// 卡堆进度不能跟着重置(同 ReviewFlowView.state 的理由)。
    @State private var state: ReviewFlowState

    init(
        todos: [TodoItemData],
        store: any ReviewFlowStore,
        splitter: (any TodoSplitterProtocol)? = nil,
        voiceInput: (any VoiceInputProtocol)? = nil
    ) {
        self.store = store
        self.splitter = splitter
        self.voiceInput = voiceInput
        _state = State(initialValue: ReviewFlowState(todos: todos))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperTextureBackground()
                ReviewStepTriage(
                    state: state,
                    store: store,
                    onError: { error in
                        VoiceTodoLog.coordinator.error("home.overdue_catchup.store_op.failed error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                        coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
                    },
                    onUndoToast: { coordinator.showToast(message: $0, style: .info) },
                    splitter: splitter,
                    voiceInput: voiceInput,
                    ensureConsent: { await coordinator.ensureAIConsent() }
                )
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "home.popover.done")) { dismiss() }
                        .accessibilityIdentifier("OverdueCatchUpDone")
                }
            }
        }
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
    }
}
