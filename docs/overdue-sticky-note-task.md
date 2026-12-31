# 任务书：日历页便利贴，把之前没做完的移到今天

> 2026-12-31 起草。状态：**用户看过原型，同意照它做。代码还没开始写。**
> 原型：`docs/prototypes/overdue-sticky-note.html`，用浏览器打开就能点。外观和操作以它为准；和本文不一样的地方，以本文为准。
> 代码基线：`main` @ `9f6f1c3`。下文行号按这个版本，动手时先按符号名找。
>
> §0 是给你看的。§1 以后是写代码时照着做的。

---

## 0. 先看这里

### 0.1 做完以后你会看到

1. **日历页月份的右边，落下一张黄色便利贴。** 写着「11 件没做完 / 移到今天 ›」，只数最近 7 天的。
2. **点它，弹出清单。** 这 11 件已经勾好。更早的排在最下面，没勾。不想移的点掉。
3. **点底部「把 11 件移到今天」。** 清单收起，任务出现在今天。顶部的提示带「撤销」，停 4 秒。
4. **不想要，点右上角的叉。** 今天不再出现。明天还有没做完的，它再回来。

### 0.2 原型里没有、我先替你定的事

不同意哪条，直接说。

| 我先这样定 | 原因和代价 |
|---|---|
| 地方不够时，旁边的「Pro · 2/100」先缩成「Pro」 | 窄一点的手机，或者用量到了两位数时会这样。点它照样能看到用量 |
| 只在看本月（收成一周时是本周）的时候出现 | 翻到别的月份，那个位置要放返回箭头。代价：App 一直没关又跨了月，日历会停在上个月，要切一下页面，便利贴才出现 |
| 屏幕特别窄，或者系统字号开到最大几档时，不出现 | 放不下。今日页的「之前还有 N 件没做完」照旧，不会漏 |
| 有一件没移成功，便利贴就留着 | 可以再点一次。已经移过去的不退回 |
| 「长按任务可以改期」那条只出一次的提示，等便利贴不在时再出 | 两个叠在一起看不清 |

### 0.3 第一版先不做

- 点一下直接全移。要先勾再移，免得今天堆满。
- 今日页不放便利贴，那里已经有一条同样的提示。
- 不自动顺延，不推送通知。
- 重复任务不算没做完。

### 0.4 顺序

| 提交 | 内容 | 你能看到什么 |
|---|---|---|
| 0 | 让现在的代码先能编译、能跑测试 | **装上就能用拖动和长按改日期**（12 月 25 日写好的，还没编译过） |
| 1 | 过期任务分成「最近 7 天」和「更早」 | 看不到变化 |
| 2 | 便利贴、清单、移动、撤销 | **到这里就能用了** |
| 3 | 界面测试、截图、结果文档 | 截图 |

---

## 执行方式

- 需要 Mac、Xcode 26 和 `xcodegen`。上次用的是 Xcode 26.6、iOS 26.5 模拟器。
- 从 `origin/claude/modest-galileo-u7m2g2` 开新分支 `task/overdue-sticky-note`。前者就是 `main` 加上原型和本文，没有代码改动。
- 只推 `task/overdue-sticky-note`。不合并进 `main`，不开 PR。
- 每个提交都要能单独编译。没在模拟器上跑过的，提交标题末尾写「（未验证）」。
- **某一条做不到，或者和代码对不上时，不要自己换方案**：停下来，写清楚卡在哪、实测数据是多少。

---

## 1. 规则

### 1.1 哪些任务算没做完

和今日页那条横幅同一套口径，共用一个函数：

- 没完成、没放弃、识别成功（`.parsed`）、不是重复任务，而且日期在今天之前。
- 跨天的日程，结束那天还没过，不算。
- 「稍后」里收回去的步骤不算（先过一遍 `hiddenLaterStepIDs`）。
- 日期在「今天减 7 天」到昨天之间，是**最近 7 天**。再往前是**更早**。
- 「今天」一律用 `semanticToday`。

从系统日历导入、已经过去的日程也算，今日页现在就是这样。移动只改 App 里的这一条，系统日历里的原日程不动。

### 1.2 便利贴什么时候出现

下面全部满足才出现：

