import SwiftUI
import UIKit

/// 「拆小」的图标。右滑、长按菜单、步骤小字和复盘共用一个。
enum LaterStepIcon {
    static let name = "list.bullet.indent"

    /// 滑动按钮专用。系统会把滑动按钮里的符号图标一律变成白色,
    /// 所以把颜色画进图里(`.alwaysOriginal`)。
    static let swipe: UIImage = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        guard let symbol = UIImage(systemName: name, withConfiguration: configuration) else {
            assertionFailure("系统符号不存在:\(name)")
            return UIImage()
        }
        return symbol.withTintColor(UIColor(WarmTheme.primaryText), renderingMode: .alwaysOriginal)
    }()
}

/// 稍后列表里展开的那一件。同一时间只展开一件。
@MainActor
@Observable
final class LaterStepSession {
    enum Phase {
        case loading, failed, ready
    }

    private(set) var openID: UUID?
    private(set) var phase: Phase = .ready
    /// 选中的步骤在 `LaterStepPlan.steps` 里的位置。
    var selectedIndex = 0

    @ObservationIgnored private var task: Task<Void, Never>?

    /// 已经拆过,直接展开。
    func open(_ id: UUID, selecting index: Int) {
        task?.cancel()
        withAnimation(WarmAnimation.springStandard) {
            openID = id
            phase = .ready
            selectedIndex = index
        }
    }

    /// 展开并等拆步结果。
    /// - Parameter request: 拆好并存库后返回 true;用户没同意 AI 处理返回 false(收起)。
    func load(_ id: UUID, request: @escaping @MainActor () async throws -> Bool) {
        task?.cancel()
        withAnimation(WarmAnimation.springStandard) {
            openID = id
            phase = .loading
        }
        task = Task { [weak self] in
            do {
                let isReady = try await request()
                guard !Task.isCancelled, let self else { return }
                if isReady {
                    self.open(id, selecting: 0)
                } else {
                    self.close()
                }
            } catch {
                // 收起或换了一件:新的状态已经接管。
                guard !Task.isCancelled, let self else { return }
                VoiceTodoLog.ui.error("home.later_step.split_failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
                withAnimation(WarmAnimation.springStandard) { self.phase = .failed }
            }
        }
    }

    func close() {
        task?.cancel()
        withAnimation(WarmAnimation.springStandard) { openID = nil }
    }
}

/// 列表需要的「拆小」数据和动作,由 HomeView 打包传入。
struct LaterStepActions {
    let session: LaterStepSession
    /// 步骤任务第二行「原任务 · 1/3」。
    let badges: [UUID: LaterStepBadge]
    /// 右滑 / 长按「拆小」:没展开就展开,已展开就收起。
    let toggle: (TodoItemData) -> Void
    /// 重新拆。`true` = 换一批。
    let split: (TodoItemData, Bool) -> Void
    /// 拿第几步进今天。
    let take: (TodoItemData, Int) -> Void
    /// 已经够小的,整件挪到今天。
    let moveToToday: (TodoItemData) -> Void
}

/// 任务下面就地展开的几步。和任务卡片在同一个 List 行里:
/// `ForEach` 多出一行会让「稍后」拖拽排序的下标错位。
struct LaterStepPanel: View {
    let todo: TodoItemData
    let actions: LaterStepActions

    private var session: LaterStepSession { actions.session }

    var body: some View {
        VStack(alignment: .leading, spacing: WarmSpacing.xs) {
            switch session.phase {
            case .loading:
                HStack(spacing: WarmSpacing.xs) {
                    ProgressView().controlSize(.small)
                    message(String(localized: "review.flow.split.loading"))
                }
                buttons { collapseButton }
            case .failed:
                message(String(localized: "later.step.failed"))
                buttons {
                    primaryButton(String(localized: "common.retry"), id: "LaterStepRetry") {
                        actions.split(todo, false)
                    }
                    collapseButton
                }
            case .ready:
                if let plan = LaterStepPlan(raw: todo.stepPlanRaw) {
                    if plan.isSmall {
                        smallContent
                    } else {
                        stepsContent(plan)
                    }
                }
            }
        }
        .padding(.leading, WarmSize.rowContentLeading)
        .padding(.trailing, WarmSpacing.md)
        .padding(.bottom, WarmSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("LaterStepPanel")
    }

    @ViewBuilder
    private var smallContent: some View {
        message(String(localized: "later.step.small"))
        buttons {
            primaryButton(String(localized: "review.flow.triage.action.today"), id: "LaterStepSmallToday") {
                actions.moveToToday(todo)
            }
            collapseButton
        }
    }

    @ViewBuilder
    private func stepsContent(_ plan: LaterStepPlan) -> some View {
        let started = plan.doneCount > 0
        let remaining = plan.steps.count - plan.doneCount
        message(String(
            format: String(localized: started ? "later.step.remaining" : "later.step.header"),
            remaining
        ))
        VStack(spacing: WarmSpacing.xxs) {
            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                if !step.isDone {
                    stepRow(step.title, index: index)
                }
            }
        }
        buttons {
            primaryButton(String(localized: "later.step.take"), id: "LaterStepTake") {
                actions.take(todo, session.selectedIndex)
            }
            // 做过一步以后不给换:换一批等于重来,会丢掉进度。
            if !started {
                secondaryButton(String(localized: "review.flow.split.regen"), id: "LaterStepRegenerate") {
                    actions.split(todo, true)
                }
            }
            collapseButton
        }
    }

    private func stepRow(_ title: String, index: Int) -> some View {
        let isSelected = session.selectedIndex == index
        return Button {
            HapticFeedback.light()
            session.selectedIndex = index
        } label: {
            HStack(spacing: WarmSpacing.xs) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 17))
                    .foregroundColor(isSelected ? WarmTheme.primaryText : WarmTheme.sketch)
                Text(title)
                    .font(WarmFont.body(15))
                    .foregroundColor(WarmTheme.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WarmSpacing.xs)
            .padding(.vertical, WarmSpacing.xxs)
            .frame(minHeight: WarmSize.touch)
            .background(
                RoundedRectangle(cornerRadius: WarmRadius.card)
                    .fill(isSelected ? WarmTheme.primaryTint : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("LaterStepOption_\(index)")
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(WarmFont.caption(13))
            .foregroundColor(WarmTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 一行放不下(大字号 / 长语言)就竖排,不截断。
    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: WarmSpacing.sm) { content }
            VStack(alignment: .leading, spacing: WarmSpacing.xxs) { content }
        }
    }

    private var collapseButton: some View {
        secondaryButton(String(localized: "confirm.collapse"), id: "LaterStepCollapse") {
            session.close()
        }
    }

    private func primaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticFeedback.light()
            action()
        } label: {
            Text(title)
                .font(WarmFont.headline(15))
                .foregroundColor(.white)
                .padding(.horizontal, WarmSpacing.md)
                .frame(minHeight: WarmSize.secondaryHit)
                .background(Capsule().fill(WarmTheme.ctaFill))
                .frame(minHeight: WarmSize.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func secondaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(WarmFont.caption(13))
                .foregroundColor(WarmTheme.textSecondary)
                .padding(.horizontal, WarmSpacing.xxs)
                .frame(minHeight: WarmSize.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
