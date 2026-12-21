# Flat Greek 希腊神头像（iOS）· v3

Soul / Bot 的希腊神话动态头像，覆盖 15 位奥林匹斯神。v3 在 v2「Cel-shaded clay / enamel relics（平涂陶土与珐琅浮雕）」基础上把每位神的身体升级成其神域象征的形态（Domain-form clay gods），并加上头饰之外的身体服饰与勋章。每一帧由 `Foundation` 纯数学实时算出，只包含不透明纯色多边形填充——没有渐变、模糊、滤镜、描边叠加、蒙版或位图资源；所谓「体积」全部来自硬边月牙阴影和斜面挤出。它替代了 App 内旧的 Olympus 渲染器（旧渲染器与旧 `OlympusAvatarView` / `OlympusEngine` / `OlympusRig` / `OlympusDecor` 已删除）。

## v3 造型升级：神域形态与全身配饰

1. **身体剪影就是象征**：每位神用 4–10 个陶土球（`FlatGreekLobe`）拼出可辨识的神域轮廓，而不只是「圆球 + 头饰」。例如 Apollo 是八道日芒环绕的太阳盘、Poseidon 是带浪冠和浪尖的水滴、Dionysus 是带瓶耳与瓶口的双耳细颈陶瓶、Hephaestus 是带砧角/砧腰/砧脚的铁砧、Hermes 是上下双翼的展翼形、Persephone 是六瓣春花、Artemis 是带内弯月角的新月摇篮、Athena 是带耳羽簇/收翼/尾羽的猫头鹰、Demeter 是麦穗捆、Hera 是钟形裙袍。
2. **身体配饰不止头饰**：`FlatGreekCatalog` 用 `backPart / frontPart / bodyPart` 区分层。`bodyPart` 固定在 `front` 层且 `swing: 0`（不绕头冠枢轴 `(0, 0.55)` 摆动），把服饰与徽章直接「钉」在陶土上：Hera 的 peplos 腰带、三道裙褶、下摆、侧胸针（金 + 珐琅芯）；Aphrodite 的珍珠斜带、臀部玫瑰胸针、扇贝槽；Ares 的斜挎带与战徽星芒、肩甲铆钉；Hermes 的 chlamys 披巾、斗篷扣与信使徽章；Hades 的斗篷扣链与紫晶胸扣；Persephone 的侧腰石榴胸针与额心花蕊；Hestia 的编织披肩与炉火徽章；Athena 的翼斑与羊皮盾徽；Apollo 的里拉琴徽章；Demeter 的麦壳与丰收徽章；Poseidon 的水光条、贝壳徽章与泡沫；Zeus 的闪电胸带；Hephaestus 的炉火余烬与铆钉；Dionysus 的瓶身束带、藤叶、3-2-1 葡萄串与瓶耳；Artemis 的星点与月亮胸针。所有五官周围保持留白，避免居中饰物被读成鼻子或嘴。
3. **形状语言（v3 定型）**：剪影两两 IoU 上限 0.88（实测最大 0.823，dionysus/persephone）。

