# a11y identifier 修复的层级证据

`docs/home-a11y-identifier-results.md` 引用的原始 dump。全部采自 iPhone 17 Pro 模拟器（iOS 26.5，Xcode 26.6），中文界面，同一份预置数据（今天 1 条、明天 1 条、后天 1 条），2026-12-10 同一天先后采完改前、改后两套。

| 目录 | 采集方式 | 说明 |
|---|---|---|
| `xcui-before/` `xcui-after/` | UI 测试进程里的 `app.debugDescription` | XCUITest 看到的树（元素类型、identifier、label、frame）。已去掉指针地址和尾部的 `Path to element`。 |
| `inapp-before/` `inapp-after/` | app 进程内遍历 key window 的 `accessibilityElements` | 比 XCUITest 多出 hint、traits、自定义动作、容器类型——VoiceOver 实际读的就是这些。只保留 SwiftUI 节点和列表的 UICollectionView，省略 UIKit 装饰视图。 |

`before` = `origin/main` @ `6e34a5c3`（代码同 `644c263e`）。`after` = 本分支代码。采集时 app 里带了一段只读的取证脚手架（订阅 Darwin 通知后导出树），不参与渲染，没有进提交。

文件名对应状态：

| 文件 | 状态 | 有改前 dump |
|---|---|---|
| `1-today` | 今日 tab，有待办 | 是 |
| `2-calendar-expanded` | 日历 tab 展开 | 是 |
| `3-calendar-collapsed` | 日历 tab 收起（周条 + 列表） | 是 |
| `4-input-panel` | 输入面板展开（录音模式） | 是 |
| `5-confirm-sheet` | 确认弹窗 | 是 |
| `6-empty-today` | 空库，今日 tab | 是 |
| `7-empty-calendar-expanded` | 空库，日历 tab 展开 | 是 |
| `8-toast` | 添加成功 toast（「1 件事都记到 明天 了」+「去看看」） | 是 |
| `9-calendar-error-today-tab` | 日历加载失败态，今日 tab | 否（基线无法在不改代码的前提下进入） |
| `10-calendar-error-calendar-tab` | 日历加载失败态，日历 tab | 否（同上） |

错误态靠临时启动参数强制进入，产品代码里没有保留该参数。

`inapp-*.txt` 首行 `voiceOverRunning=false` 表示采集时 VoiceOver 未运行。另做过一轮 VoiceOver 开启时的采集（见结果文档 §6），结论与关闭时逐项一致，原始文件未入库。

读 `inapp-*` 时注意：基线下首页所有元素平铺在宿主视图下（没有 `el=false` 的容器行），改后多出 `HomeRootView` / `HomeHeader` / `MonthHomeView` 等容器行，缩进体现层级。
