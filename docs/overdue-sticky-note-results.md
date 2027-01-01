# 结果文档:日历页便利贴,把之前没做完的移到今天

> 任务书:`docs/overdue-sticky-note-task.md`。代码基线 `main` @ `9f6f1c3`,任务分支 `task/overdue-sticky-note`
> (从 `origin/claude/modest-galileo-u7m2g2` 开出)。任务书原定只推分支、不合 `main`;2027-01-01 分支快进合入
> `main`(`b7697e26`),合入后又在 `main` 上做了一轮跨提交的总 review(见 §1 `4feb033f` 行、§3、§7)。
> 所有数值来自 `VoiceTodoUITests/OverdueNoteShotsTests` 在模拟器上的实测(a11y 树 frame,单位 pt),
> 「改之前」在提交 1(`1bc31146`,便利贴尚不存在)上跑同一套用例、同一份种子。
> 截图在 `docs/overdue-sticky-note-shots/`,文件名按任务书 §6。实测日期:2026-12-31,
> Xcode 26.6 / iOS 26.5 模拟器(iPhone 17 Pro 402×874、iPhone 17 Pro Max 440×956、iPhone SE 第 3 代 375×667)。

## 1. 分支与提交

分支 `task/overdue-sticky-note`,在 `origin/claude/modest-galileo-u7m2g2`(`525320fb`)之上:

| 提交 | 内容 |
|---|---|
| `bc96cf25` | 提交 0:`xcodegen generate` 重新生成 `project.pbxproj`,登记 13 个未进工程的源文件。**没有任何 Swift 源码改动**——基线本身零编译错误、零测试失败 |
| `1bc31146` | 提交 1:`HomeCalendarState` 新增 `OverdueGroups` / `overdueGroups` / `OverdueDaySection` / `overdueDaySections` / `isOverdueNoteHidden`,`overdueTodos` 改为 `.recent` 薄封装;4 条单测 |
| `ce20e970` | 提交 2:`OverdueNoteView`、`OverduePickSheet`、`HomeView` 接线(状态 / 出现条件 / 槽位 / 标题行 / `.sheet` / 移动与撤销 / 长按提示让路)、`WarmTheme.stickyNote`、`--reset-user-data` 清标记、7 条三语文案、注释 |
| `4c2b9ad6` | 提交 3:`OverdueNoteUITests`(§5.2 三用例)、`OverdueNoteShotsTests`(§6 截图套件)、`launchWithPresetTodos(resetUserData:)`、15 张截图、本文 |
| `aae6e8b8` | 提交 1 的双 review 收敛修复:只改 `HomeCalendarState.swift` 的 `///` 注释(+7 / −1)——`overdueGroups` / `OverdueDaySection` / `overdueDaySections` 补口径说明。零签名、零语义变化 |
| `9aebef5d` | 提交 2 的双 review 收敛修复:`OverduePickSheet` 标题行「移到今天」补 `layoutPriority(1)` + `lineLimit(1)` + `minimumScaleFactor(0.7)`,分节标题补 `lineLimit(1)` + `minimumScaleFactor(0.7)` 并在 `.isHeader` 前 `accessibilityElement(children: .combine)`(VoiceOver 读成「12月30日周三, 6」而不是两个标题);`OverdueNoteView` / `HomeView` 只改注释,对齐 AX3 实测。默认字号下无视觉变化(按该提交说明);§6 的截图拍在这两笔之前(12-31),没有重拍 |
| `b7697e26` | 提交 3 的双 review 收敛修复,只动测试与文档、不改 App:`OverdueNoteShotsTests` tearDown 改 `appHelper?.app.terminate()`(门禁在 setUp 里 `XCTSkip` 后原强解包崩 runner,不带门禁的全量 UI 跑每条崩一次)、`monthTitle` 正则英文分支枚举月份名(原 `^[A-Z][a-z]{2}$` 会同时命中星期行)、删 `Lang` 无人读的字段 / 抽 `frameLine`;`OverdueNoteUITests` 日期期望套 App 同一条年份规则(跨年后不再假红)、`openCalendarTab` 等月标题出现(负向断言先有正向对照)、`testDismissHidesForToday` 切页两头都确认 |
| `4feb033f` | 合入 `main` 后的跨提交总 review(收敛修复):补 `testCloseWithoutSubmitKeepsNote`(§1.3「关掉清单没点移动 → 还在」+ §1.2「只在日历页」,此前零覆盖);三处注释对齐最终代码 / 文档(`OverduePickSheet` 行标题参照说明、`OverdueNoteView` 的 AX3 结果文档指向、`HomeView.overdueNoteGroups` 的「只剩更早不出现」原因);`OverduePickSheet.body` 把 `olderRows` 收成局部 `let` 只算一次(原 4 处引用含 ForEach 行闭包,每次 body 重算逐处重新分组排序;无视觉变化);本文补 `b7697e26` 行、合入说明与 §7 第 9 条覆盖缺口 |
| `0e0447d8` | 用户 2027-01-01 对 §6 / §7 待拍板项的落地(见 §8):便利贴字号上限锁在默认档;`moveTodosToToday` 补「已在今天跳过」guard;`overdueDaySections` 改显式过滤(+1 单测);清单判「今年」用打开那一刻的语义今天(`OverduePick` / `OverduePickSheet` 多一个 `today`);截图套件加 test09(XXXL 边界);重拍 `note-ax3-zh` |
| 本轮提交 | `0e0447d8` 的双 review 收敛修复(4 轮,产品代码零问题):截图套件加 `assertNoteDefaultSize()`——test07 / test09 从只量不断言改为断言贴纸 102.3×53.6,字号上限被拿掉套件会红;`overdueNoteSlot` 注释补回「默认字号下」;本文修 §7 第 10 条断句、§5 第 2 行改为上限落地后的现状、§3 的 9 用例与 SE 跳过数标注、两处指向与复跑记录的时间点 |

