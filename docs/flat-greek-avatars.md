# Flat Greek 希腊神头像（iOS）

Soul / Bot 的希腊神话动态头像，覆盖 15 位奥林匹斯神。这是「纯平矢量」路线（Bloub 风格）：每一帧都由参数化几何实时算出，只包含不透明纯色填充，没有渐变、描边、阴影、蒙版或位图资源。它替代了 App 内旧的 Olympus 渲染器（旧文件保留作为 legacy / 参考）。

## 设计要点

- **纯平填色**：所有 `FlatGreekFill` 都是不透明 RGB 多边形，`Canvas` 里按填充顺序直接画；`evenOdd` 默认 `false`（nonzero winding），不使用 `destinationOut` 或混合模式。
- **没有手，没有武器**：配饰是嵌入身体/头冠的主题徽记（accent 色），根部埋进身体轮廓，异色贴合但深嵌。
- **实心象牙眼**：眼睛是普通的不透明 `ivory` 填色（不是镂空、不是背景挖洞），永远可见；默认上扬版式由引擎的 eye tilt +24° 处理，视图只按返回的 fills 原样绘制。
- **画布**：512×512 设计坐标，身体中心约 `(256, 278)`；视图按 `size / 512` 等比缩放。

## 与 Grok / Olympus 的区别

| | Flat Greek | Grok Avatar | Olympus（legacy） |
|---|---|---|---|
| 造型 | 扁平圆形身体 + 谐波轮廓 + 嵌入式头冠/徽记 | 单一剪影 + 25 形状 / 11 配色 | 椭球堆叠 + 正交投影 + 挤出配饰 |
| 眼睛 | 实心象牙色多边形，永远可见 | 身体镂空（even-odd） | 实心象牙色多边形 |
| 状态/动作 | 13 状态 + 16 表情 + 5 段 idle 循环 | 53 状态 + morph 装饰 | 53 状态 + 28 段动作曲线 |
| 视图 | `FlatGreekAvatarView` | `GrokAvatarView` | `OlympusAvatarView` |

## 文件

| 文件 | 作用 |
|---|---|
| `src/ios/Agent/Bots/FlatGreekModel.swift` | 共享契约：点/矩形/RGB/调色板、`FlatGreekGod`、表情、状态与 `activity(_:)` 映射、Shape/Part/Spec/Pose/Frame |
| `src/ios/Agent/Bots/FlatGreekGeometry.swift` | 轮廓采样、谐波、形状到多边形等几何工具 |
| `src/ios/Agent/Bots/FlatGreekFace.swift` | 实心象牙眼与 16 种表情几何 |
| `src/ios/Agent/Bots/FlatGreekEngine.swift` | 纯 `Foundation` 引擎：`pose` / `render` / `frame` / `previewFrame`、idle 循环 |
| `src/ios/Agent/Bots/FlatGreekCatalog.swift` | 15 位神的 `FlatGreekSpec`（`spec(for:)` / `all`） |
| `src/ios/Agent/Bots/FlatGreekAvatarView.swift` | SwiftUI `Canvas` + `TimelineView` 视图、状态过渡、`FlatGreekGodPicker` / `FlatGreekGodPickerSheet` |
| `src/ios/PsycheTests/Standalone/FlatGreekChecks.swift` | 独立 Swift 检查（不依赖 XCTest / SwiftUI） |
| `src/ios/PsycheTests/Standalone/FlatGreekContactSheet.swift` | 纯 HTML/SVG 联系表预览 |

旧的 `Olympus*.swift` / `Grok*.swift` 仍参与编译（fallback / reference），不要删除。

## Token 与 15 位神

图标值写入 SOUL.md frontmatter：`icon: "greek:<god>"`，解析用 `FlatGreekGod.parse(icon:)`（大小写不敏感、忽略首尾空白）。`SoulIconView` 优先按 `FlatGreekGod.parse` 渲染 `FlatGreekAvatarView`，失败才回退；不生成图片侧车文件。`ConfigRegistry` 的 `soul.icon` 写入已接受 `greek:<name>` token。

神名单（rawValue）：`zeus`、`hera`、`poseidon`、`demeter`、`athena`、`apollo`、`artemis`、`ares`、`aphrodite`、`hephaestus`、`hermes`、`dionysus`、`hades`、`persephone`、`hestia`。

## 状态、表情与 idle 循环

