# 结果文档:首页头部压缩 + 月历网格铺高

> 任务书:`docs/home-header-compact-task.md`。代码基线 `097e0d5`,开发分支 `task/home-header-compact`。
> 所有数值来自 `VoiceTodoUITests/HomeHeaderCompactShotsTests` 在模拟器上的实测(a11y 树 frame,单位 pt),
> before 轮在同一基线(c05d478e,代码同 097e0d5)上跑同一套用例、同一份种子数据。
> 截图在 `docs/home-header-compact-shots/{before,after}/`,同名成对。
> 实测日期:2026-12-02 ~ 12-03(种子按运行时日期生成,跨零点后「今天」从 2 号变 3 号,不影响对照)。

## 1. 分支与提交

分支 `task/home-header-compact`,在 `097e0d5` 之上:

| 提交 | 内容 |
|---|---|
| `e64c5ba1` `f28e4be3` `c05d478e` | 任务书 + 用户逐项拍板记录 |
| `2a146882` | 提交一(§2.1):头部两行化,166 → 100pt |
| `2c218692` | 提交二(§2.2):月历网格铺到按钮上方 8pt,收起高度固定 |
| `772374d4` | 提交三(§2.3):日历 tab 录音按钮 72 → 56pt |
| `03dbf523` | 截图验收套件(六场景) |
| `382cd15a` `ad410e38` | 提交二/三的三查 + code-review 修复(注释精度、Reduce Motion、reserve 组成语义、toast 跳转动画) |
| 本轮提交 | 验收套件修复(见 §6 第 5 条)+ §4.1 探针 + 结果文档 + 截图 |

回滚顺序:先回提交三(`772374d4`),再回提交二,最后回提交一。

## 2. 改动文件

| 文件 | 说明 |
|---|---|
| `UI/Home/HomeView.swift` | `headerView`:删独立进度行,`progressBarRow` 并进 `viewSwitcher` 尾部(`.transition(.opacity)`),VStack 间距与上下 padding 改 8;切换行 `frame(height:38)+clipped()` 改 `frame(minHeight:32)`;`progressBarRow` 细条固定宽 48;`voiceFABOverlay` 按 tab 传 56/72;底部渐隐带高度按 tab 取(日历 88 / 今日 104);`collapsedHeight` 改调 `collapsedCalendarHeight`;「去看看」toast 跳转包 `withAnimation`。 |
| `UI/Home/HomeMonthHeaderView.swift` | `HomeLayoutMetrics`:删 `gridMonthFullHeightRatio`;新增 `headerProgressBarWidth=48`、`calendarBottomReserve=88`、`gridBottomGap=8`、`collapsedCalendarHeight(weekStripHeight:)`;`viewSwitcherRowHeight` 38 → 32;`calendarExpandedHeight` 改为 `availableHeight − 96`。 |
| `UI/Shared/DesignSystem.swift` | `WarmSize.fabCompact = 56`。 |
| `UI/Home/BottomTabBar.swift` | `VoiceFAB` 加 `diameter` 参数(默认 72,既有调用零改动),光晕/按钮/图标按比例;尺寸切换自带 `springFast` 动画,受 Reduce Motion 门控。 |
| `VoiceTodoTests/UI/HomeMonthAllocatorTests.swift` | 第 6 组 6 条断言(§5.1)。 |
| `VoiceTodoUITests/HomeHeaderCompactShotsTests.swift` | 截图验收套件,7 个用例(§6 六场景 + §4.1 探针),`HEADER_COMPACT_SHOTS=1` 门禁。 |
| `VoiceTodoUITests/AppLaunchHelper.swift` | 仅注释:坐标点击 FAB 的公式推导修正(历史值靠半径余量命中),56pt 档位同坐标仍命中。 |
| `docs/home-header-compact-shots/` | 10 对 before/after 截图(9 张 §6 场景 + 1 张 §4.1 停留帧)。 |