| 神 | 身体形态 | 头饰 | 身体配饰（服饰 / 徽章） |
|---|---|---|---|
| Zeus | 风暴云团（7 个云团球 + 主球） | 三尖金冠 + 加厚冠带与高光 | 淡金闪电胸带（`accentLight`） |
| Hera | 钟形裙袍（肩、裙摆、裙边 8 球） | 五根孔雀羽扇（扩宽羽片 + 羽眼 + 深色羽心）+ 眉带宝珠 | peplos 腰带、三道裙褶（`accentShade`）、下摆、侧胸针与珐琅芯 |
| Poseidon | 水滴（主球 + 锥形尖端 + 顶滴 + 两侧浪花） | 三簇碎浪卷冠 + 浪花高光 | 水滴高光条、贝壳徽章（三瓣圆叶）、三颗泡沫 |
| Demeter | 麦穗捆（麦穗球 + 主球） | 粗麦粒麦穗 + 两片侧麦粒 + 眉带 | 两片麦壳叶（`bodyLight`）、丰收徽章与芯 |
| Athena | 猫头鹰（耳羽簇、收翼、尾羽、主球） | 五片金橄榄叶月桂 + 高光 + 眉带 | 翼板（`bodyLight`）、翼斑、羊皮盾徽与菱形芯 |
| Apollo | 太阳盘（8 道日芒球长短相间 + 主球） | 细额环 + 高光 + 菱形额宝 | 右胸里拉琴徽章（圆底 + 双臂 + 琴箱 + 横梁 + 弦） |
| Artemis | 新月摇篮（两侧内弯月角 + 腹球 + 主球） | 月牙额冠 + 内圈高光 + 三颗四芒星 | 星点、月亮胸针（含月牙嵌件 `accentShade`） |
| Ares | 战盔半身（肩甲、颊甲、下颌、主球） | 后掠金鬃冠 + 两道高光 + 额心宝石 | 斜挎带（baldric）、战徽圆章 + 四芒星芯、肩甲铆钉 |
| Aphrodite | 扇贝扇（铰部 + 外肋/侧肋 5 球 + 主球） | 珍珠额冠（眉带 + 顶珠） | 贝壳槽（`accentShade`）、六颗珍珠斜带、玫瑰胸针（五瓣圆叶 + 花芯） |
| Hephaestus | 铁砧（砧角、砧腰、砧座三球、主球） | 三簇炉焰 + 浅色焰芯 | 砧座饰带 + 高光、余烬口、两颗铆钉 |
| Hermes | 展翼（上下双翼 + 尾球 + 主球） | 眉带 + 宝石 | 翼面高光 ×4、chlamys 披巾（`bodyLight`）、斗篷扣与芯、信使徽章 + 菱形芯 |
| Dionysus | 双耳细颈陶瓶（瓶足、瓶口、瓶颈、双肩、瓶腹、瓶耳） | —（瓶口藤叶 + 高光） | 瓶身束带与高光、3-2-1 葡萄串（`bodyLight`）、三片瓶口藤叶 |
| Hades | 高领斗篷（兜帽、帽尖、侧披、下摆、主球） | 五枚紫水晶 + 三道晶面高光 | 斗篷扣链、紫晶胸扣、两缕幽魂火（`accentLight`） |
| Persephone | 六瓣春花（六片花瓣球 + 花心主球） | 额心三瓣花蕊 + 花心点 | 四片春叶 + 叶脉高光、侧腰石榴胸针 + 萼冠 + 高光 |
| Hestia | 炉火（底部余烬三球 + 两簇侧焰 + 中焰 + 主球） | 三簇金焰 + 浅色焰芯 | 编织披肩（`bodyLight`）、炉火圆徽 + 焰芯、三颗火星（菱形 + 四芒星） |

## v2 相对 v1 的三处修正（继承）

1. **平面立体感**：每位神由 4–10 个「陶土球」（`FlatGreekLobe`）堆叠，每个球先画底色椭圆，再画受光侧硬边轮廓高光（`light` 色），最后画硬边月牙阴影（在椭圆单位空间里解析计算；静止主光为左上 `normalize(-0.60, 0.80)`，动画中主光可绕形态旋转并改变强度）。所有配饰都是硬边实心体，带斜面挤出副本（静止方向 `(0.030, -0.034)`，随主光旋转与伸缩）。全套 15 位神共享同一套 8 色调色板，没有任何渐变/模糊/滤镜，也不靠描边堆层次。
2. **清晰层级**：剪影 → 头冠 + 身体服饰/徽章 → 2–3 个高对比珐琅点缀 → 干净的脸部留白。头带、月桂、羽冠、晶体都从眉线或身体轮廓里长出来（`layer: .back` 在身体之后、`.front` 在身体之前），不是浮在表面的贴纸。
3. **有意图的形状语言**：每位神有独立母题与轮廓，见上表；剪影两两 IoU 上限 0.88。

### 朝向、眼睛摆放、凝视与主光跟随

