# Olympus 希腊神头像（iOS）

Soul / Bot 的希腊神话动态头像，覆盖 15 位奥林匹斯神。参考 Grok Bot 的做法：**不保存模型或贴图，每一帧都用参数化 3D 部件 + 正交投影 + 纯平填色实时算出来**。因此图标在 18pt 列表里、200pt 详情页里、浅色/深色背景上都是同一套几何，不需要多套切图，也不依赖 Blender、WebGL 或 SceneKit。

## 为什么不用 Blender 画

Grok Bot 的"3 渲 2"感来自一个很窄的配方：少量球/胶囊/放样体 → 正交相机 → 每个投影轮廓直接填成纯色块，没有描边、渐变、光照。这种画面里 Blender 的网格细节最终都会被压平成轮廓，收益很低；反而用代码直接构造椭球和挤出轮廓，可以：

- 让配饰和眼睛随身体一起精确位移/旋转/挤压（同一套矩阵）；
- 一个 `frame(...)` 纯函数同时服务 SwiftUI Canvas、单元测试和静态联系表预览；
- 新增一位神只需要加数据，不用带资源文件或重新导出。

如果以后要做写实、有明显体积光影、复杂材质的 3D 形象，再单独走 Blender → 渲染/烘焙的路线，不混进这套纯平引擎。

## 当前实现

- **角色**：15 位神，token 为 `greek:<name>`：Zeus、Hera、Poseidon、Demeter、Athena、Apollo、Artemis、Ares、Aphrodite、Hephaestus、Hermes、Dionysus、Hades、Persephone、Hestia。每位神 3 种平涂色（body / ivory / accent）。**没有手、没有武器**：每位神只保留一个嵌入头顶或胸口的主题徽记，根部埋进身体轮廓（深嵌不留缝、同色融合或异色贴合）。
- **身体**：每位神 8–11 个椭球叠加成辨识度明确的剪影（宙斯云团+胡须、波塞冬浪花、雅典娜猫头鹰、阿波罗太阳、哈迪斯暗影斗篷等），同色叠加后通过 nonzero 填充自动并成一片。
- **配饰（单件嵌入徽记）**：配饰是一组平面轮廓沿 Z 挤出成有厚度的 accent 色件，`accessoryZ` 位于头部平面。设计上全部是神格本体的象征物，不再有手持道具或悬浮圆手：宙斯三尖冠、赫拉孔雀羽扇冠、波塞冬浪卷、德墨忒尔麦穗、雅典娜橄榄叶环、阿波罗日轮+胸徽里拉琴、阿耳忒弥斯月牙、阿瑞斯莫霍克羽冠+额带、阿佛洛狄忒胸徽镜+花冠、赫淮斯托斯胸徽锤+炉火冠、赫尔墨斯翼盔+胸徽双蛇杖、狄俄尼索斯葡萄藤+松果杖徽、哈迪斯水晶冠、珀耳塞福涅石榴+叶冠、赫斯提亚炉火。
- **眼睛**：**实心象牙白（ivory）路径**，永远画在身体与配饰之上，在所有背景上都清晰可见。支持 9 种表情（neutral / happy / sad / sleepy / surprised / calm / squinted / confused / inspecting）、`lids` 眨眼、gaze 偏移，以及运行时的环境自动眨眼（0.26s，ease `.42 0 .58 1`，闭眼 0.117s）。表情自带闭眼弧线（happy / sleepy 等）时忽略 lids。
- **动作系统**：完整移植 Grok Bot 的 28 段动作曲线（cubic-bezier 关键帧，position / rotation / squash / zoom / lids / expression 六条轨道）、13 个 morph 装饰与 53 个状态；采样保留 Grok 的 `zoomDefault = 0.6` 粘性规则、`fitScale = 1.75`（0.6 映射到约 60% 画布占位）、位移/挤压锚点按主体半径归一、状态间 0.35s 平滑桥接与半隐式欧拉弹簧（120Hz 固定子步）。
- **运行时**：`OlympusRuntime` 每帧按 clip 采样、切换、混合，处理状态悬停（blocked→drowsy、waking→idle、finished→idle 等）、自动眨眼与环境装饰；`OlympusAvatarView` 用 `Canvas + TimelineView` 渲染（15 / 24 / 30 fps，按尺寸选择），Reduce Motion 或 `animated: false` 时回退为静态帧。传入 `botId` 时实时状态来自 `OlympusActivityCenter`；没有 `botId` 时使用 `botState` 或简化 `state` 预设。
- **配色**：每位神从希腊陶瓶感的 3 色出发（例如宙斯 `#4B5BEF / #FFF7E8 / #F5B93B`）。

### 绘制顺序

每一帧由纯 `OlympusEngine.frame` 生成，`OlympusAvatarView` 只按顺序把多边形填成不透明纯色（`FillStyle(eoFill: false)`），**不使用 `destinationOut`、mask 或混合模式**：