## 2. 提交 0 为了让基线通过改了什么

只有一件事:登记文件。基线编译和测试一次通过,没有改任何代码。

- `VoiceTodo.xcodeproj/project.pbxproj`:`xcodegen generate` 后 Sources 从 218 → 231,新增且仅新增任务书列的 13 个文件
  (`App/Intents/` 7 个、`App/TodoSystemIndexSync.swift`、`VoiceTodoTests/Intents/` 5 个);`LaterStep*` 四个文件只是 UUID 重排,文件集合不变。
- `xcodegen` 会删掉 scheme 里 TestAction 的 `StoreKitConfigurationFileReference`,每次 generate 之后都 `git checkout --` 还原,**该删除没有提交**。
- 环境:`Config/Secrets.xcconfig` 是主检出里的未跟踪文件,新 worktree 里要手动拷一份(已拷,gitignored,不在提交里)。

## 3. 测试

每个提交都跑过 §5.3 两条命令(提交 2、3 另加 UI 测试):

| 命令 | 提交 0 | 提交 1 | 提交 2 / 3 |
|---|---|---|---|
| `xcodebuild test -only-testing:VoiceTodoTests`(iPhone 17 Pro) | 609 执行 / 0 失败 / 2 跳过 | 613 / 0 / 2(+4 新增) | 613 / 0 / 2;拍板落地后 +1(`testOverdueDaySections_skipsTodosWithoutDate`)= 614 / 0 / 2 |
| `arch -arm64 swift test`(SPM) | 462 执行 / 1 失败 / 0 跳过 | 462 / 1 / 0 | 462 / 1 / 0 |
| `CalendarHomeUITests` + `OverdueNoteUITests` | — | — | 5 执行 / 0 失败(2 + 3);合入 `main` 后补第 4 条用例,现为 6 执行 / 0 失败(2 + 4) |

- 跳过的 2 条是既有 `VoiceInputTests` 权限方法测试;`swift test` 那 1 条失败是既有的
  `TodoDueDateShifterTests.testDSTSpringForward_fallsBackToMidnight`(CN 时区红灯,任务书 §5.3 已列),不是回归。
- `OverdueNoteUITests` 四用例:`testMoveAndUndo`(移动和撤销)、`testDismissHidesForToday`(点 ×:切页 / 重启后仍无)、
  `testOnlyOlderShowsNoNote`(只有更早的不出现)、`testCloseWithoutSubmitKeepsNote`(关掉清单没点移动:便利贴还在、
  无「撤销」提示;今日页没有、切回日历页又有。合入 `main` 后补,此前 §1.3 这一行零覆盖)。
- 截图套件 `OverdueNoteShotsTests` 9 用例(2027-01-01 加 test09 XXXL 边界):17 Pro 8 通过 1 跳过(SE / Pro Max 专属);SE 1 通过 7 跳过(test09 加入前跑的);
  Pro Max 1 通过(只跑了 `test02`);「改之前」轮在提交 1 上跑 `test05` / `test06` 两张,均通过。跳过都是设备路由。
