# Lessons

## 侧边对话（2026-12-20）
- 不要把关键状态（面板上下文）的建立挂在浮层宿主自己的 `onAppear`/`onChange` 上：宿主晚出现、被裁剪或重建时，胶囊和入口会静默失效。由页面状态的所有者（ContentView）显式推送，入口方法自身也要能从 store 兜底解析。
- 跨层级浮层放到窗口级 `UIHostingController`（复用已验收的 FloatingMediaSheet 模式），不要依赖 `NavigationStack` 内的 `.overlay`。
- 删除文件时同步清理 `project.pbxproj` 引用与静态检查 allowlist，避免 CI 构建到缺失文件。

## 键盘与顶栏（2026-12-20）
- 首页 Dock 的键盘联动用系统 keyboard safe area（按“首页是否拥有键盘”条件 `ignoresSafeArea`），不要手动观察键盘 frame 补位。
- 导航栏按钮要由当前页自己的 `.toolbar` 声明，不要从 `.background` 子视图外挂 `UIBarButtonItem`。

## 窗口级浮层与旧接口清理（2026-12-21）
- 窗口级 `UIHostingController` 的 `isUserInteractionEnabled` 只能在其自身 UI 实际可见时开启；常驻的胶囊类小控件应使用独立紧凑宿主（限定命中矩形 + 容器 `hitTest` 透传），否则整窗宿主会吞掉下层导航、工具栏和退出手势。
- 删除旧渲染器/旧头像接口前先做符号依赖审计：保留被新渲染器复用的共享运行时（如 Grok 仍依赖的 `OlympusGeometry` / `OlympusClips` / `OlympusStates` / `OlympusFace`(仅表达式) / `OlympusMotion` 及 `OlympusActivityCenter`），同步清理 CI 文件列表、文档与独立检查。
- 移除 emoji/图片头像渲染后，不要把 `SoulIconView` 继续用于房间 `room.icon` 的 emoji 回退——改为内联 `Text`，否则 emoji 会退化成 sparkle。

## 首页焦点、返回闪烁与头像清理（2026-12-21，第七轮）
- 父子共享焦点状态必须让真正被绑定的 TextField 直接绑定父级 `FocusState.Binding`（`.focused(externalBinding)`）；子视图用另一个 `@FocusState` 再写回 binding 不会更新父值，也不会触发父级 `.onChange`。
- 避免让根 ContentView 直接持有键盘观察 `@StateObject` 并把读数传给首页玻璃控件：聊天键盘收起时的连续 @Published 会重渲染首页导致 pop 闪烁。改为独立小视图（`HomeKeyboardBridge`）观察，且仅在首页拥有键盘时上报读数；同时不要让不 host 的观察值在 transition 中变化。
- 导航返回时不要改动首页视图树结构（如条件插入 `if navigationPath.isEmpty` 的子视图）或对 scroll-edge 重新 settle；`PsycheEdgeFade` 对同一 ScrollView 重新挂载应保留已 engage 状态跳过 1pt nudge。
- 可拖动收起的条带：用独立裁剪的外层视口把内容 offset/opacity 限制在自身区域（保证不会盖住旁边的固定按钮）；只有内容处于 leading edge 时才认领右滑手势，手势起点偏移要减去 claim 时的 translation 以免跳变。
- 删除数据字段时同步检查 CRLF 文件的混合换行（node 字符串拼接用 `\n` 会混入 LF）；`git diff --check` 对 CRLF 原文件的 added 行会报 trailing whitespace 属仓库现状。手动改 xcstrings 必须文本级删块或保留 Xcode 的 `"key" :` 格式，`JSON.stringify` 重排会产生十万行 diff。
- Swift 里 `PsycheMotion.resolved` 返回 `Animation?`；保存它做中间变量时显式标 `Animation?`，否则 `withAnimation(spring)` 编译失败。

## 全面功能与内核审查（2026-12-21，第八轮）
- 源码扫描型 standalone 测试会直接断言源码子串（含换行与缩进）：修改被断言的方法后，要在 `src/ios/PsycheTests` 里 grep `contains(`/`index(`/`range(of:` 并同步断言；只改行为、不改文案也会打破断言。
- Windows 上 `static_check.py` 的相对路径必须转成 `/` 再与 allowlist 比对；长命令与多行脚本写到 `D:\PiDev\.tmp\` 再运行，避免 Git Bash 引号/编码问题。
- 本机括号平衡脚本对 Swift raw string `#"""..."""#` 会误报；用 `git diff` 确认实际改动范围后再判定。
- 同步出站记录要沿真实 hydrate 路径核对字段：SQL SELECT 少列不会报错，只会静默传 nil（如 `loadSingleMessage` 缺模型归属四列）。旁路写入（如 `restoreMessage` 直写 DB）不会自动 `markDirty`，需要在调用方显式补。
- 取消路径上的 `defer` 不要无条件还原状态：被用户 Stop 取消的压缩应保持 `isProcessing = false`（用 `Task.isCancelled && userDidCancel` 区分），并在取消后恢复 promptQueue drain。