1. 在日历页。
2. 正在看本月；收成周条时，正在看本周（`isViewingCurrentPeriod`）。
3. 没在录音或识别，确认弹层没开（`isListVisible`），日历没在报错。
4. 今天没有收起过。
5. 最近 7 天的件数大于 0。只剩更早的，不出现。

它**不会自己消失**，不设计时器。

### 1.3 收起和恢复

| 操作 | 便利贴 |
|---|---|
| 点 × | 今天不再出现 |
| 点了移动，勾的都移成了 | 今天不再出现，**清单里还有没勾的也一样** |
| 点「撤销」 | 回来 |
| 关掉清单，没点移动 | 还在 |
| 有没移成的 | 还在 |

记在 `UserDefaults` 里：键 `overdueNoteHiddenDay`，值是收起那天的 `TodoOccurrenceData.dayKey`，例如 `2026-12-31`。第二天和今天对不上，自动再出现。

### 1.4 清单

- 内容取自打开那一刻，开着的时候不跟着数据变。
- 最近 7 天的按天分组，新的日子在上，同一天里先后不变。默认全勾。
- 「7 天以前」单独一组，放最下面，默认不勾，每行右边写日期。没有更早的，就没有这一组。
- 整行可点。底部按钮写「把 N 件移到今天」，N 跟着勾选变。一件没勾时按钮变灰，写「先勾选要移的任务」。

### 1.5 移动和撤销

- **等清单完全收起再写库。** 先写库的话，提示会出现在清单后面，4 秒就白白过去了。
- 每件的改法和长按「移到今天」一样，直接用 `rescheduleUpdate(for:toDay:)`：保留钟点和时段，跨天的整段平移。
- 清单开着时，已经被小组件之类划掉的，跳过。
- 提示写「已把 N 件挪到今天」，N 是真正移成的件数，带「撤销」。
- 有失败的，显示 `ErrorMessages.storageError`。已经移成的不退回。
- 撤销逐件走 `restoreSchedule(of:)`。

两处沿用现在单条移动的行为，不改：

- 每移一件，复盘里的「推迟」记一次。撤销不会抹掉这次记录。
- 昨天 15:00 的任务移过来还是 15:00，哪怕现在已经是晚上。

---

## 2. 改哪些文件

> §2.1 和 §5.1 的代码已经在 Linux 上，用 Swift 5.10 配真实的模型文件编译、跑过。
> §2.2 的 SwiftUI 片段只查过语法，**没有编译过**，以编译器和实机为准。

### 2.0 提交 0：先让基线能编译

```bash
git fetch origin claude/modest-galileo-u7m2g2
git checkout -b task/overdue-sticky-note origin/claude/modest-galileo-u7m2g2
xcodegen generate
git checkout -- VoiceTodo.xcodeproj/xcshareddata/xcschemes/VoiceTodo.xcscheme
```

- 有 13 个文件没登记进 `project.pbxproj`，不先生成就编译不过：`App/Intents/` 7 个、`App/TodoSystemIndexSync.swift`、`VoiceTodoTests/Intents/` 5 个。
- **以后每次跑 `xcodegen generate`，都要接着跑最后那行。** xcodegen 会删掉 scheme 里的 StoreKit 测试配置，这处删除不能提交。
- 基线如果有编译错误或测试失败：只做让它通过的最小修改，不改行为，也放在这个提交里，逐条写进结果文档。要动规则或界面才能修的，停下来报告。
- 编译和单元测试（§5.3）都过了，先告诉用户：这一版可以装了。

### 2.1 提交 1：过期任务分两组

**`UI/Home/HomeCalendarState.swift`**：现在的 `overdueTodos`（224 行）换成下面这些。它原来的文档注释留在新的 `overdueTodos` 上。

