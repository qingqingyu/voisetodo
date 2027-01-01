import SwiftUI

/// 日历页标题右边的便利贴:「N 件没做完 / 移到今天 ›」。点它打开清单,点右上角 × 今天收起。
/// 不换行,整张的宽度就是文字宽度;放不放得下由调用方的 ViewThatFits 判断。
/// 字号在任何系统字号下都保持设计大小:`captionFixed / headlineFixed` 在普通档位不缩放,但 AX 档位
/// 实测仍会放大 ~1.75×(贴纸 102×54 → 177×95,× 点击区被顶进状态栏基本点不到),所以整张贴纸的
/// Dynamic Type 上限锁在默认档 `.large`(用户 2027-01-01 拍板;实测见
/// docs/overdue-sticky-note-results.md §4 第 7 行)。
struct OverdueNoteView: View {
    /// 存「哪天收起的」。HomeView 是泛型,不能有静态存储属性,所以键放在这里。
    static let hiddenDayKey = "overdueNoteHiddenDay"

    let count: Int
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: String(localized: "home.overdue.note.count"), count))
                    .font(WarmFont.captionFixed(12))
                    .foregroundColor(WarmTheme.textSecondary)
                HStack(spacing: 3) {
                    Text(String(localized: "card.menu.move_to_today"))
                        .font(WarmFont.headlineFixed(13.5).weight(.bold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .flipsForRightToLeftLayoutDirection(true)
                        .accessibilityHidden(true)
                }
                .foregroundColor(WarmTheme.textPrimary)
            }
            .fixedSize()
            .padding(.leading, 12)
            .padding(.trailing, 22)   // 右边多留一截,文字不碰 ×
            .padding(.top, 7)
            .padding(.bottom, 8)
            .background(paper)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "home.overdue.note.hint"))
        .accessibilityIdentifier("OverdueNote")   // 必须写在 overlay 前面,否则会盖掉 × 自己的
        .overlay(alignment: .topTrailing) { dismissButton }
        .rotationEffect(.degrees(-1.5))
        // 字号上限锁在默认档(见类型注释)。
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private var paper: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(WarmTheme.stickyNote)
            .shadow(color: Color(hex: "1E2A3A").opacity(0.12), radius: 0.5, y: 1)
            .shadow(color: Color(hex: "1E2A3A").opacity(0.18), radius: 7, y: 6)
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(WarmTheme.textSecondary)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(WarmTheme.cardBackground)
                        .shadow(color: Color(hex: "1E2A3A").opacity(0.28), radius: 2, y: 1)
                )
                .frame(width: WarmSize.touch, height: WarmSize.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 点击区 44×44,以便利贴的右上角为中心。
        .padding([.top, .trailing], -WarmSize.touch / 2)
        .accessibilityLabel(String(localized: "home.overdue.note.dismiss"))
        .accessibilityIdentifier("OverdueNoteDismiss")
    }
}
