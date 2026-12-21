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