## 3. 测试

- **单元测试**(`xcodebuild test -only-testing:VoiceTodoTests`,iPhone 17 Pro 模拟器):**537 执行 / 0 失败 / 2 跳过**。跳过的两条是既有 `VoiceInputTests` 权限方法测试,与本次无关。比提交一时的 531 多 6 条,即 §5.1 新增断言。
- **截图验收套件**:三台设备 7 用例,before / after 两轮全部通过(SE 2 通过 5 跳过;17 Pro 4 通过 3 跳过;Pro Max 3 通过 4 跳过——跳过是设备路由)。
- **ScenarioTests**:24 执行 / 2 失败 / 14 跳过,详见 §5.2。

## 4. 截图与实测

### 4.1 对照 §0.4(默认字号,中文月视图)

| 机型 | 头部高度(改前 → 改后) | 网格容器高度(改前 → 改后) | §0.4 预期 | 可见网格*(改前 → 改后) |
|---|---|---|---|---|
| iPhone SE 第 3 代(375×667) | 166 → **100** | 358.1 → **451.0**(+26%) | 358 → 451 | 330.5 → 423.5 |
| iPhone 17 Pro(402×874) | 166 → **100** | 482.6 → **582.0**(+21%) | 483 → 582 | 455.3 → 554.3 |
| iPhone 17 Pro Max(440×956) | 166 → **100** | 560.5 → **664.0**(+18%) | 561 → 664 | 533.3 → 636.3 |

\* 可见网格 = 星期行顶边到末行底边(§6 口径);网格容器高度 = 头部底边到 GeometryReader 底边 − 让位(§0.4 口径),由 FAB 光晕底边 + 16 反推安全区底边算出。

测量方法:头部顶 = 设置按钮顶 − 顶部 padding(改前 16 / 改后 8),头部底 = 星期行首标签顶 − 4(网格顶部内边距,本次未动);格子 frame 取格内「日期数字」子 Button。

### 4.2 §6 逐条

| # | 场景 | 文件 | 实测 |
|---|---|---|---|
| 1 | 三台设备月视图,中文 | `month-zh-{se,pro,promax}` | 见 4.1。按钮直径:日历 tab **56**(改前 72);按钮顶边 = 网格容器底边 + **8.0**(三台均 8.0 ± 0.1);按钮底边 808(17 Pro)/ 890(Pro Max)/ 635(SE),**改前改后相同**。 |
| 1 | 同一份数据的可见事件条 / 「+N」 | 同上 | 可见条数 17 Pro **54 → 61**、Pro Max **61 → 65**、SE **36 → 51**;带「+N」的格子 17 Pro **9 → 1**、Pro Max **1 → 0**、SE **18 → 10**。行高分配(注水法)17 Pro [70,123] → [96,118],Pro Max [96,97] → [96,200],SE [45,98] → [74,75]。 |
| 2 | SE 英文 / 日文 | `month-en-se` `month-ja-se` | 切换行单行:tab 文字高 24.5(单行),`Today` 39 / `Calendar` 59 / `カレンダー` 68.5 宽,进度条 + 「2 / 9」 完整显示在行尾(x=270.5 起,宽 84.5),不换行、不截断。 |
| 3 | 选中无任务日(15 号) | `month-empty-day-zh` | **改后**:选中前后 `设置`/tab/星期行三个 frame 逐点相同,头部恒 **100**;进度按钮 `null`(隐藏);网格行高 [96,118] 不变(无重排)。**改前**:头部 166 → 122(−44),tab 行上移 44,网格重排(行高 [70,123] → [73,152])——这正是任务书 §0.2 描述的既有问题,已消除。 |
| 4 | Pro Max 折叠态 | `collapsed-zh-promax` | 周条图例底边 → 列表顶边:改前 **23.3** / 改后 **23.3**(相同;扣周条下内边距 10 = 卡片边距 13.3)。周条日按钮、图例、列表顶、首行卡片四个锚点改后一律上移 **66.0**(= 头部省下的高度),相对位置零变化。 |
| 5 | 今日 tab 列表滚到底 | `today-bottom-zh` | 按钮 **72pt、顶边 736、底边 808**,改前改后完全一致;渐隐带 104 不变;列表多出 66pt 可视高度。 |
| 6 | 动态字号 AX3 | `month-ax3-zh` | tab 文字 62 × 47.7,改前改后同尺寸,截图无裁切;头部随字号撑高到约 124(改前约 187)。 |

