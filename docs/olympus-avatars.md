# Olympus 希腊神头像（iOS）

Soul / Bot 的希腊神话动态头像。参考 Grok Bot 的做法：**不保存模型或贴图，每一帧都用参数化 3D 部件 + 正交投影 + 纯平填色实时算出来**。因此图标在 18pt 列表里、200pt 详情页里、浅色/深色背景上都是同一套几何，不需要多套切图，也不依赖 Blender、WebGL 或 SceneKit。

## 为什么不用 Blender 画

Grok Bot 的"3 渲 2"感来自一个很窄的配方：少量球/胶囊/放样体 → 正交相机 → 每个投影轮廓直接填成纯色块，没有描边、渐变、光照。这种画面里 Blender 的网格细节最终都会被压平成轮廓，收益很低；反而用代码直接构造椭球和挤出轮廓，可以：

- 让眼睛、手、闪电随身体一起精确位移/旋转/挤压（同一套矩阵）；
- 一个 `frame(...)` 纯函数同时服务 SwiftUI Canvas、单元测试和未来的 SVG/GIF 导出；
- 新增一位神只需要加数据，不用带资源文件或重新导出。

如果以后要做写实、有明显体积光影、复杂材质的 3D 形象，再单独走 Blender → 渲染/烘焙的路线，不混进这套纯平引擎。

## 当前实现（宙斯）

- 身体：9 个椭球（中心云团 + 3 个顶部云峰 + 2 个肩部 + 3 个胡须/云底），同色叠加后通过 nonzero 填充自动并成一片云。
- 王冠：4 块平面轮廓沿 Z 挤出，固定在 z = 86 的额前层。
- 眼睛：象牙白胶囊形，在眼睛局部坐标系里生成后经投影基向量映射，随身体旋转/挤压；支持睁眼、眨眼、弯月笑眼、困倦、惊讶、眯眼。
- 闪电：经典之字形轮廓挤出成有厚度的道具，位于右手上方。
- 手：两颗同色圆球，右手压在闪电底部形成"握住"的效果，左手可挥动。
- 配色：风暴蓝 `#4B5BEF`、象牙白 `#FFF7E8`、金色 `#F5B93B`，共 3 种平涂色。
- 状态：`idle`（呼吸 + 偶发双眨眼）、`happy`、`thinking`、`surprised`、`sleepy`、`wave`；每个状态都有入场回弹 + 稳定循环，全部由时间决定，无随机数。

### 绘制顺序

每一帧固定 5 个填色批次，每批内所有多边形同向绕序，nonzero 一次填完：

1. 身体（body 墨色）
2. 配饰/王冠（accent 墨色）
3. 眼睛（ivory 墨色）
4. 道具/闪电（accent 墨色）
5. 手（body 墨色）——放在最后，右手才会盖住闪电下端

## 文件

| 文件 | 作用 |
|---|---|
| `src/ios/Agent/Bots/OlympusGeometry.swift` | 矩阵、正交投影、椭球轮廓解析解（2×2 协方差特征分解）、挤出、药丸/眼睛局部形状 |
| `src/ios/Agent/Bots/OlympusRig.swift` | 调色板、部件/骨骼数据结构、`OlympusGod` 名单与宙斯 rig 数据 |
| `src/ios/Agent/Bots/OlympusEngine.swift` | 状态动作函数、眨眼曲线、5 个填色批次的帧构建；纯 `Foundation` |
| `src/ios/Agent/Bots/OlympusAvatarView.swift` | SwiftUI `Canvas` + `TimelineView` 包装，以及 Soul 设置里的选择 sheet |
| `src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift` | 独立 Swift 检查（不依赖 XCTest / SwiftUI） |
| `src/ios/Agent/Session/SoulStore.swift` | `SoulIconView` 识别 `greek:<name>` token 并绘制动态头像 |
| `src/ios/Views/ContentView/Sheets/BotEditorSheet.swift` | Bot 编辑页的 "Greek avatars" 横向选择条 |
| `src/ios/Views/Settings/SoulSettingsView.swift` |  Soul 设置"Change icon"里的 "Choose Greek Avatar…" |

## 添加一位新神

1. 在 `OlympusGod` 增加一个 `case`（rawValue 即 token 后缀，例如 `poseidon` → `greek:poseidon`）。
2. 在 `palette` 里给它三色配色（body / ivory / accent），尽量从希腊陶瓶感配色出发，保持纯平、无描边。
3. 在 `rig` 里写数据：
   - `role: .body` 的椭球：主体剪影（建议 6–12 个椭球即可，注意 18pt 下还能读出来）；
   - `role: .accessory`：冠冕、桂冠、头饰等，可用 `planarOutlines` 或椭球；
   - `role: .prop`：手持道具轮廓，`center` 放在手边，`rotationZDegrees` 给一个自然倾角；
   - `role: .handLeft` / `.handRight`：给 1–2 个椭球手；需要"握住"道具时把对应手放在道具之后即可（手永远最后绘制）；
   - `eyes`：`gap / y / z / width / height`，一般放在主体正面最高点与道具之间，保证两眼间距明显。
4. 加完数据先跑独立检查，再把新神加进 `OlympusAvatarChecks` 的名单合法性/边界断言（现有循环会自动覆盖 `allCases` 的所有状态与时间点）。

示例：波塞冬可以复用同一套引擎——身体是 3–5 个海浪椭球 + 胡须，`accessory` 用三叉戟/海豚，`prop` 用手持三叉戟轮廓，手放在道具两侧；不需要改 `OlympusEngine`。

## 存储与兼容

- 图标值直接写入 SOUL.md frontmatter：`icon: "greek:zeus"`；不是 data URI，也不会生成 `SOUL.icon.png` 侧车文件。
- 解析大小写不敏感、首尾空白忽略；未知 token / 旧版本客户端 / Android 目前会按普通文本显示（本功能明确只做 iOS，不同步 Android 渲染）。
- 表情选择器会把输入归一化成单个 emoji，因此 `greek:<name>` 不会经过它；Soul 设置里单独提供希腊头像 sheet。

## 验证

```bash
xcrun swiftc src/ios/Agent/Bots/OlympusGeometry.swift \
  src/ios/Agent/Bots/OlympusRig.swift \
  src/ios/Agent/Bots/OlympusEngine.swift \
  src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift \
  -o /tmp/psyche-olympus-avatar-checks
/tmp/psyche-olympus-avatar-checks
```

CI 的 `.github/workflows/ios-build.yml` 里对应 "Verify Olympus Greek avatars" 步骤；完整 App 编译由同一 workflow 的 Xcode 构建覆盖。
