import SwiftUI

/// 底部语音 FAB——app 的签名按钮，独占底部中央。
///
/// 设计变更（2026-07-12）：
/// 之前是"三个玻璃件并排（Today tab + FAB + Calendar tab）"——导航和动作平级排放，
/// 心智上别扭（列表/日历是"导航"，麦克风是"动作"，不该并列）。
///
/// 现在导航移到头部（下划线切换器），底部只留一个大麦克风：
/// - 72pt 直径（2026-07 从 68 调到 72，配合外发光圈提升显眼度），是画面的焦点
/// - 轻微呼吸动画（scale 0.97↔1.03，3s 周期）让按钮"活着"
/// - tint 加重到 primaryDark + primary 描边，防浅背景洗白
/// - 柔和外发光圈（比按钮大 28pt 的模糊 primary 圆），营造「主操作锚点」感
///
/// "动作只有一个，就让它孤独而显眼。"——方案一的核心原则。
struct VoiceFAB: View {
    let isDisabled: Bool
    let onTap: () -> Void
    /// 按钮直径。今日 tab 用默认 `WarmSize.fab`(72,主输入入口);
    /// 日历 tab 传 `WarmSize.fabCompact`(56,网格是主体,按钮让位,
    /// docs/home-header-compact-task.md §2.3)。底边位置不随直径变
    /// (光晕对称外溢 + 底部 padding 不变),只有中心上移。
    var diameter: CGFloat = WarmSize.fab

    @State private var breathing = false
    /// 动效减弱时关掉尺寸切换动画(切换仍瞬时生效)。呼吸动画是既有豁免;
    /// 本动画是用户触发的形变,按项目 motionAnim 惯例门控。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // ZStack 让光晕参与 layout frame:safeAreaInset 按整体尺寸占地,
        // 列表被挤到光晕上方,不再被盖。
        // 之前用 .background 挂光晕,layout frame 只算按钮 72pt,光晕溢出 28pt 不被 safeAreaInset
        // 算入 → 列表可视区伸进光晕区,最后一张卡片底部被盖(用户真机反馈)。
        ZStack {
            // 光晕(底层,显式定义 layout size)
            // allowsHitTesting(false) 防止光晕拦截按钮外的 tap。
            // disabled 时光晕 opacity 0.22 → 0.1,与按钮本体的 0.55 opacity 协调(明显变暗但不消失)。
            Circle()
                .fill(WarmTheme.primary.opacity(isDisabled ? 0.1 : 0.22))
                .frame(width: diameter + WarmSize.fabHaloOverflow * 2,
                       height: diameter + WarmSize.fabHaloOverflow * 2)
                .blur(radius: 16)
                .allowsHitTesting(false)

            // 按钮(居中浮在光晕上)
            // scaleEffect 只作用于按钮 → 呼吸时光晕稳定不跟着缩放。
            Button(action: onTap) {
                Image(systemName: "mic.fill")
                    // 图标随直径等比缩放(56pt 时约 22pt),保持 72pt 时的视觉占比。
                    .font(.system(size: 28 * diameter / WarmSize.fab))
                    .foregroundStyle(.white)
                    .frame(width: diameter, height: diameter)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(WarmTheme.primaryDark).interactive(), in: .circle)
            .overlay(
                Circle()
                    .stroke(WarmTheme.primary, lineWidth: 1.5)
            )
            .opacity(isDisabled ? 0.55 : 1)
            .scaleEffect(breathing ? 1.03 : 0.97)
            .animation(.easeInOut(duration: 3.0).repeatForever(autoreverses: true), value: breathing)
            .onAppear { breathing = true }
            .disabled(isDisabled)
        }
        // 尺寸切换(切 tab 72↔56)自带动画,不依赖调用方有没有包 withAnimation:
        // 新增成功 toast 的「去看看」直接赋值 selectedBottomTab = .calendar,没有动画。
        .animation(reduceMotion ? nil : WarmAnimation.springFast, value: diameter)
        .frame(maxWidth: .infinity)
        .padding(.bottom, WarmSpacing.md)
        .accessibilityIdentifier("RecordFAB")
        .accessibilityLabel(String(localized: "panel.fab.record"))
    }
}

/// 视图切换类型（保留枚举——selectedBottomTab 仍用它控制头部 + 内容区）
enum BottomTab: Hashable {
    case today
    case calendar

    var accessibilityIdentifier: String {
        switch self {
        case .today:
            return "TodayTabButton"
        case .calendar:
            return "CalendarTabButton"
        }
    }
}

#Preview {
    VStack {
        Spacer()
        VoiceFAB(isDisabled: false, onTap: {})
    }
    .background(WarmTheme.background)
}