- SE 上另跑 `OverdueNoteUITests/testDismissHidesForToday`:通过(XCUITest 点元素中心)。
- 真机测试:没跑(见 §7)。

## 4. 截图与实测(§6 逐行)

测量方法:头部顶 = 设置齿轮顶 − 8(头部上内边距);头部底 = 星期行首列标签顶 − 4(网格顶部内边距);
frame 全部取 a11y 树。齿轮 44×44 与标题行同高同位,是标题行的锚点。

| # | 场景 | 文件 | 实测 | 结论 |
|---|---|---|---|---|
| 1 | 17 Pro,日历页,最近 11 + 更早 6,三语 | `note-zh-pro` `note-en-pro` `note-ja-pro` | 头部 **100.0**(三语同)。便利贴 zh 102.3×53.6 / en 145.3×54.8 / ja 116.3×54.0(任务书估 110 / 142 / 110)。与月份标题不相交(中文月份右缘 62.3 → 贴纸左缘 77.7,空 15.4),与齿轮不相交(贴纸右缘最大 221,齿轮左缘 338)。两行字完整。贴纸中线与标题行中线差 0.2 | ✅ |
| 2 | SE 第 3 代、17 Pro Max,英文 | `note-en-se` `note-en-promax` | SE:头部 **100.0**,贴纸 145.3×54.8 @ (75.9, 22.6);× 视觉圆顶 12.6,伸进 20pt 状态栏带 7.4pt,但圆在 x 209–229,状态栏时间在 x ≈172–202,**不碰时间**。Pro Max:头部 **100.0**,贴纸 @ (75.7, 64.8) | ✅ |
| 3 | 清单,中英各两张(刚打开 / 滚到底) | `sheet-{zh,en}-{top,bottom}` | 顶:三节日期(12月30日 6 / 12月29日 4 / 12月28日 1)共 11 件全勾;底:「7 天以前 6」六行全不勾、各带日期(12月23日 → 11月30日,新的在上);按钮「把 11 件移到今天」/「Move 11 to today」。长标题换行不截断 | ✅ |
| 4 | 移动之后,提示还在 | `moved-zh` | 「已把 11 件挪到今天」+「撤销」可见;便利贴不见;今天格子出现 +3;移过来的任务钟点原样(09:00–14:00,保留钟点可见)。月格事件条 30 → 24(11 件并进今天一格,超出部分折成 +3) | ✅ |
| 5 | 今日页,改前 / 改后同一份数据 | `today-{before,after}-zh` | 锚点 frame 逐项相等:齿轮 [338,70,44,44]、今日 tab [20,126,28,24]、日历 tab [68,126,28,24]。头部区域(y 70–510 px)像素差 425 px,**全部落在状态栏时钟末位数字**(21:01 vs 21:06) | ✅ 一模一样 |
| 6 | 日历页没有过期任务,改前 / 改后 | `calendar-{before,after}-zh` | 同第 5 行,另加月份标题 [20,78.8,42.3,26.3] 相等;像素差同样只剩时钟末位 | ✅ 一模一样 |
| 7 | 系统字号 AX3 | `note-ax3-zh` | **拍板落地后(2027-01-01 复跑)**:贴纸 102.3×53.6,与默认档逐项相同(字号上限锁在默认档 `.large`);× 点击区 y 47.1–92.2,~30pt 在 62pt 安全区线以下、可点;贴纸中线仍在标题行中线。头部 120.0(对照组 `note-ax3-control-zh` 同为 120.0——头部变高是 Dynamic Type 本身)。XXXL(最大的普通档)下也验了:贴纸同样 102.3×53.6,头部 100.0。**拍板前**的实测留档:贴纸 177.0×94.9(1.73× / 1.77×),顶 49.1 伸进状态栏 21pt,× 点击区 y 26.5–71.6 只剩 ~10pt 可点 | ✅ |

补充:便利贴和额度胶囊并排——模拟器没订阅也连不上额度服务,胶囊不渲染,**没截到**,只能真机看。

2027-01-01(合入 `main` 后总 review,在字号上限拍板之前)在 17 Pro 上复跑整套 7 通过 1 跳过:头部高度、三语贴纸 frame、
对照组头部、× 点击区各项与上表一致,AX3 贴纸是拍板前留档的 177×94.9;只有第 4 行的「月格事件条」变成 18 → 15——日期跨过月边界,更早 6 件落到上月网格外,
这个数随日期变,不可跨日比。