```swift
    /// 过期任务分两组:最近 `overdueLookbackDays` 天的,和更早的。两组同一套口径(见 `overdueTodos`),只差日期。
    struct OverdueGroups: Equatable {
        var recent: [TodoItemData] = []
        var older: [TodoItemData] = []
    }

    static func overdueGroups(
        from todos: [TodoItemData],
        today: Date,
        lookbackDays: Int = overdueLookbackDays,
        calendar: Calendar
    ) -> OverdueGroups {
        let todayStart = calendar.startOfDay(for: today)
        guard let firstDay = calendar.date(byAdding: .day, value: -lookbackDays, to: todayStart) else {
            return OverdueGroups()
        }
        let windowStart = calendar.startOfDay(for: firstDay)
        // 直接和日界比大小,不逐条算 startOfDay:头部每次重绘都会走到这里。
        let overdue = todos
            .filter { todo in
                guard !todo.isCompleted, todo.abandonedAt == nil, todo.recurrenceRule == nil,
                      todo.extractionOutcome == .parsed,
                      let due = todo.dueDate, due < todayStart else { return false }
                if let end = todo.eventEndDate, end >= todayStart { return false }
                return true
            }
            .sorted { lhs, rhs in
                let l = lhs.dueDate ?? .distantPast
                let r = rhs.dueDate ?? .distantPast
                if l != r { return l < r }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let split = overdue.firstIndex { ($0.dueDate ?? .distantPast) >= windowStart } ?? overdue.endIndex
        return OverdueGroups(recent: Array(overdue[split...]), older: Array(overdue[..<split]))
    }

    static func overdueTodos(
        from todos: [TodoItemData],
        today: Date,
        lookbackDays: Int = overdueLookbackDays,
        calendar: Calendar
    ) -> [TodoItemData] {
        overdueGroups(from: todos, today: today, lookbackDays: lookbackDays, calendar: calendar).recent
    }

    /// 清单按天分组:新的日子在上;同一天里保持传入的先后。
    struct OverdueDaySection: Identifiable {
        let day: Date
        let todos: [TodoItemData]
        var id: Date { day }
    }

    static func overdueDaySections(_ todos: [TodoItemData], calendar: Calendar) -> [OverdueDaySection] {
        Dictionary(grouping: todos) { calendar.startOfDay(for: $0.dueDate ?? .distantPast) }
            .map { OverdueDaySection(day: $0.key, todos: $0.value) }
            .sorted { $0.day > $1.day }
    }

    /// 便利贴今天是不是已经收起。`hiddenDay` 是点过 × 或移动过的那一天("2026-12-31"),空串 = 没有。
    static func isOverdueNoteHidden(hiddenDay: String, today: Date, calendar: Calendar) -> Bool {
        hiddenDay == TodoOccurrenceData.dayKey(for: today, calendar: calendar)
    }
```

单元测试见 §5.1。今日页横幅继续用 `overdueTodos`，结果不变。

### 2.2 提交 2：便利贴、清单、移动、撤销

#### a. 新文件 `UI/Home/OverdueNoteView.swift`

```swift
import SwiftUI

/// 日历页标题右边的便利贴:「N 件没做完 / 移到今天 ›」。点它打开清单,点右上角 × 今天收起。
/// 字号固定、不换行,整张的宽度就是文字宽度;放不放得下由调用方的 ViewThatFits 判断。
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
```

英文便利贴约 142×50pt，和原型一样。中文、日文更窄，约 110pt。

#### b. 新文件 `UI/Home/OverduePickSheet.swift`

```swift
/// 点开便利贴那一刻的任务快照。
struct OverduePick: Identifiable {
    let id = UUID()
    let groups: HomeCalendarState.OverdueGroups
}

struct OverduePickSheet: View {
    let groups: HomeCalendarState.OverdueGroups
    let calendar: Calendar
    /// 按清单里的先后给出勾选的 id。收起清单、写库都由调用方做。
    let onSubmit: ([UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID>

    init(groups: HomeCalendarState.OverdueGroups, calendar: Calendar, onSubmit: @escaping ([UUID]) -> Void) {
        self.groups = groups
        self.calendar = calendar
        self.onSubmit = onSubmit
        _picked = State(initialValue: Set(groups.recent.map(\.id)))
    }
}
```

`body` 按下表写。最近一组用 `HomeCalendarState.overdueDaySections` 分节；更早一组也先过它再摊平，保证新的在上。