### 4.3 截图清单

`docs/home-header-compact-shots/before/` 与 `after/` 各 10 张,同名成对:
`month-zh-se.png` `month-zh-pro.png` `month-zh-promax.png` `month-en-se.png` `month-ja-se.png` `month-empty-day-zh.png` `collapsed-zh-promax.png` `today-bottom-zh.png` `month-ax3-zh.png` `collapse-clip-probe-promax.png`(§4.1 停留帧,见 §5.1)。

复跑:`TEST_RUNNER_HEADER_COMPACT_SHOTS=1 TEST_RUNNER_HEADER_COMPACT_DEVICE=<se|pro|promax> xcodebuild test -only-testing:VoiceTodoUITests/HomeHeaderCompactShotsTests`,附件用 `xcrun xcresulttool export attachments` 导出。

## 5. §4 三项风险

### 5.1 收起动画中的裁切(Pro Max,用户已接受)

**做法**:探针 `test07_CollapseClipProbe`——种子变体把 29 号留空、31 号强制 3 条(末行内容高度 ≈ 83pt > 80pt 容器),坐标点 29 号选中末行,从星期行标签中心慢速(100pt/s)上拖 79pt 后按住 1.5s,用 `simctl io recordVideo` 外录后 ffmpeg 抽帧(通过的用例 xcresult 不带录屏)。改前、改后各录一次。

**结论**:
- **改前改后表现一致**:按住时折叠进度约 0.7,网格淡到 20–30% 透明度,选中周(末行)只露出日数字和第 1 条,第 2、3 条被收缩中的容器底边切掉(`collapse-clip-probe-promax.png`)。原因是收起偏移按名义行距(104pt × 行序)算,末行从 706 上移到约 410 时容器已缩到 445——这是折叠动画的**既有**行为,不是本次引入;改前同样如此。
- **任务书担心的「固定 80 vs 实际 96 → 末尾 16pt」实际不可见**:这段差异只在进度 > 0.97 时出现,而网格透明度 = 1 − 进度,那时已 ≤ 3%;进度到 1 时完全淡出。
- 是否明显:**不盯着看注意不到**(动画窗口约 0.4s,期间网格一直在淡出),且与改前无差别。用户已接受,无需处理。

### 5.2 按坐标点击录音按钮的 ScenarioTests

`ScenarioTests` 全量(iPhone SE test 模拟器):**24 执行 / 2 失败 / 14 跳过**。
- 用到 `tapRecordFABByCoordinate()` 的 6 条:S18 / S18a / S18b / S19 **通过**(它们在今日 tab 上点 72pt 按钮,几何未变);S15 / S20 在默认跳过的 legacy 集合里(`RUN_LEGACY_SCENARIOS=1` 才启用),本次未跑。**没有任何用例在日历 tab 上点按钮**,56pt 档位只有注释推导(点击点距中心 8pt,半径 28 内)。
- 失败的 S11 / S17:**在基线上以完全相同的断言失败**(S11「应该显示底部录音入口」= 既有 a11y identifier 污染;S17「走完所有步骤后引导应关闭」= 既有同意卡 walker 问题),与本次改动无关。

### 5.3 VoiceOver 朗读顺序

进度入口从 tab 前挪到 tab 后,预期变化,未处理。

## 6. 与任务书不一致处、自己做的判断