## 5. 风险(§4 逐条)

| # | 风险 | 实测 |
|---|---|---|
| 1 | 标题行宽度没量过;没有便利贴时要和改前一样 | **改前改后一致**(§4 第 5、6 行,a11y frame 相等 + 像素差只剩时钟)。有便利贴时贴纸与月份 / 齿轮都不相交(§4 第 1、2 行)。任务书 §2.2 那张「胶囊在 402 / 390 / 375 上缩成 Pro」的表**没验证**——模拟器不渲染胶囊 |
| 2 | × 可能不好点 | 默认字号 17 Pro:点击区 44×45 @ y 42.8–87.9,状态栏 0–62,**约 20pt 伸进状态栏,剩 ~25pt 可点**(任务书估 ~27);× 视觉圆顶 55.4,在灵动岛下缘(≈48)以下 7pt,不相交。SE:点击区 y 0.1–45.2,状态栏 0–20,剩 ~25pt;视觉圆顶 12.6 进状态栏带 7.4pt,但不碰时间。XCUITest 在 17 Pro / SE 上点元素中心都命中(`testDismissHidesForToday` 两台都过;SE 的元素中心在状态栏线下 2.7pt)。**没按任务书整体下移 8pt**:默认档够用;真机误触率没测(见 §7)。AX3 档:字号上限锁在默认档后点击区与默认档同大小、~30pt 在安全区线以下(§4 第 7 行);拍板前几乎全在状态栏里 |
| 3 | 编译器类型检查超时 | **没出现**。`.sheet` 挂在 `headerView` 上,提交 2 一次编译通过,没抽标题组 |
| 4 | 折叠手势变卡 | **没验证**(真机)。实现上头部每次重算只多一个 `overdueNoteGroups`:先过 4 个便宜的 guard,再做一次数组过滤 + 排序,工作集 ≤ 几百条 |

## 6. 和任务书不一样的地方

1. **清单行的标题没加 `.layoutPriority(1)`**(CLAUDE.md 文本规则 3)。加了会把剩余宽度全吃光,右边的日期 `Text` 被压成 0 宽、逐字竖排——第一次 smoke 截图「7 天以前」那行撑到 113pt、日期整列不见。长标题换行时同样会把分类点顶出卡片。改按任务书点名的参照 `CalendarImportView.eventRow`:标题 `maxWidth: .infinity` 当唯一可伸缩项,日期 `.fixedSize()`。标题仍是「放不下就换行,不截断」。
2. **`testMoveAndUndo` 种 4 件**(任务书 3 件):多加一件 20 天前、长标题的,并断言更早那组的行带日期。最近 7 天仍是 2 件,按钮文案断言不变;目的是锁住第 1 条的修复。
3. **便利贴加了字号上限 `.dynamicTypeSize(...DynamicTypeSize.large)`**(任务书代码没有;用户 2027-01-01 拍板)。起因:`captionFixed` / `headlineFixed` 在普通档位不缩放,但 AX 档位实测仍放大 1.75×(贴纸 102×54 → 177×95),上伸进状态栏 21pt、下压到切换行、× 点击区只剩 ~10pt 可点。锁在默认档后任何系统字号下贴纸都是设计大小(AX3 / XXXL 复跑均 102.3×53.6)。代价:开超大字号的用户看到的是正常大小的贴纸——月历其它「固定字号」小字在 AX 档位会放大,只有它不放(用户知情选择)。
4. 便利贴两行 `Text` 没有写 `lineLimit` + `minimumScaleFactor`(CLAUDE.md 文本规则 1)——照任务书代码原样:`.fixedSize()` 让它不换行、按理想宽画,放不放得下交给 ViewThatFits,「不许 `…`」的意图由这两个机制兜住。
5. 清单底部按钮补了 `.lineLimit(1).minimumScaleFactor(0.7)`(任务书只写「16 号粗体浅色字」):按钮文案带数字,长语言下防换行。
6. 清单的底部内边距交给安全区(`safeAreaInset` 自动避开 home indicator,Pro 上正好是原型的 34pt);SE 没有 home indicator,按钮会贴屏幕底边——§6 没在 SE 上截清单,**没验证**。用户 2027-01-01 拍板:不改。
7. **`moveTodosToToday` 补了「已在今天 → 跳过」guard**(任务书代码没有;用户拍板):与单条 `moveTodo` 同一条规则,任务书自己写的是「口径和单条一样」。只在清单开着时被 Siri / 快捷指令挪到今天的任务才会命中;命中时不写库、不计数。
8. **`overdueDaySections` 对没有日期的任务改为显式跳过**(任务书是 `?? .distantPast` 兜底归到「远古」节;用户拍板)。调用方只传 `overdueGroups` 的结果,实际不可达;加了一条单测锁住。
9. **清单判「今年」用打开那一刻的语义今天**(任务书代码用 `Date()`;用户拍板):`OverduePick` 快照多存一个 `today`,`OverduePickSheet` 多一个 `today` 参数。消掉每年 1 月 1 日 0 点到 `startHour` 之间给去年日子多带年份的边角。