| 部位 | 样子 | 用什么 |
|---|---|---|
| 弹层 | 全高，顶部有拖动条 | `.presentationDetents([.large])`、`.presentationDragIndicator(.visible)` |
| 背景 | 浅灰 | `WarmTheme.background`，铺满 |
| 标题行 | 左「移到今天」19 粗体；右 × 图标 14，点击区 44×44 | `card.menu.move_to_today`、`panel.close` |
| 列表 | 左右 16，`ScrollView` + `LazyVStack` | |
| 日期标题 | 左「12月30日周三」，右件数；13 号半粗，`textSecondary`；上 14 下 6 左右 4 | `.dateTime.weekday(.abbreviated).month(.abbreviated).day()` |
| 每组卡片 | 白底，圆角 16，行间一条细线 | `cardBackground`、`WarmRadius.section`、`rowHairline` |
| 行 | 最少 48 高，内边距上下 8、左右 16，间隔 12，整行可点 | |
| 勾选圈 | 左边，22。没勾：1.5 粗 `textMuted` 圈。勾了：`ink` 底，白勾 12 | |
| 任务名 | 15 号，放不下就换行，不截断 | `WarmFont.body(15)` |
| 分类点 | 最右，8 | `WarmTheme.color(for: todo.category)` |
| 日期（只有更早那组） | 分类点左边，12 号 `textSecondary`。原型里更浅，对比度不够 | `.dateTime.month(.abbreviated).day()`，不是今年的加年份 |
| 底部按钮 | 上面一条细线；高 52 的 `ink` 胶囊，16 号粗体浅色字；没勾时透明度 35%，点不了 | `.safeAreaInset(edge: .bottom, spacing: 0)` |

可以参考 `UI/Home/CalendarImportView.swift` 的 `eventRow`（139 行），它也是整行可点的多选列表。勾选圈不要照抄它的橙色。

读屏：行勾选时加 `.isSelected`，日期标题加 `.isHeader`。
identifier：`OverduePickRow_<uuid>`、`OverduePickClose`、`OverduePickSubmit`。

#### c. `UI/Home/HomeView.swift`

**状态**，放在 `monthBarLongPressHintShown`（345 行）后面：

```swift
    /// 便利贴哪天收起的(点过 × 或移动过),"2026-12-31";空串 = 没有。只管当天,第二天自动再出现。
    @AppStorage(OverdueNoteView.hiddenDayKey) private var overdueNoteHiddenDay = ""
    /// 点开便利贴那一刻的任务快照。非 nil 时弹出清单。
    @State private var overduePick: OverduePick?
    /// 清单里点了移动的任务。等清单收起后再写库,提示才不会被清单挡住。
    @State private var overduePickedIDs: [UUID] = []
```

**便利贴的数据**，放在 `overdueTodosForList`（1885 行）后面：

```swift
    /// 便利贴的数据;nil = 现在不该出现。便宜的条件放前面:折叠手势期间头部每帧都会重算。
    private var overdueNoteGroups: HomeCalendarState.OverdueGroups? {
        guard selectedBottomTab == .calendar, isListVisible,
              calendarLoadState != .error, isViewingCurrentPeriod else { return nil }
        let today = semanticToday
        guard !HomeCalendarState.isOverdueNoteHidden(
            hiddenDay: overdueNoteHiddenDay, today: today, calendar: calendar
        ) else { return nil }
        let visibleTodos = HomeCalendarState.removing(hiddenLaterStepIDs, from: store.todos)
        let groups = HomeCalendarState.overdueGroups(from: visibleTodos, today: today, calendar: calendar)
        return groups.recent.isEmpty ? nil : groups
    }

    /// 便利贴在标题行里的位置。布局上只占 44pt 高,头部总高仍是 100pt;
    /// 便利贴本身约 50pt,上下各多画 3pt。
    private func overdueNoteSlot(_ groups: HomeCalendarState.OverdueGroups) -> some View {
        ViewThatFits(in: .horizontal) {
            OverdueNoteView(
                count: groups.recent.count,
                onOpen: {
                    HapticFeedback.light()
                    overduePickedIDs = []
                    overduePick = OverduePick(groups: groups)
                },
                onDismiss: {
                    overdueNoteHiddenDay = TodoOccurrenceData.dayKey(for: semanticToday, calendar: calendar)
                }
            )
            // 放不下就不画。不能写 EmptyView:它不算子视图,会退回去硬画便利贴。
            Color.clear.frame(width: 0, height: 0)
        }
        .frame(height: WarmSize.touch)
        .layoutPriority(0.5)   // 标题 1 > 便利贴 0.5 > 胶囊和齿轮 0
        .zIndex(1)             // × 的点击区压过旁边的胶囊
        .transition(.offset(y: -10).combined(with: .opacity))
    }
```

