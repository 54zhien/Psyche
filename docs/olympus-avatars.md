# Olympus 希腊神头像（iOS）

Soul / Bot 的希腊神话动态头像，覆盖 15 位奥林匹斯神。参考 Grok Bot 的做法：**不保存模型或贴图，每一帧都用参数化 3D 部件 + 正交投影 + 纯平填色实时算出来**。因此图标在 18pt 列表里、200pt 详情页里、浅色/深色背景上都是同一套几何，不需要多套切图，也不依赖 Blender、WebGL 或 SceneKit。

## 为什么不用 Blender 画

Grok Bot 的"3 渲 2"感来自一个很窄的配方：少量球/胶囊/放样体 → 正交相机 → 每个投影轮廓直接填成纯色块，没有描边、渐变、光照。这种画面里 Blender 的网格细节最终都会被压平成轮廓，收益很低；反而用代码直接构造椭球和挤出轮廓，可以：

- 让眼睛、手、道具、冠冕随身体一起精确位移/旋转/挤压（同一套矩阵）；
- 一个 `frame(...)` 纯函数同时服务 SwiftUI Canvas、单元测试和未来的 SVG/GIF 导出；
- 新增一位神只需要加数据，不用带资源文件或重新导出。

如果以后要做写实、有明显体积光影、复杂材质的 3D 形象，再单独走 Blender → 渲染/烘焙的路线，不混进这套纯平引擎。

## 当前实现

- **角色**：15 位神，token 为 `greek:<name>`：Zeus、Hera、Poseidon、Demeter、Athena、Apollo、Artemis、Ares、Aphrodite、Hephaestus、Hermes、Dionysus、Hades、Persephone、Hestia。每位神 3 种平涂色（body / ivory / accent），配 1 件手持道具、1 个头部配饰和两只悬浮圆手。
- **身体**：每位神 8–11 个椭球叠加成辨识度明确的剪影（宙斯云团+胡须、波塞冬浪花、雅典娜猫头鹰、阿波罗太阳、哈迪斯暗影斗篷等），同色叠加后通过 nonzero 填充自动并成一片。
- **配饰 / 道具 / 手**：配饰与道具是平面轮廓沿 Z 挤出成有厚度的纯色件（王冠、三叉戟、里拉琴、弓、锤子、双蛇杖、雷电等）；手是两颗同色椭球，右手压在道具底部形成"握住"的效果。全部部件共用骨架矩阵，因此会跟着身体一起转动、俯仰、挤压、位移。
- **眼睛**：真实挖孔（`destinationOut`），不是白色贴片——在浅色、暖色、深色背景上分别透出对应底色。支持睁眼、眨眼、弯月笑眼、困倦、惊讶、眯眼。
- **动作系统**：直接移植 Grok Bot 的 28 段动作曲线（cubic-bezier 关键帧，position / rotation / squash / zoom / lids / expression 六条轨道），采样时保留 Grok 的 `zoomDefault = 0.6` 粘性规则；运行时再叠加 13 个 morph（dots / orbit / radar / progress / …）和 53 个状态（idle、listening、thinking、streaming、searching、working、happy、sleeping、focused…）。
- **运行时**：`OlympusRuntime` 每帧按 clip 采样、切换、混合；`OlympusAvatarView` 用 `Canvas + TimelineView` 渲染，小尺寸列表图标（< 28pt）显示静态首帧，大尺寸/常驻场景才启动 24fps 时间轴。
- **配色**：每位神从希腊陶瓶感的 3 色出发（例如宙斯 `#4B5BEF / #FFF7E8 / #F5B93B`）。

### 绘制顺序

每一帧固定 5 个填色批次，每批内所有多边形同向绕序，nonzero 一次填完：

1. 身体（body 墨色）
2. 配饰/王冠（accent 墨色）
3. 眼睛（ivory 墨色，作为身体镂空）
4. 道具（accent 墨色）
5. 手（body 墨色）——放在最后，右手才会盖住道具下端

morph 动画期间，环/点等装饰色会按身体亮度自动切换 accent / body（`OlympusPalette.decorInk`），深色身体（哈迪斯）在暗底上仍清晰。

## 文件