## 首页渐隐恢复与导航栏状态切换（2026-12-22，第九轮）
- scroll-edge 宿主离开窗口后系统会丢弃 `.soft` 效果，页面重新挂载必须再次 settle；不要为了消除 pop 闪烁而跳过 settle（第七轮跳过导致首页顶/底渐隐一起消失）。正确做法是用 `transitionCoordinator` 把 1pt nudge 推迟到 push/pop 过渡结束再执行，用 token 让 completion 与兜底定时器互斥。
- iOS 26/27 `NavigationStack` 中「根页面 `.toolbar(.hidden)` + 聊天页显示导航栏」会在 interactive pop 时切换导航栏显隐，造成聊天页顶栏控件左移。根治是根页面保留空的透明导航栏（`.toolbar(.visible)` + `.toolbarBackground(.hidden)`），自绘顶栏用 `.ignoresSafeArea(.container, edges: [.top, .bottom])` + 状态栏高度手动补 inset，并关闭空导航栏 hit testing 避免截走顶栏触摸（push/离窗时恢复）。

## 首页收件箱与筛选按钮（2026-12-22，第十轮）
- SwiftUI `Menu` 既要有主操作又要长按菜单时，用 `Menu { ... } label: { ... } primaryAction: { ... }` 多尾随闭包（主操作直接触发，长按弹菜单）。
- Swift 6 模式下把非 Sendable 模型（`ChatSession` / `PendingAsk`）传给纯静态解析函数会触发并发检查；解析器整体标 `@MainActor` 即可在首页/收件箱主线程上下文安全调用。
- SwiftUI `.task` 里需要改写 `@State` 时，把 `await` 与赋值包进一个 `@MainActor` 方法再调用，避免在 `@Sendable` 闭包里直接触碰隔离状态。
- `scripts/add_localization.py` 在 Git Bash 的 GBK 控制台下写入成功后在打印 ✅ 时抛 `UnicodeEncodeError`；以 `git diff` 和 JSON 校验为准确认已写入，必要时设 `PYTHONIOENCODING=utf-8`。
- 房间 Bot 的合成会话 id 形如 `room-\(roomId)-\(botId)`（见 `ChatStore+Rooms.swift`）；收件箱据此把房间审批/提问/出错归并到房间路由，并排除房间会话的持久化错误（由房间 no-signal 活动覆盖）。

## 首页键盘、渐隐与顶栏点击回归（2026-12-23，第十一轮）
- 根视图忽略容器安全区后，不要指望 SwiftUI keyboard safe area 去收缩 `.overlay` 里的 `GeometryReader`；真机上 dock 不会动。根无条件 `.ignoresSafeArea(.keyboard, edges: .bottom)`，用 `HomeKeyboardReading.overlapHeight` 实测重叠手动抬升 dock 与底部渐隐（`overlap + clearance`），滚动底部 inset 用同一读数；pushed chat 的键盘仍靠 `homeOwnsKeyboard` 读数门控隔离。
- 首页是自绘悬浮顶栏/底栏 + 透明空导航栏，iOS 26 `.soft` scroll-edge host 在其上不可靠；保留 host 的同时叠加 `PsycheEdgeFadeBar`（`allowsHitTesting(false)`）作为确定性渐隐，层序在 ScrollView 之上、悬浮顶栏/底栏之下，高度按安全区 + 顶/底栏 + extra 计算，底部随键盘 lift 同曲线动画。
- 栈根保留透明导航栏时，只关 `UINavigationBar.isUserInteractionEnabled` 或只走 responder chain 找导航控制器不够：栏包装层/兄弟 chrome 仍会截走顶栏按钮触摸，且 responder chain 可能拿不到栈的导航控制器。改为关闭 bar + 其到 `navigation.view` 的祖先包装 + 页面宿主之外的顶层兄弟视图交互，导航控制器先查 responder chain 再退回 `window.rootViewController` 递归 containment；push/离窗/换栏时恢复原值。
- 跨分支参考别人未编译过的修复时要先查 CI 记录：keyline `5bbdb633` 虽写了同类修复，但 `topFadeHeight` 在 `topSafeArea` 声明前引用且该提交未跑过 CI；移植时调整顺位并补本地静态校验。