**标题行**，改 `headerView`（1040 行）。标题组的两个分支和后面的修饰符都不动，只换掉 `Spacer()`、胶囊、齿轮这三个：

```swift
    private var headerView: some View {
        let dayStats = selectedDayStats()
        let statsHidden = store.todos.isEmpty || dayStats.total == 0 || calendarLoadState == .error
        let overdueNote = overdueNoteGroups   // 新增,每次重绘只算一次
        return VStack(alignment: .leading, spacing: WarmSpacing.xs) {
            HStack(alignment: .center, spacing: WarmSpacing.md) {
                // 标题组的两个分支,原样

                if let overdueNote {
                    overdueNoteSlot(overdueNote)
                }

                HStack(spacing: WarmSpacing.md) {
                    if overdueNote == nil { Spacer() }
                    HomeQuotaPillView()
                    settingsButton
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .animation(motionAnim(WarmAnimation.springStandard), value: overdueNote != nil)

            // viewSwitcher,原样
        }
        // 后面的修饰符,原样;最后再加清单的 .sheet
    }
```

`Spacer()` 必须收进右边那组，而且只在没有便利贴时出现：

- 没有便利贴时要有它。标题、胶囊、齿轮分到的宽度才和现在一样，今日页才不会变。
- 有便利贴时不能有它。它会和胶囊平分剩下的宽度，大屏手机上胶囊也会缩成「Pro」。

按 SwiftUI 的分配规则推算，默认字号、英文、标题「Dec」时应该是这样，要用截图核对：

| 屏宽 | 便利贴 | 胶囊 |
|---|---|---|
| 420 以上 | 画 | 「Pro · 2/100」 |
| 402（17 Pro） | 画 | 「Pro · 2/100」；用量到两位数时缩成「Pro」 |
| 390、393 | 画 | 「Pro」 |
| 375（SE、mini） | 画 | 「Pro」 |
| 320（放大显示） | 不画 | 「Pro · 2/100」 |

`viewSwitcher` 上面那段注释说「标题行已有额度胶囊和齿轮，不再往里加东西」，补一句：日历页的便利贴除外，它有剩余宽度才画。标题那段注释里的 `Spacer` 也对一下。

**弹清单**，加在 `headerView` 所有修饰符的最后：

```swift
        .sheet(item: $overduePick, onDismiss: moveOverduePicks) { pick in
            OverduePickSheet(groups: pick.groups, calendar: calendar) { ids in
                overduePickedIDs = ids
                overduePick = nil
            }
        }
```

不要挂进 `homeRootAndOverlays` 或 `body` 那串修饰符，它们已经贴着类型检查的上限。也不要挂在便利贴上，便利贴一收起，清单会跟着没。

**移动**，放在 `moveTodo`（3069 行）后面：

```swift
    /// 清单收起以后才写库。没点移动就关掉的,ids 是空的。
    private func moveOverduePicks() {
        let ids = overduePickedIDs
        overduePickedIDs = []
        guard !ids.isEmpty else { return }
        moveTodosToToday(ids)
    }

    /// 把清单里勾的任务一次移到今天。逐条写库,口径和单条 `moveTodo` 一样。
    private func moveTodosToToday(_ ids: [UUID]) {
        let today = semanticToday
        var moved: [TodoItemData] = []
        var failed = false
        for id in ids {
            // 清单开着的时候,小组件可能已经把它划掉了。
            guard let todo = store.findTodo(by: id), !todo.isCompleted, todo.abandonedAt == nil else { continue }
            do {
                try coordinator.updateTodoDetail(id, update: rescheduleUpdate(for: todo, toDay: today))
                moved.append(todo)
            } catch {
                failed = true
                VoiceTodoLog.store.error("home.move_overdue.failed id=\(id.uuidString, privacy: .public) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            }
        }
        if !moved.isEmpty { occurrenceRevision += 1 }
        // 有没移成的:报错,便利贴留着,可以再点一次。
        guard !failed else {
            coordinator.showToast(message: ErrorMessages.storageError, style: .warning)
            return
        }
        guard !moved.isEmpty else { return }
        overdueNoteHiddenDay = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
        HapticFeedback.success()
        coordinator.showToast(
            message: String(format: String(localized: "home.overdue.moved_all"), moved.count),
            style: .success,
            actionTitle: String(localized: "common.undo"),
            action: {
                moved.forEach { restoreSchedule(of: $0) }
                overdueNoteHiddenDay = ""
            }
        )
    }
```