- **13 个状态**（`FlatGreekState`）：`idle`、`thinking`、`working`、`streaming`、`waiting`、`happy`、`celebrate`、`sleeping`、`wink`、`curious`、`surprised`、`confused`、`sad`。
- **活动映射**（`FlatGreekState.activity(raw)`，输入来自 `OlympusActivityCenter.rawState(for:)`）：
  - `sleeping/sleepy/sleep` → `sleeping`；`waiting/blocked/queued` → `waiting`；`failed/error` → `sad`
  - `finished/done/happy` → `happy`；`wave/celebrate` → `celebrate`；`streaming/uploading` → `streaming`
  - `working/coding/writing/running/controlling/computing/reading` → `working`；`searching` → `thinking`
  - `thinking/planning/inspecting/downloading` → `thinking`；`surprised` / `confused` / `curious` 保持同名
  - 其余 → `idle`
- **16 个表情**（`FlatGreekExpression`）：`neutral`、`attentive`、`surprised`、`excited`、`happy`、`laughing`、`angry`、`sad`、`scared`、`wary`、`confused`、`curious`、`proud`、`shy`、`unimpressed`、`sleepy`。
- **idle 循环**（`FlatGreekSpec.defaultCycle`，共约 10.04s）：`idle` 3.2s → `wink` 0.34s → `idle` 2.2s → `curious` 1.5s → `idle` 2.8s。请求状态为 `.idle` 时引擎按 `cycle` 播放，`cyclePosition` 返回当前块。
- **视图行为**：`FlatGreekAvatarView` 在 `animated && !reduceMotion` 时用 `TimelineView(.periodic)` 以 24fps 采样；`botId` 映射活动状态，状态变化在 0.32s 内用 smoothstep + `FlatGreekPose.lerp` 过渡。`overrideState` 用于选择器展示（忽略活动）；无 `animated` / Reduce Motion 时渲染 t=0.6 的静态帧。每个头像按 `god.rawValue + botId` 做确定性相位偏移，避免同屏同步摆动。

## 集成位置

- `src/ios/Agent/Session/SoulStore.swift`：`SoulIconView` 识别 `greek:<god>` → `FlatGreekAvatarView`。
- `src/ios/Views/Settings/SoulSettingsView.swift`：Soul 设置里用 `FlatGreekGodPickerSheet` 选择，保存 `god.iconToken`。
- `src/ios/Views/ContentView/Sheets/BotEditorSheet.swift`：Bot 编辑页 "Greek avatars" 横向条（`FlatGreekGodPicker(style: .strip)`），"Default" 清空 token。
- `src/ios/Views/Chat/ChatExportRenderer.swift`：导出时希腊头像按图形头像填满圆框。
- `src/ios/Agent/Bots/OlympusActivityCenter.swift`：共享活动状态源，无需改动（`rawState(for:)` 已覆盖 15 位 `greek:` 图标）。

## 如何添加一位神

1. 在 `FlatGreekModel.swift` 的 `FlatGreekGod` 加一个 `case`（rawValue 即 token 后缀，如 `hebe` → `greek:hebe`）。
2. 在 `FlatGreekCatalog.swift` 为它写 `FlatGreekSpec`：`palette`（body / accent / ink / ivory）、`harmonics`、`parts`（嵌入头冠/胸徽，遵守无手无武器）、`eye`、`cycle`、`restingExpression`、`bobAmplitude` 等。
3. 运行独立检查与联系表（下面命令 / CI），确认 18px 小尺寸可读且眼睛始终为实心象牙色。

## 验证与预览

独立检查（`ios-build.yml` 中为 "Verify flat Greek avatars" 步骤）：

```bash
xcrun swiftc -O \
  src/ios/Agent/Bots/FlatGreekModel.swift \
  src/ios/Agent/Bots/FlatGreekGeometry.swift \
  src/ios/Agent/Bots/FlatGreekFace.swift \
  src/ios/Agent/Bots/FlatGreekEngine.swift \
  src/ios/Agent/Bots/FlatGreekCatalog.swift \
  src/ios/PsycheTests/Standalone/FlatGreekChecks.swift \
  -o build/flat-greek-checks
./build/flat-greek-checks
```

`.github/workflows/flat-greek-preview.yml` 在 push / pull_request（改动 `FlatGreek*.swift` 或 workflow 本身）及 `workflow_dispatch` 时触发，编译运行 `FlatGreekChecks` 与 `FlatGreekContactSheet`，把静态 HTML/SVG 联系表输出到 `build/flat-greek/index.html` 并上传 artifact `flat-greek-avatar-preview`。