1. **`calendarBottomReserve` 组成**:任务书写 `fabCompact + md * 2`;实现为 `fabCompact + md + fabHaloOverflow`(code-review P3 修复:第二个 16 的语义是光晕下半外溢,`fabHaloOverflow` 是活跃调参点,按 `md` 计价会静默失配)。数值仍 88,§0.4 不受影响。
2. **切换行文字守卫**(双 review 补的,任务书没写):`switcherTab` 的 Text 与「X / Y」加 `.lineLimit(1) + .minimumScaleFactor(0.7)`,「X / Y」去掉 `.fixedSize()`——头部两行化首次让 tab 与统计文本同行挤宽,AX4/AX5 + SE 下会把 tab 挤出「…」。默认字号下行宽充裕,零视觉变化(§6.2 实测 tab 高 24.5 单行)。
3. **`fabCompact` 常量落在提交二**(任务书安排在提交三):提交二的 `calendarBottomReserve` 引用它,不提前则提交二无法独立编译。
4. **VoiceFAB 尺寸动画受 Reduce Motion 门控**(三查修复,任务书只写加 `.animation`)。
5. **验收套件与任务书的偏差**(测试基建,不影响产品代码):
   - 原 `03dbf523` 版本有三处编译错误(`Calendar.range` 回退值写成闭区间),之前只跑过 `swiftc -parse`,xcodebuild 一直没跑通,本轮首次编译并修复。
   - 测量锚点全部改 label / 元素类型:`HomeView` 根上的 `HomeRootView` identifier 会覆盖所有子元素的 identifier(头部、格子、FAB、周条全被污染),按 identifier 查静默落空。
   - 选格子用**坐标点日数字**;折叠是**向上拖**(`translation.height < 0` 增加折叠进度),任务书 §4.1「下拉收起」系笔误。
   - AX3 启动参数须用 UIKit 缩写名 `UICTContentSizeCategoryAccessibilityXL`;原写的 `AccessibilityExtraLarge` 是 Swift API 名,不报错但静默无效。
   - 种子「今日 6 条」实际是 9 条(当月循环没排除今天),进度 2 / 9;不影响验收,注释已改正。种子新增 `extraEmptyDays` / `minBars` 两个可选参数,只给探针用。
   - 模拟器 `iPhone SE test` 之前被留在 AX5 字号,本轮重置为 `large`。
6. **顺带发现,没动**(§3 明确不碰行高分配器及其常量):网格底部有约 **12pt 未用空间**——`calendarFixedSectionHeight = 48` 比实际固定段(上内边距 4 + 星期行 12.3 + 间距 8 + 下内边距 12 ≈ 36.3)多出约 12pt,所以末行底边到按钮顶边实测 **31.7**(= 8 留白 + 12 下内边距 + 11.7 松弛),而不是直觉上的 20。改前这 12pt 藏在 5% 比例留白里不显眼,改后成了可见空白。要收回需改分配器常量,另开任务。
7. **「所有机型 dayRowHeight 都钳在 80」的口径**:这是 `dayRowHeight` 按 **6 行**算的名义值(Pro Max 改前 78.75 → 80);实际按当月行数(本例 5 行)由注水法分配,行高并不相等(见 4.2 第 1 条)。`collapsedCalendarHeight` 固定用 80 与改前完全一致,§6.4 实测零偏差。
8. **顺带发现,没动(既有行为,基线一致)**:**合成点击在有事件条的格子上任何位置都不触发选中**——日数字、格子底部空白、顶边、正中都试过,只有空格子(无待办)能被点选中;`HomeMonthGridButton` 本分支未改动。可能是嵌套 Button 在合成触摸下的手势解析,真机手指(接触面会覆盖到事件条)是否同样需要真机验证;若真机也如此,是个独立的交互 bug,建议另开任务。
9. **收起偏移按名义行距算**,大屏上末行收起时被容器裁掉一截(§5.1),与本次改动无关,记录备查。