**一次性提示让路**：`showMonthBarLongPressHintIfNeeded`（1852 行）等 1 秒之后的那个 `guard`，加一条 `overdueNoteGroups == nil`。没出成的，下次进日历页会再判断，不用另外处理。

#### d. 其他文件

| 文件 | 改什么 |
|---|---|
| `UI/Shared/DesignSystem.swift` | `WarmTheme` 加 `static let stickyNote = Color(light: "FFF1B8", dark: "2F2917")`，注释写明只给便利贴用。两行字的对比度，浅色是 4.88 和 12.8，深色是 4.72 和 8.86 |
| `App/VoiceTodoApp.swift` | 70 行那段 `--reset-user-data` 清理里，加 `UserDefaults.standard.removeObject(forKey: OverdueNoteView.hiddenDayKey)` |
| `UI/Home/HomeSelectedDayListView.swift` | `overdueSection` 的注释写着「不做『全部挪到今天』」。这条对今日页仍然有效，补一句：日历页的便利贴可以先勾再移（用户 2026-12-31 同意），见本文 |
| `Resources/Localizable.xcstrings` | 加 §7 的文案 |

### 2.3 提交 3：界面测试、截图、结果文档

见 §5.2、§6、§8。

---

## 3. 不要做

- 不做点一下直接全移，不加自动消失的计时器。
- 不动今日页的横幅和 `OverdueCatchUpSheet`。
- 不用橙色（`primary`）和红色。橙色只留给今天和录音键；过期不是错误。
- 不改头部高度、`allocateRowHeights`、`moveTodo`、`rescheduleUpdate`、`restoreSchedule`。
- 不加埋点、设置开关、推送。
- 不修「跨月后日历停在上个月」，那是现有行为。
- 不截深色图。App 锁定浅色（`UIUserInterfaceStyle: Light`）。

---

## 4. 风险

每条都要实测，结果写进结果文档。

1. **标题行的宽度没有量过。** §2.2 那张表是推算的。没有便利贴时，标题行要和改之前一模一样。
2. **× 可能不好点。** 点击区有一截伸进状态栏，那部分可能收不到点击，剩下大约 44×27。不好点就整体往下移 8pt。**不要往左扩**：误点到 ×，便利贴整天就没了，没有撤销。
3. **编译器可能报类型检查超时。** 先确认 `.sheet` 挂在 `headerView` 上。还不行，就把标题组抽成单独的属性。
4. **折叠手势可能变卡。** 头部每帧重绘。真机上反复收起、展开月历，不能比改之前卡。

---

## 5. 测试

### 5.1 单元测试（提交 1）

加进 `VoiceTodoTests/UI/HomeCalendarStateGroupingTests.swift`，放在 `testOverdue_sortedOldestFirst` 后面。原来 4 条 `testOverdue_*` 不改，必须照旧通过。

