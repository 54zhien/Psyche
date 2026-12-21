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