## 7. 还没验证的

1. 真机:便利贴和「Pro · 2/100」并排不挤(模拟器无胶囊);任务书 §2.2 的屏宽 × 胶囊表。
2. 真机:点便利贴、点 × 各 5 次无误触;× 点击区伸进状态栏那 20pt 在真机上是否真的收不到。
3. 真机:移 11 件再撤销,日期和钟点都回去——UI 测试只验了 1 件撤销后便利贴回来;`restoreSchedule` 是既有单条路径。
4. 真机:反复收起 / 展开月历不比以前卡。
5. 真机:点 × 之后第二天打开便利贴又出现——`isOverdueNoteHidden` 的「只管当天」有单测;跨日 + `startHour > 0` 的真机场景没跑。
6. ~~AX3 档 × 几乎点不到~~ 已解决(2027-01-01 拍板设字号上限,见 §6 第 3 条;AX3 复跑 × 点击区 ~30pt 可点)。真机上 AX 档的误触率仍未测。
7. SE 上清单底部按钮贴边(§6 第 6 条)。
8. `--reset-user-data` 清 `overdueNoteHiddenDay` 这条只靠 `testDismissHidesForToday` 的「重启后仍无」间接覆盖(反向:不清就会错),没有单独用例。
9. 规则表里仍没有用例的三行(都没有便宜的注入手段,记为已知缺口):§1.2 第 2 条「翻到别的月份不出现」(XCUITest 滚月网格不稳);
   §1.3 / §1.5「有没移成的 → 还在 + 报 storageError」(要注入写库失败,`moveTodosToToday` 是 HomeView 私有方法);
   §1.4「清单开着时不跟数据变」(开着清单时改库)。
10. ~~`moveTodosToToday` 没有镜像单条 `moveTodo` 的「已在目标日 → 跳过」guard~~ 已补(2027-01-01 拍板,见 §6 第 7 条);这条路径(Siri 在清单开着时挪任务)没有自动化用例。
    只在清单开着时条目被别的路径挪到今天才可达——App 内没有这条路径(清单是 modal),Siri intent 理论上能;补之前是对已在今天
    的条目再写一次库(不记推迟)、提示计数含它,现在直接跳过。
11. 「7 天以前」整组放在一张非 lazy 的 `card`(VStack)里,`LazyVStack` 只在直接子视图级 lazy——几百件更早的时滚到底部会
    一次构建全部行,可能有一次可感知卡顿(同上来源)。按天拆卡会改原型单卡视觉、偏离任务书「单独一组」。建议真机
    Instruments 看几百件时的滚动再定。用户 2027-01-01 拍板:**先真机测,卡再改**;本轮不动。

## 8. 2027-01-01 用户拍板(对 §6 / §7 的待决项)

| 项 | 决定 | 落地 |
|---|---|---|
| AX 档位下便利贴放大、× 点不到 | **给便利贴设字号上限**(没选「AX 档不显示」) | `OverdueNoteView` 加 `.dynamicTypeSize(...DynamicTypeSize.large)`;AX3 / XXXL 复跑贴纸均 102.3×53.6 |
| `moveTodosToToday` 缺「已在今天跳过」 | **加一行检查** | 循环里 `calendar.isDate(due, inSameDayAs: today)` 则 `continue` |
| 「7 天以前」整组非 lazy 单卡 | **先真机测再定** | 本轮不动 |
| `overdueDaySections` 的 `?? .distantPast` | **改显式过滤** | `compactMap` 只保留有日期的;+ `testOverdueDaySections_skipsTodosWithoutDate` |
| 清单判「今年」用 `Date()` | **改用 App 的今天** | `OverduePick` / `OverduePickSheet` 多一个 `today`(打开那一刻的 `semanticToday`) |
| SE 清单底部贴边 | 不改 | — |
| 规则表三行无用例 | 不补 | §7 第 9 条 |