- 每位神都有轻微右倾（`leanDegrees` 为 −4° 或 −5°），配饰随身体一起倾斜。
- **眼睛锚点居中、静止眼对水平**：`FlatGreekSpec.face` 是整对眼睛的锚点（不是偏移量），15 位神都在主头部陶土球中心正上方（`x = 0.00`，`y = 0.13–0.15`，约主球半径的 0.20–0.24 高度处）；表情预设里的 `centerX / centerY` 都是相对该锚点的小偏移（`neutral` 为 `0, 0`）。参照官方 Grok face kit，所有预设 `pairTilt = 0`、两眼槽位等高，`roll` 除有意的表情斜度外为 0；引擎传入 `tiltDelta = pose.eyeTilt − spec.leanDegrees` 抵消身体右倾，所以静止时两眼等高并排（不是一高一低）、居中在主球正上方；动画时 `pose.eyeTilt / rotationDegrees` 仍会让眼对临时倾斜。
- **gaze 是真正的位移**：`FlatGreekFace.gazeTravel = (0.17, 0.11)` rig 单位（|gaze| = 1 时），gaze 把整对眼睛在脸上平移；`pose.faceOffset` 提供额外的眼对平移（状态用来做更大的左右扫视）。静止帧（`FlatGreekPose(state: .idle, expression: restingExpression)`，gaze = 0）眼睛居中；动画一开始眼睛就明显在脸上滑动。
- **身体跟随**：引擎用同一个眼睛位移向量 `look = eyeDisplacement(gaze, faceOffset)` 对全部陶土球和配饰做平滑弯曲——底部只跟随 6%，越往上越多，头冠约 40%（`followFactor(y)`）。眼睛相对脸仍有约 70% 的位移，看起来就是「眼睛先动，身体朝视线方向倾过去」。
- **主光是显式动画通道**：`FlatGreekPose` 有 `lightSwing`（主光绕形态逆时针旋转的度数，静止方向为左上）与 `lightGain`（主光强度，1 = 静止，钳制 0.70–1.35）。合成角度为 `lightAngleDegrees = clamp(lightSwing + 90·look.x − 52·look.y − pose.rotationDegrees, ±48°)`，`FlatGreekRig.keyLight(swingDegrees:)` 给出旋转后的光向量，并同步驱动四处：月牙阴影用旋转后的光重新解析求解（厚度 × `lightGain`，`shadowPolygon` 钳制在 0.08–0.52）、受光侧细轮廓高光（`light` 色，负光向量 + 内椭圆 0.972 解析求解，`lightGain` 越大高光越细，`highlightPolygon`）、配饰斜面挤出方向绕光旋转且长度 ∝ `lightGain`。`− pose.rotationDegrees` 抵消姿态旋转，让光在屏幕上保持固定——身体歪头时阴影与高光沿轮廓滑动。idle 中主光按 `25°·sin(2πt/6.8+0.3)` 绕行、强度 `1 ± 0.16` 呼吸；12 个非 idle 状态各有独立编排（幅值 10–26°，±7–16%）。
- 全部纯平填色：`evenOdd` 默认 `false`，不使用 `destinationOut` 或混合模式。

### 实心象牙眼