```swift
    // MARK: - 日历页便利贴(docs/overdue-sticky-note-task.md)

    private func groups(_ todos: [TodoItemData]) -> HomeCalendarState.OverdueGroups {
        HomeCalendarState.overdueGroups(from: todos, today: today, calendar: calendar)
    }

    /// 7 天前算最近,8 天前算更早;今天的不算。两组都是最早的在前。
    func testOverdueGroups_splitAtSevenDays() {
        let result = groups([
            makeTodo(title: "8天前", dueDate: daysAgo(8, hour: 23), hasDueTime: true),
            makeTodo(title: "7天前", dueDate: daysAgo(7)),
            makeTodo(title: "26天前", dueDate: daysAgo(26)),
            makeTodo(title: "昨天", dueDate: daysAgo(1)),
            makeTodo(title: "今天", dueDate: daysAgo(0)),
        ])
        XCTAssertEqual(result.recent.map(\.title), ["7天前", "昨天"])
        XCTAssertEqual(result.older.map(\.title), ["26天前", "8天前"])
    }

    /// 更早的一组和最近 7 天同一套口径:已完成、已放弃、没识别、重复、还在进行的跨天事件都不算。
    func testOverdueGroups_olderUsesSameExclusions() {
        var abandoned = makeTodo(title: "放弃", dueDate: daysAgo(20))
        abandoned.abandonedAt = daysAgo(1)
        var recurring = makeTodo(title: "每天喝水", dueDate: daysAgo(20))
        recurring.recurrenceRule = RecurrenceRule(frequency: .daily)
        var ongoing = makeTodo(title: "还在进行", dueDate: daysAgo(20))
        ongoing.eventEndDate = today
        var ended = makeTodo(title: "已结束", dueDate: daysAgo(20))
        ended.eventEndDate = daysAgo(1)
        let result = groups([
            makeTodo(title: "完成", dueDate: daysAgo(20), isCompleted: true, completedAt: daysAgo(1)),
            makeTodo(title: "没识别", dueDate: daysAgo(20), extractionOutcome: .unparsed),
            abandoned, recurring, ongoing, ended,
        ])
        XCTAssertEqual(result.recent, [])
        XCTAssertEqual(result.older.map(\.title), ["已结束"])
    }

    /// 清单按天分组:新的日子在上,同一天里保持原来的先后。
    func testOverdueDaySections_newestDayFirst() {
        let recent = groups([
            makeTodo(title: "昨天下午", dueDate: daysAgo(1, hour: 15), hasDueTime: true),
            makeTodo(title: "三天前", dueDate: daysAgo(3)),
            makeTodo(title: "昨天上午", dueDate: daysAgo(1, hour: 9), hasDueTime: true),
        ]).recent
        let sections = HomeCalendarState.overdueDaySections(recent, calendar: calendar)
        XCTAssertEqual(sections.map(\.day), [daysAgo(1), daysAgo(3)])
        XCTAssertEqual(sections.map { $0.todos.map(\.title) }, [["昨天上午", "昨天下午"], ["三天前"]])
    }

    /// 收起只管当天,第二天自动再出现。
    func testOverdueNote_hiddenOnlyForThatDay() {
        let hiddenDay = TodoOccurrenceData.dayKey(for: today, calendar: calendar)
        XCTAssertTrue(HomeCalendarState.isOverdueNoteHidden(hiddenDay: hiddenDay, today: today, calendar: calendar))
        XCTAssertFalse(HomeCalendarState.isOverdueNoteHidden(hiddenDay: hiddenDay, today: daysAgo(-1), calendar: calendar))
        XCTAssertFalse(HomeCalendarState.isOverdueNoteHidden(hiddenDay: "", today: today, calendar: calendar))
    }
```

### 5.2 界面测试（提交 3）

新文件 `VoiceTodoUITests/OverdueNoteUITests.swift`。用 `AppLaunchHelper.launchWithPresetTodos` 启动，再点 `CalendarTabButton`。

| 用例 | 步骤 | 断言 |
|---|---|---|
| 移动和撤销 | 种 3 件：昨天 2 件，20 天前 1 件。点 `OverdueNote`，点掉昨天的一件，点 `OverduePickSubmit` | 点之前按钮写「把 2 件移到今天」，点掉后写「把 1 件移到今天」。之后便利贴消失，出现「已把 1 件挪到今天」。点「撤销」，便利贴回来 |
| 点 × | 种 1 件昨天的，点 `OverdueNoteDismiss`。切到今日页再切回来。然后重启 App | 三次都没有便利贴 |
| 只有更早的 | 种 1 件 20 天前的 | 没有便利贴 |

容易踩的坑：

- `launchWithPresetTodos` 每次都会清掉记录。给它加一个参数 `resetUserData: Bool = true`，重启那次传 `false`。界面测试的任务只存在内存里，重启时要重新种。
- 判断「没有」时，轮询 `.exists`，不要对不存在的 identifier 用 `waitForExistence`，会拖垮测试进程。
- 提示只停 4 秒，找到「撤销」就马上点。
- 任务名里不要有撇号，会弄坏种子的 JSON。

### 5.3 命令

