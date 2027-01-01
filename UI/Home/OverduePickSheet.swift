import SwiftUI

/// 点开便利贴那一刻的任务快照:任务分组,加上那一刻的「语义今天」(判「今年」用,与首页同源)。
struct OverduePick: Identifiable {
    let id = UUID()
    let groups: HomeCalendarState.OverdueGroups
    let today: Date
}

struct OverduePickSheet: View {
    let groups: HomeCalendarState.OverdueGroups
    let calendar: Calendar
    /// 打开那一刻的语义今天(HomeView.semanticToday)。更早那组的日期判「今年」用它,不用 Date():
    /// 两者在 1 月 1 日 0 点到 startHour 之间不一样,用 Date() 会给去年的日子多带年份。
    let today: Date
    /// 按清单里的先后给出勾选的 id。收起清单、写库都由调用方做。
    let onSubmit: ([UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID>

    init(
        groups: HomeCalendarState.OverdueGroups,
        calendar: Calendar,
        today: Date,
        onSubmit: @escaping ([UUID]) -> Void
    ) {
        self.groups = groups
        self.calendar = calendar
        self.today = today
        self.onSubmit = onSubmit
        _picked = State(initialValue: Set(groups.recent.map(\.id)))
    }

    /// 最近一组按天分节,新的日子在上;同一天里保持传入的先后(最早的在前)。
    private var recentSections: [HomeCalendarState.OverdueDaySection] {
        HomeCalendarState.overdueDaySections(groups.recent, calendar: calendar)
    }

    /// 更早一组也先按天分节再摊平,保证新的在上。传入是升序,直接平铺会把最老的排到最上面。
    private var olderRows: [TodoItemData] {
        HomeCalendarState.overdueDaySections(groups.older, calendar: calendar).flatMap(\.todos)
    }

    /// 清单里的先后:最近一组 → 更早一组。勾选是 Set,交出去时要按这个顺序排。
    private var listOrder: [UUID] {
        recentSections.flatMap(\.todos).map(\.id) + olderRows.map(\.id)
    }

    var body: some View {
        // 只算一次:下面 4 处引用(含 ForEach 行闭包里的 `older.last`),计算属性会在每次 body 重算时
        // 逐处重新分组 + 排序,而 picked 每点一行就触发一次重算。
        let older = olderRows
        return VStack(spacing: 0) {
            titleRow

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(recentSections) { section in
                        sectionHeader(
                            Text(section.day, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                            count: section.todos.count
                        )
                        card {
                            ForEach(section.todos) { todo in
                                row(todo, showsDate: false, showsHairline: section.todos.last?.id != todo.id)
                            }
                        }
                    }
                    if !older.isEmpty {
                        sectionHeader(Text(String(localized: "home.overdue.pick.older")), count: older.count)
                        card {
                            ForEach(older) { todo in
                                row(todo, showsDate: true, showsHairline: older.last?.id != todo.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, WarmSpacing.md)
                .padding(.bottom, WarmSpacing.md)
            }
        }
        .background(WarmTheme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 标题行

    /// 左「移到今天」19 粗体,右 × 图标 14(点击区 44×44)。内边距照原型 6 / 12 / 2 / 20。
    private var titleRow: some View {
        HStack(alignment: .center) {
            Text(String(localized: "card.menu.move_to_today"))
                .font(WarmFont.headline(19).weight(.bold))
                .foregroundColor(WarmTheme.textPrimary)
                // 标题是主要文本:先拿够宽度(规则 3);放不下先缩字不换行(规则 1)——
                // 320pt 宽 + AX 档位下英文 "Move to today" 会超出 × 左侧的可用宽。
                .layoutPriority(1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(WarmTheme.textSecondary)
                    .frame(width: WarmSize.touch, height: WarmSize.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "panel.close"))
            .accessibilityIdentifier("OverduePickClose")
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .padding(.leading, WarmSpacing.lg)
        .padding(.trailing, WarmSpacing.sm)
    }

    // MARK: - 分节标题与卡片

    /// 日期标题:左日期(或「7 天以前」),右件数;13 号半粗 textSecondary;上 14 下 6 左右 4。
    private func sectionHeader(_ title: Text, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            title
                .layoutPriority(1)
            Spacer(minLength: WarmSpacing.sm)
            Text(count, format: .number)
        }
        .font(WarmFont.headline(13))
        .foregroundColor(WarmTheme.textSecondary)
        // 日期随 locale 变长(en "Wed, Dec 30"),大字号下放不下先缩字不换行(规则 1)。
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .padding(.horizontal, WarmSpacing.xxs)
        // 日期和件数合成一个标题元素读出来(「12月30日周三, 6」)。不合并的话 .isHeader 会下发给
        // 两个 Text,转子里多出一个裸件数标题。
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// 每组一张白卡:圆角 16,行间发丝线由各行自绘(最后一行不画)。
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity)
        .background(WarmTheme.cardBackground, in: RoundedRectangle(cornerRadius: WarmRadius.section))
    }

    // MARK: - 行

    /// 整行可点。最少 48 高,内边距上下 8、左右 16,间隔 12。更早那组多一个日期(分类点左边)。
    private func row(_ todo: TodoItemData, showsDate: Bool, showsHairline: Bool) -> some View {
        let isOn = picked.contains(todo.id)
        return Button {
            toggle(todo.id)
        } label: {
            // 标题是唯一可伸缩的子视图,拿剩余宽度(放不下就换行);勾选圈 / 日期 / 分类点都是定宽,
            // HStack 先给定宽的分配,再轮到标题。**不给标题 layoutPriority(1)**:那样标题会先吃光
            // 剩余宽度,右边的日期 Text 被压成 0 宽、逐字竖排(实测行撑到 113pt);长标题换行时
            // 同样会把分类点顶出卡片。参照 CalendarImportView.eventRow 的只是「标题 maxWidth: .infinity
            // 当唯一可伸缩项」——它那边的 layoutPriority(1) 是对右侧勾选图标的纵向优先,这里不照搬;
            // 它的 lineLimit(2) 也不照搬(任务书要求换行不截断)。
            HStack(spacing: WarmSpacing.sm) {
                checkCircle(isOn: isOn)
                Text(todo.title)
                    .font(WarmFont.body(15))
                    .foregroundColor(WarmTheme.textPrimary)
                    // 放不下就换行,不截断:横向自由、纵向按内容撑满,不给 HStack 压成「…」的机会。
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsDate {
                    Text(olderDateText(todo.dueDate))
                        .font(WarmFont.caption(12))
                        .foregroundColor(WarmTheme.textSecondary)
                        .fixedSize()
                }
                Circle()
                    .fill(WarmTheme.color(for: todo.category))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, WarmSpacing.xs)
            .padding(.horizontal, WarmSpacing.md)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if showsHairline {
                Rectangle()
                    .fill(WarmTheme.rowHairline)
                    // 0.5pt 而不是 1pt:同 GroupedCardRow,1pt 在 3x 屏上读起来像"切割"。
                    .frame(height: 0.5)
            }
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("OverduePickRow_\(todo.id.uuidString)")
    }

    /// 勾选圈 22:没勾是 1.5 粗 textMuted 的圈,勾了是 ink 底 + 白勾 12。
    private func checkCircle(isOn: Bool) -> some View {
        ZStack {
            if isOn {
                Circle().fill(WarmTheme.ink)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
            } else {
                Circle()
                    .strokeBorder(WarmTheme.textMuted, lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    /// 更早那行的日期:「12月30日」,不是今年的加年份。「今年」按打开那一刻的语义今天判。
    private func olderDateText(_ date: Date?) -> String {
        guard let date else { return "" }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: today, toGranularity: .year) {
            style = style.year()
        }
        return date.formatted(style)
    }

    private func toggle(_ id: UUID) {
        if picked.contains(id) {
            picked.remove(id)
        } else {
            picked.insert(id)
        }
    }

    // MARK: - 底部按钮

    /// 上面一条细线;高 52 的 ink 胶囊,16 号粗体浅色字。没勾时透明度 35%、点不了。
    /// 底边交给安全区(safeAreaInset 内容自动避开 home indicator),对应原型 34pt 底边距。
    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(WarmTheme.rowHairline)
                .frame(height: 0.5)
            submitButton
                .padding(.horizontal, WarmSpacing.md)
                .padding(.top, 10)
        }
        .background(WarmTheme.background)
    }

    private var submitButton: some View {
        let count = picked.count
        let title = count > 0
            ? String(format: String(localized: "home.overdue.pick.submit"), count)
            : String(localized: "home.overdue.pick.none")
        return Button {
            onSubmit(listOrder.filter { picked.contains($0) })
        } label: {
            Text(title)
                .font(WarmFont.headline(16).weight(.bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, WarmSpacing.md)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Capsule().fill(WarmTheme.ink))
                .opacity(count > 0 ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .accessibilityIdentifier("OverduePickSubmit")
    }
}