- 两只眼睛永远是最后绘制的两块不透明 `ivory` 填充——由「二次贝塞尔中心线扫成圆帽带」（`FlatGreekFace.bezierStroke`）生成，不是镂空、不是挖洞。
- 16 个表情预设（`FlatGreekExpression`）全部是实心形状：水平高胶囊（`neutral / attentive / surprised / excited / proud / shy`）、加宽 ∩ 笑眼（`happy / laughing`，两弧之间留出明确空隙）、∪ 睡眼（`sleepy`）、有意斜眉（`angry` 外高内低 `\ /`，`rollLeft 14 / rollRight −14`；`sad` 内高外低 `/ \`，`rollLeft −18 / rollRight 18`）、侧目警惕与困惑大小眼、平直无语线等。所有预设的左右眼都保持间距：渲染后左右眼多边形边界最短距离 ≥ 4pt（`happy` 间隙 0.49、`laughing` 0.52、`sleepy` 0.445 rig 单位，约眼对宽度的 15%），不会粘成一个「m」。
- **参考眨眼节奏**：0.26s 窗口内快速闭合（smoothstep 0.0795s 到 0.10 开度）→ 保持 0.0708s → 0.1097s 内睁开并带官方 `openOvershoot` +6% 回弹再落回 1（闭合明显快于睁开）；非对称节奏来自官方 Grok face kit 的 `phaseWindow / blinkCurve / openOvershoot`。
- 调色板强制约束：象牙色亮度 ≥ 0.85，body 与 ivory 的亮度对比 ≥ 2.0:1（因此在 v2 中把 9 个中调 body 压深，让 20–28px 小尺寸下眼睛仍然醒目），body 与 ivory RGB 距离 ≥ 0.45。

## 引擎管线

1. **Rig 几何**（`FlatGreekEngine.buildRigGeometry`，rig 单位：+x 向右、+y 向上、身体半径约 1）：
   `back` 配饰 → 每个陶土球（底色椭圆 → 受光侧轮廓高光 `light` → 月牙阴影 `shade`；`shade == 0` 的球不发射高光/阴影）→ `front` 配饰（斜面阴影副本 + 底色；`extrude == false` 的珐琅高光不挤出）→ 最后两只象牙眼。进入这一步前先由 `gaze` / `faceOffset` 算出 `look`，再由 `pose.lightSwing / lightGain` 与 `look / rotationDegrees` 得到摆动的光向量 `light`、强度 `gain` 与斜面向量 `bevelVec`；所有非眼睛多边形都经 `warpedPolygon(_, look:)` 跟随视线，月牙阴影与轮廓高光用摆动后的光方向解析求解（`shadowPolygon` / `highlightPolygon`）。
2. **自动适配**（`restFit`）：用静止姿态（`restingExpression`、lean 已应用）计算整体包围盒，等比缩放居中进 512×512 画布上的 448pt 方框（`fitSize = 448`，中心 256,256），再翻转 y 映射到屏幕坐标。
3. **姿态变换**：`translate(pose.translation) ∘ rotate(lean + pose.rotationDegrees) ∘ scale(scaleX, scaleY)`，保证缩放/旋转都围绕身体原点。
4. **确定性**：所有通道都是 `time` 的周期函数加每位神的固定相位偏移（`idx * 0.37`）；无随机数、无全局可变状态。同一 `(spec, pose, time)` 必然得到同一帧。
5. **公开 API**（`FlatGreekAvatarView` 依赖，保持稳定）：`FlatGreekEngine.previewFrame(god:state:time:)`、`pose(spec:state:time:)`、`frame(spec:state:time:)`、`render(spec:pose:time:)`、`FlatGreekPose.lerp(_:_:t:)`、`FlatGreekCatalog.spec(for:)` / `allSpecs()` / `colors(for:)`、`FlatGreekEngine.canvasSize`（512）。

## 文件

| 文件 | 作用 |
|---|---|
| `src/ios/Agent/Bots/FlatGreekModel.swift` | 共享契约：点/矩形/RGB/调色板（含覆盖项）、`FlatGreekGod`、16 表情、13 状态与 `activity(_:)` 映射、`FlatGreekLobe`、`FlatGreekRigPart`、`FlatGreekSpec`、`FlatGreekPose`（含 `lightSwing / lightGain`）/ `lerp`、`FlatGreekFrame` |
| `src/ios/Agent/Bots/FlatGreekGeometry.swift` | `FlatGreekRig`：调色板派生（`deriveColors`）、2D 仿射、花瓣/叶/麦穗/水晶/弧带/月牙/矩形/星形等多边形构造、解析月牙阴影 `shadePolygon(for:light:innerScale:)`（同一求解器反向用于受光侧轮廓高光） |
| `src/ios/Agent/Bots/FlatGreekFace.swift` | 弯胶囊象牙眼、16 个表情预设、眼睛对放置与位移（`gazeTravel`、gaze / faceOffset / tilt / openness / roll） |
| `src/ios/Agent/Bots/FlatGreekEngine.swift` | 纯 `Foundation` 引擎：rig 几何（视线弯曲 `followFactor`、摆动主光 `lightAngleDegrees`、月牙阴影 `shadowPolygon`、轮廓高光 `highlightPolygon`、斜面随光旋转/伸缩）、自动适配、姿态变换、13 状态行为、idle 循环与参考眨眼曲线、`lerp` 交叉过渡 |
| `src/ios/Agent/Bots/FlatGreekCatalog.swift` | 15 位神的 `FlatGreekSpec`（神域形态陶土球 + 头冠/身体配饰 + 8 色调色板） |
| `src/ios/Agent/Bots/FlatGreekAvatarView.swift` | SwiftUI `Canvas` + `TimelineView` 视图、状态过渡、`FlatGreekGodPicker` / `FlatGreekGodPickerSheet` |
| `src/ios/PsycheTests/Standalone/FlatGreekChecks.swift` | 独立 Swift 检查（不依赖 XCTest / SwiftUI，当前 8850 条断言） |
| `src/ios/PsycheTests/Standalone/FlatGreekContactSheet.swift` | 纯 HTML/SVG 联系表预览（symbol/use 复用，约 2 MB） |

旧的 Olympus 渲染器已删除；`Grok*.swift` 以及 Grok 仍依赖的共享运行时 `OlympusGeometry.swift`、`OlympusClips.generated.swift`、`OlympusStates.generated.swift`、`OlympusFace.swift`、`OlympusMotion.swift` 继续参与编译，不要删除。

## 调色板

- 每位神显式给出 `body / accent / ink / ivory`，多数还显式指定 `accentShade / accentLight`；`FlatGreekRig.deriveColors` 负责补全其余色调：
  - `shade` = `mix(body * 0.66, indigo(58,38,104), 0.22)`（可覆盖，如 Persephone）
  - `light` = `mix(body, cream(255,246,224), 0.36)`（可覆盖）
  - `bodyLight` = `mix(body, cream, 0.46)`（可覆盖，如 Persephone 的 `0xE7B0DE`）
  - `accentShade` / `accentLight` 未指定时由 accent 的 HSL 压暗 / 提亮得到（当前 15 位神均显式给定）
- 一套调色板共 8 个主色：`body · shade · light · accent · accentShade · accentLight · ink · ivory`，外加派生的 `bodyLight` 用于葡萄/石榴等浅色材质。
- 材质（`FlatGreekInk`）：`accent`（accent / accentShade 斜面）、`accentLight`（accentLight / accentShade）、`accentShade`（accentShade 作深色嵌件，如羽眼、贝槽）、`body`（本体色陶土，如 Athena 耳羽簇）、`bodyLight`（浅体色，如葡萄、石榴）。
- 检查约束：全部通道在 0…1 且有限；shade 亮度 < 0.85 × body；light / accentLight 亮于 body / accent；accentShade 亮度 < 0.92 × accent；body 与 accent RGB 距离 ≥ 0.12；15 个 body 两两 RGB 距离 ≥ 0.10。

## Token 与 15 位神

图标值写入 SOUL.md frontmatter：`icon: "greek:<god>"`，解析用 `FlatGreekGod.parse(icon:)`（大小写不敏感、忽略首尾空白）。`SoulIconView` 按 `FlatGreekGod.parse` 渲染 `FlatGreekAvatarView`，按 `GrokAvatarIdentity.parse` 渲染 `GrokAvatarView`，其余回退到默认 sparkle；不再支持 emoji / 图片头像，也不生成侧车文件。`ConfigRegistry` 的 `soul.icon` 只接受 `greek:<name>` / `grok:<shape>:<color>` token 或空串。

神名单（rawValue）：`zeus`、`hera`、`poseidon`、`demeter`、`athena`、`apollo`、`artemis`、`ares`、`aphrodite`、`hephaestus`、`hermes`、`dionysus`、`hades`、`persephone`、`hestia`。

## 状态、表情与 idle 循环

- **13 个状态**（`FlatGreekState`）：`idle`、`thinking`、`working`、`streaming`、`waiting`、`happy`、`celebrate`、`sleeping`、`wink`、`curious`、`surprised`、`confused`、`sad`。每个状态有自己的表情、凝视/眼位、节奏、头冠摆动（`partSway` 绕头冠枢轴 `(0, 0.55)` 旋转配饰）与主光编排（`lightSwing / lightGain`），眼睛在脸上来回移动，身体与光影跟着走：
  - `thinking` 右上游移凝视 + 缓慢头倾；`working` 2.2Hz 专注节奏律动、眼睛向下并在任务上来回扫视；`streaming` 2Hz 弹跳 + 兴奋大眼向上小幅游移；`waiting` 眼睛大幅左右扫过整张脸（配合 `faceOffset` 摆动），规律眨眼；
  - `happy` ∩ 笑眼挤压弹跳 + 小幅左右看；`celebrate` 大笑眼 + 胜利跳（`scaleY +0.06`、`translation.y +0.055`、6° 摆动）并随节拍左右晃眼；`sleeping` ∪ 睡眼 + 下沉慢呼吸（`scaleY ≈ 0.955`、前倾 4.5°）+ 缓慢眼漂移；`wink` 左眼睁大、右眼眨起（偶尔偷看脉冲）并左右摇摆、眼神跟着甩动；
  - `curious` 歪头 + 上挑好奇眼并朝倾斜一侧看；`surprised` 瞪大 + 1.2s 脉冲 + 2/4Hz 抖动 + 眼神快速左右找；`confused` 左右歪头 + 大小眼 + 眼睛明显左右来回扫视；`sad` 低头下沉 + 下垂眼下沉。
- **活动映射**（`FlatGreekState.activity(raw)`，输入来自 `OlympusActivityCenter.rawState(for:)`）：
  - `sleeping/sleepy/sleep` → `sleeping`；`waiting/blocked/queued` → `waiting`；`sad/failed/error` → `sad`
  - `finished/done/happy` → `happy`；`wave/celebrate` → `celebrate`；`streaming/uploading` → `streaming`；`wink` → `wink`
  - `working/coding/writing/running/controlling/computing/reading` → `working`；`searching` → `thinking`
  - `thinking/planning/inspecting/downloading` → `thinking`；`surprised` / `confused` / `curious` 保持同名
  - 其余 → `idle`（空串与未知值都安全回退）
- **16 个表情**（`FlatGreekExpression`）：`neutral`、`attentive`、`surprised`、`excited`、`happy`、`laughing`、`angry`、`sad`、`scared`、`wary`、`confused`、`curious`、`proud`、`shy`、`unimpressed`、`sleepy`。
- **idle 循环**（`FlatGreekSpec.defaultCycle`，共 10.22s）：`idle` 3.2s → `wink` 0.42s → `idle` 2.2s → `curious` 1.6s → `idle` 2.8s。请求状态为 `.idle` 时引擎按 `cycle` 播放，`FlatGreekFrame.blockIndex` 返回当前块（`pose(state: .idle)` 的 `blockIndex` 同）；静止 idle 段自带 3.6s 呼吸、7.2s 摆动、3.4s 周期确定性自动眨眼（参考节奏：0.0795s 闭合 → 0.0708s 保持 → 0.1097s 睁开并 +6% 回弹），5.6s 周期的左右眼神巡游（gaze 叠加 `faceOffset`），以及主光 6.8s 周期的 ±25° 绕行与 4.9s 周期的强度 ±16% 呼吸——身体、月牙阴影、轮廓高光与斜面都随眼睛和主光一起变化。
- **视图行为**：`FlatGreekAvatarView` 在 `animated && !reduceMotion` 时用 `TimelineView(.periodic)` 以 24fps 采样；`botId` 映射活动状态，状态变化在 0.32s 内用 smoothstep + `FlatGreekPose.lerp` 过渡（连续通道插值，离散的 state / expression / blockIndex 在 t ≥ 0.5 时切换）。`overrideState` 用于选择器展示（忽略活动）；无 `animated` / Reduce Motion 时渲染 t=0.6 的静态帧。每个头像按 `god.rawValue + botId` 做确定性相位偏移，避免同屏同步摆动。

## 集成位置

- `src/ios/Agent/Session/SoulStore.swift`：`SoulIconView` 识别 `greek:<god>` → `FlatGreekAvatarView`。
- `src/ios/Views/Settings/SoulSettingsView.swift`：Soul 设置里用 `FlatGreekGodPickerSheet`（含 "Default" 清空项）与 `GrokAvatarPickerSheet` 选择，保存 token。
- `src/ios/Views/ContentView/Sheets/BotEditorSheet.swift`：Bot 编辑页 "Greek avatars" 横向条（`FlatGreekGodPicker(style: .strip, showsNone: true)`）与 Grok 头像选择；已移除旧 emoji 输入框和快捷 emoji 行。
- `src/ios/Views/Chat/ChatExportRenderer.swift`：导出时 Flat Greek / Grok 头像按图形头像填满圆框。
- `src/ios/Agent/Bots/OlympusActivityCenter.swift`：共享活动状态源，只为 Flat Greek / Grok 两类头像计算状态（`rawState(for:)` 已覆盖 15 位 `greek:` 图标）。

## 如何添加一位神

1. 在 `FlatGreekModel.swift` 的 `FlatGreekGod` 加一个 `case`（rawValue 即 token 后缀，如 `hebe` → `greek:hebe`），并补 `displayName` / `title`。
2. 在 `FlatGreekCatalog.swift` 为它写一个 private builder 和 `FlatGreekSpec`：
   - `palette`：`body / accent / ink / ivory`，建议同时给 `accentShade / accentLight`；中调 body 需满足与 ivory 的对比 ≥ 2.0:1、与其他 body 距离 ≥ 0.10；
   - `lobes`：4–10 个 `lobe(x, y, rx, ry, rot:, s:)` 陶土球（`s` 为阴影厚度 0.2–0.42）；
   - `parts`：2–26 个配饰，用 `backPart / frontPart / bodyPart` 或 `leaf / rleaf / band / spike / Rig.wheatEar / Rig.crescent / Rig.crystalPoint / Rig.roundRect / Rig.rect / Rig.star / Rig.diamond` 构造；头饰用 `backPart`（身体后）或 `frontPart`（身体前），身体服饰/徽章用 `bodyPart`（`front` 层 + `swing: 0`，不随头冠摆动）；`ink` 材质与 `extrude`（高光用 `false`）按需指定，并给每个 part 唯一 `name`（禁止出现手/武器类词）；
   - `face`（眼睛锚点：放在最大主球的正上方居中，`x ≈ 0`、`y ≈ 0.13–0.15`，检查要求落在主球归一化半径 0.35 内）、`leanDegrees`（−8…0，默认为 −4/−5 的右倾）、`restingExpression`、`cycle`。
3. 在 `spec(for:)` 的 `switch` 里接上 builder，然后运行独立检查与联系表（下面命令 / CI），确认自动适配 448pt、眼睛最后绘制且为实心象牙色、18px 小尺寸可读、剪影与其他神 IoU ≤ 0.88。

## 验证与预览

独立检查（`ios-build.yml` 中为 "Verify flat Greek avatars" 步骤；当前 8850 条断言全部通过）：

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

检查范围：catalog/token 解析、调色板约束、spec 几何与月牙阴影面积占比、静止帧（两枚象牙眼最后绘制、无其他 ivory 填充、眼睛尺寸、**静止眼对水平并排**（|Δy| ≤ 0.8px）、每颗有阴影的球都发射 `light` 色轮廓高光、448pt 自动适配与居中、动画 idle 仍在画布内、确定性）、眼睛摆放与凝视跟随（合成单球 rig 验证 gaze 平移恰为 `gazeTravel`、身体按比例部分跟随、月牙随视线摆动且歪头时光向在屏幕保持固定；15 位神逐一验证静止眼对居中对准主球、±gaze 时眼睛位移 ≥ 18px、身体同向部分倾斜、月牙变化、idle 全周期眼睛横向位移 ≥ 12px 且始终留在身体轮廓内）、主光动效（合成单球 + 方形挤出配饰上验证 7 个填充顺序与色调、高光比阴影细且位于相反侧（方向余弦 ≤ −0.85）、`lightSwing ±30°` 时阴影/高光/斜面各转动 ≥ 45°、`lightGain 0.72→1.32` 时阴影加厚 ≥ ×1.2、高光变细 ≥ ×1.05、斜面伸长 ≥ ×1.5、`lightSwing` 钳制 ±48°、`lightGain` 钳制 0.70–1.35；idle 全周期主光摆幅 ≥ 40°、强度跨度 ≥ 0.24；13 状态每态主光摆幅 ≥ 5°、强度跨度 ≥ 0.02）、40×40 像素代理网格（剪影/象牙/配饰/身体占比 + 两两 IoU）、16 表情唯一性 + 左右眼边界最小间距 ≥ 4pt（不重合）+ `neutral/happy/laughing` 等高、13 状态动作幅度与关键断言、idle 循环覆盖与参考眨眼曲线（起始全开、闭合到 ≤ 0.101、回弹峰值 ≥ 1.04、闭合快于睁开）、活动映射、`lerp`（含 `lightSwing / lightGain`）。

联系表：`.github/workflows/flat-greek-preview.yml` 在 push / pull_request（改动 `FlatGreek*.swift` 或 workflow 本身）及 `workflow_dispatch` 时触发，编译运行 `FlatGreekChecks` 与 `FlatGreekContactSheet`，把静态 HTML/SVG 输出到 `build/flat-greek/index.html` 并上传 artifact `flat-greek-avatar-preview`。联系表包含：Zeus 三底色主视觉、动效预览、15 位神 190px 卡片（含明/暗小尺寸）、340px 近景（陶土球/配饰数量与调色板）、Gaze/body/light follow 区块（Zeus / Hera / Hestia × 左看 / 居中 / 右看 / 上看 / 下看 显式姿态）、**Key light sweep — Zeus** 区块（Orbit `lightSwing −30°…+30°` 与 Strength `lightGain 0.72…1.32` 两行显式姿态，身体不动只动光）、20–84pt 明暗尺寸表、4 位神 × 16 表情、2 位神 × 13 状态、Zeus 关键帧序列（眨眼 / wink / celebrate / thinking / sleeping）、选择器与设置页场景模拟、v3 设计说明（神域形态 + 身体配饰）与全套调色板色卡。

动效预览：在 macOS 上 `FlatGreekContactSheet` 额外用 CoreGraphics 位图填充 + ImageIO GIF 编码 + CoreText 标签，按 0.06s 帧间隔逐帧渲染真实引擎输出到 `build/flat-greek/motion/`，并嵌进联系表顶部的 "Motion previews" 区块：

- `motion/lineup-idle.gif`：15 位神 5×3 同屏 idle 4.8s（呼吸、头冠摆动、水平眼对在脸上滑动、身体跟随、主光绕行并带动月牙/高光/斜面、阴影强度呼吸，每人自动眨眼一次，部分神在片段内触发 wink / curious 块）。
- `motion/zeus-idle-cycle.gif`：Zeus 完整 10.22s idle 循环（平稳呼吸与主光绕行 → 参考节奏眨眼 → wink 0.42s → curious 1.6s → 循环）。
- `motion/zeus-states.gif`：Zeus 13 个状态轮播（每态停留 1.5s，状态间用与视图一致的 0.32s smoothstep `FlatGreekPose.lerp` 交叉过渡）。

非 Apple 平台上（`canImport(CoreGraphics)` 为假）联系表只输出 HTML，不生成 GIF，也不影响检查。联系表 HTML 在动效 GIF 未生成时不显示该区块。