```bash
# 每个提交
xcodebuild test -project VoiceTodo.xcodeproj -scheme VoiceTodo \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:VoiceTodoTests
swift test

# 提交 2、3 再加
xcodebuild test -project VoiceTodo.xcodeproj -scheme VoiceTodo \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:VoiceTodoUITests/CalendarHomeUITests \
  -only-testing:VoiceTodoUITests/OverdueNoteUITests
```

已知情况：`VoiceInputTests` 平时会跳过 2 条。`swift test` 有一条老失败 `TodoDueDateShifterTests.testDSTSpringForward_fallsBackToMidnight`。

---

## 6. 截图和真机检查

截图放 `docs/overdue-sticky-note-shots/`。任务名用编的，不要用真机上的真实数据。种子和多语言启动可以照 `HomeHeaderCompactShotsTests` 写。

- 「改之前」的图，用同一套用例在提交 1 的代码上截。
- SE 用本机的 `iPhone SE test` 模拟器，没有就新建一台第 3 代 SE。

| # | 场景 | 文件 | 要看到什么 |
|---|---|---|---|
| 1 | 17 Pro，日历页，最近 11 件、更早 6 件，中英日各一张 | `note-{zh,en,ja}-pro` | 便利贴在月份右边，不碰月份和齿轮。两行字完整。头部仍是 100pt 高 |
| 2 | SE 第 3 代、17 Pro Max，英文 | `note-en-{se,promax}` | SE 上 × 不碰状态栏的时间 |
| 3 | 清单，中英各两张：刚打开、滚到底 | `sheet-{zh,en}-{top,bottom}` | 11 件勾着，最下面 6 件没勾、带日期。按钮写「把 11 件移到今天」 |
| 4 | 移动之后，提示还在的时候 | `moved-zh` | 看得到「撤销」。今天的格子里多了任务。便利贴不见了 |
| 5 | 今日页，改之前和改之后，同一份数据 | `today-{before,after}-zh` | 标题行一模一样 |
| 6 | 日历页没有过期任务，改之前和改之后 | `calendar-{before,after}-zh` | 标题行一模一样 |
| 7 | 系统字号 AX3 | `note-ax3-zh` | 要么完整画出来，要么不画，不许截字 |

模拟器里没订阅，也连不上额度服务，所以看不到额度胶囊。胶囊和便利贴并排，只能在真机上看。

请用户在真机上过一遍：

1. 便利贴和「Pro · 2/100」并排，不挤。
2. 点便利贴、点 ×，各试 5 次，都没有误触。
3. 移 11 件再撤销，日期和钟点都回到原来的样子。
4. 反复收起、展开月历，不比以前卡。
5. 点 × 之后，第二天打开，便利贴又出现了。

---

## 7. 新文案

加在 `home.overdue.banner`（6493 行）旁边，照它的格式手写。不要用脚本重新导出整个文件，否则 900 条全会变成改动。

| key | 简体中文 | 英文 | 日文 |
|---|---|---|---|
| `home.overdue.note.count` | %lld 件没做完 | %lld unfinished | 未完了 %lld 件 |
| `home.overdue.note.hint`（读屏） | 选出要移到今天的任务 | Choose which tasks to move to today | 今日に移すタスクを選ぶ |
| `home.overdue.note.dismiss`（读屏） | 今天不再提示 | Hide for today | 今日は表示しない |
| `home.overdue.pick.older` | 7 天以前 | Older than 7 days | 7日より前 |
| `home.overdue.pick.submit` | 把 %lld 件移到今天 | Move %lld to today | %lld 件を今日に移動 |
| `home.overdue.pick.none` | 先勾选要移的任务 | Select tasks to move | 移動するタスクを選択 |
| `home.overdue.moved_all` | 已把 %lld 件挪到今天 | Moved %lld to today | %lld 件を今日に移動しました |

直接用现成的：`card.menu.move_to_today`、`common.undo`、`panel.close`。

---

## 8. 结果文档

写在 `docs/overdue-sticky-note-results.md`，包括：

1. 分支名，每个提交的 hash 和内容。
2. 提交 0 为了让基线通过改了什么，逐条列。
3. 测试：执行、失败、跳过各多少条。
4. §6 每张截图的实测结果，附头部高度。
5. §4 每条风险的实测结果。
6. 和本文不一样的地方，为什么。
7. 还没验证的，直接写没验证。