| 文件 | 作用 |
|---|---|
| `src/ios/Agent/Bots/OlympusGeometry.swift` | 矩阵、正交投影、椭球轮廓解析解（2×2 协方差特征分解）、挤出、药丸/眼睛局部形状 |
| `src/ios/Agent/Bots/OlympusRig.swift` | 调色板、部件/骨骼数据结构、`OlympusGod` 名单与 15 位神的 rig + 眼睛数据 |
| `src/ios/Agent/Bots/OlympusClips.generated.swift` / `OlympusStates.generated.swift` | 从 Grok Bot recipes 规范化后生成的 28 段动作/53 个状态数据表 |
| `src/ios/Agent/Bots/OlympusFace.swift` | 眼睛姿态、表情、lids、眨眼曲线 |
| `src/ios/Agent/Bots/OlympusMotion.swift` | clip 采样、混合、运行时状态机（`OlympusRuntime`） |
| `src/ios/Agent/Bots/OlympusDecor.swift` | 13 个 morph 装饰绘制函数 |
| `src/ios/Agent/Bots/OlympusEngine.swift` | 把 pose + 部件投影成 5 个填色批次，纯 `Foundation` |
| `src/ios/Agent/Bots/OlympusAvatarView.swift` | SwiftUI `Canvas` + `TimelineView` 包装，以及选择 sheet |
| `src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift` | 独立 Swift 检查（不依赖 XCTest / SwiftUI） |
| `src/ios/Agent/Session/SoulStore.swift` | `SoulIconView` 识别 `greek:<name>` token 并绘制动态头像 |
| `src/ios/Views/ContentView/Sheets/BotEditorSheet.swift` | Bot 编辑页的 "Greek avatars" 横向选择条 |
| `src/ios/Views/Settings/SoulSettingsView.swift` | Soul 设置 "Change icon" 里的 "Choose Greek Avatar…" |
| `src/ios/Shared/Config/ConfigRegistry+Builtins.swift` | `soul.icon` 配置读写：接受 `greek:<name>` token |

## 添加一位新神

1. 在 `OlympusGod` 增加一个 `case`（rawValue 即 token 后缀，例如 `hebe` → `greek:hebe`）。
2. 在 `palette` 里给它三色配色（body / ivory / accent）。
3. 在 `rig` 里写数据（参考已有 15 位神）：
   - `role: .body` 的椭球：主体剪影（6–11 个即可，注意 18pt 下还能读出来）；
   - `role: .accessory`：冠冕、桂冠、头盔羽饰等，用 `planarOutlines` 挤出或用椭球；
   - `role: .prop`：手持道具轮廓，`center` 放在手边，并给一个自然倾角；
   - `role: .handLeft` / `.handRight`：1–2 个椭球手，需要"握住"时把对应手放在道具之后即可（手永远最后绘制）；
   - `eyes`：`gap / y / z / width / height`，放在主体正面最高点与道具之间。
4. 跑独立检查和边界断言（现有循环会自动覆盖 `allCases` 的所有状态与时间点），并更新联系表预览确认小尺寸可读性。

## 存储与兼容

- 图标值直接写入 SOUL.md frontmatter：`icon: "greek:zeus"`；不是 data URI，也不会生成 `SOUL.icon.png` 侧车文件。
- 解析大小写不敏感、首尾空白忽略；未知 token / 旧版本客户端 / Android 目前会按普通文本显示（本功能明确只做 iOS，不同步 Android 渲染）。
- 表情选择器会把输入归一化成单个 emoji，因此 `greek:<name>` 不会经过它；Bot 编辑页、Soul 设置和 `soul.icon` 配置写入都接受该 token。
- 聊天导出（PDF/HTML）会把希腊头像按图形头像处理，填满头像圆框。

## 验证

```bash
xcrun swiftc src/ios/Agent/Bots/OlympusGeometry.swift \
  src/ios/Agent/Bots/OlympusRig.swift \
  src/ios/Agent/Bots/OlympusClips.generated.swift \
  src/ios/Agent/Bots/OlympusStates.generated.swift \
  src/ios/Agent/Bots/OlympusFace.swift \
  src/ios/Agent/Bots/OlympusMotion.swift \
  src/ios/Agent/Bots/OlympusDecor.swift \
  src/ios/Agent/Bots/OlympusEngine.swift \
  src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift \
  -o /tmp/psyche-olympus-avatar-checks
/tmp/psyche-olympus-avatar-checks
```

CI 的 `.github/workflows/ios-build.yml` 里对应 "Verify Olympus Greek avatars" 步骤；完整 App 编译由同一 workflow 的 Xcode 构建覆盖。

## 设计联系表（CI 预览）

`.github/workflows/olympus-avatar-preview.yml`（手动 `workflow_dispatch` 或 push 路径触发）会编译运行 `OlympusContactSheet`，把 15 位神 × 6 个状态、20–84px 小尺寸、宙斯全 53 状态渲染成一张静态 HTML/SVG 并上传 artifact `olympus-avatar-preview`。联系方式表与 App 共用同一套 `OlympusEngine.frame` 纯函数，但眼睛使用真实 SVG mask，用来在非 iOS 环境里目视检查造型和配色。

工具链：`OlympusContactSheet` 的源码位于 `src/ios/PsycheTests/Standalone/OlympusContactSheet.swift`，它不依赖 SwiftUI，只依赖 `Foundation` + 上面的引擎文件。