1. 背景装饰（morph 的 back 层，dots / orbit / radar / progress 等）
2. 身体（body 墨色；morph 过半时切换为 `decorInk`）
3. 嵌入配饰（accent 墨色，morph 过半时收起）
4. 实心象牙眼（ivory 墨色，morph 过半时收起）
5. 前景装饰（morph 的 front 层，pencil / bang / chevrons 等）

morph 动画期间，装饰的 ivory 自动映射为 `decorInk`（按身体亮度在 accent / body 间切换），深色身体（哈迪斯）在暗底上仍清晰；morph 运行时眼睛与配饰隐藏。

## 文件

| 文件 | 作用 |
|---|---|
| `src/ios/Agent/Bots/OlympusGeometry.swift` | 矩阵、正交投影、椭球轮廓解析解（2×2 协方差特征分解）、挤出、药丸/眼睛局部形状 |
| `src/ios/Agent/Bots/OlympusRig.swift` | 调色板、部件数据结构、`OlympusGod` 名单与 15 位神的 rig（body / accessory / eyes） |
| `src/ios/Agent/Bots/OlympusClips.generated.swift` / `OlympusStates.generated.swift` | 从 Grok Bot recipes 规范化后生成的 28 段动作/53 个状态数据表 |
| `src/ios/Agent/Bots/OlympusFace.swift` | 实心象牙眼睛多边形：表情、lids、gaze |
| `src/ios/Agent/Bots/OlympusMotion.swift` | clip 采样、混合、自动眨眼、运行时状态机（`OlympusRuntime`） |
| `src/ios/Agent/Bots/OlympusDecor.swift` | 13 个 morph 装饰绘制函数 |
| `src/ios/Agent/Bots/OlympusEngine.swift` | 把 pose + 部件投影成填色批次，纯 `Foundation` |
| `src/ios/Agent/Bots/OlympusAvatarView.swift` | SwiftUI `Canvas` + `TimelineView` 包装、`botId` 实时状态、`OlympusGodPickerSheet` |
| `src/ios/Agent/Bots/OlympusActivityCenter.swift` | 主干的 Bot 活动 → 53 状态映射（`rawState(for:)` 供头像读取） |
| `src/ios/PsycheTests/Standalone/OlympusAvatarChecks.swift` | 独立 Swift 检查（不依赖 XCTest / SwiftUI） |
| `src/ios/PsycheTests/Standalone/OlympusContactSheet.swift` | 纯 HTML/SVG 设计联系表（无 mask，直接画眼睛） |
| `src/ios/Agent/Session/SoulStore.swift` | `SoulIconView` 识别 `greek:<name>` token 并绘制动态头像（可带 `botId`） |
| `src/ios/Views/ContentView/Sheets/BotEditorSheet.swift` | Bot 编辑页的 "Greek avatars" 横向选择条 |
| `src/ios/Views/Settings/SoulSettingsView.swift` | Soul 设置 "Change icon" 里的 "Choose Greek Avatar…" |
| `src/ios/Shared/Config/ConfigRegistry+Builtins.swift` | `soul.icon` 配置读写：接受 `greek:<name>` token |
| `src/ios/Views/Chat/ChatExportRenderer.swift` | 导出时把希腊头像按图形头像填满圆框 |

## 添加一位新神

1. 在 `OlympusGod` 增加一个 `case`（rawValue 即 token 后缀，例如 `hebe` → `greek:hebe`）。
2. 在 `palette` 里给它三色配色（body / ivory / accent）。
3. 在 `rig` 里写数据（参考已有 15 位神）：
   - `body`：8–11 个椭球拼出主体剪影（首位 `isMain: true` 的 `radii.x` 兼作位移/挤压参考半径），注意 18pt 下还能读出来；
   - `accessory`：唯一一件嵌入头/胸的主题徽记轮廓（y 向上、模型坐标），根部落进身体轮廓内；`accessoryZ > 0`；只使用 accent 墨色，不再添加手、武器或外部道具字段；
   - `eyes`：`gap / y / z / width / height`，放在主体正面的上半部，确保象牙眼完全落在 body 内。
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

`.github/workflows/olympus-avatar-preview.yml`（手动 `workflow_dispatch` 或 push 路径触发）会编译运行 `OlympusContactSheet`，把 15 位神 × 6 个状态、20–84px 小尺寸、宙斯全 53 状态渲染成一张静态 HTML/SVG 并上传 artifact `olympus-avatar-preview`。联系表与 App 共用同一套 `OlympusEngine.frame` 纯函数；眼睛直接画为 ivory 路径（无 mask、无镂空），用来在非 iOS 环境里目视检查造型和配色。

工具链：`OlympusContactSheet` 的源码位于 `src/ios/PsycheTests/Standalone/OlympusContactSheet.swift`，它不依赖 SwiftUI，只依赖 `Foundation` + 上面的引擎文件。
