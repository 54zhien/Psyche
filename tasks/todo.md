# Psyche 2026-12-01 — 上下文满误报 + 空白页卡片堆叠

## 任务

- [x] 修复新会话首条消息误报 "Context Full"
  - [x] `isFirstRequestOfSession`（无 assistant 轮）作为结构性判据
  - [x] `checkContextBeforeSend` 对首条请求放行 `.needsCompact` / `.exhausted`
  - [x] 循环内 `trimmedOverHard` / trim 升级不再拦截首条请求
- [x] 重写 `NovaChatGreeting`：单视图树卡片堆叠，点击向下展开
- [x] 删除问候语上方的图标
- [x] Swift 语法检查（Docker swift 6.2）
- [x] 运行 `ContextMeasureOutboundTests`（1 个既存失败：dispatch 站点计数 7≠6，与本改动无关）
- [x] 提交（[skip ci]）→ 推送 ui-refresh → 合并 main
- [x] workflow_dispatch 出包，IPA 放入 `artifacts/ipa`，删除旧 IPA
- [x] 记录 review

## 关于 DeepSeek 未合并改动

- 唯一未提交内容：`vendor/zen-composer/`（Zen 输入框移植的暂存副本，未加入 app target、未参与编译）
- Codex 会话在 03:41 的 `af43d68` 中把这批暂存源码提交进 `main`（用户要求"带上他的改动"），并重写了空白页卡片
- 其余 DeepSeek/Codex 改动已在 `e5e2de9` / `fcc5a02`，并已由 PR #2 合并进 `main`

## Review

- 并行会话：Codex 在 03:41/03:42 提交 `af43d68`、`335090c`（含 Zen 源码、`canTryFirstRequest` 细化、测试计数修正），并用 `335090c` 成功出包 `Psyche-0.1.0-335090c-unsigned.ipa`（run 46498321252，已核对 SHA-256 与 Actions artifact 一致）
- 该包里的卡片是 Codex 版本（emoji 图标、plain 按钮、系统字体），与用户"用你自己的"及项目自绘图标规范不一致
- 用户最终选择 Codex 版卡片：`dfae1a8` 恢复 `335090c` 的 `GreetingDeckLayout`，树与 `335090c` 完全一致
- 最终 IPA：`Psyche-0.1.0-dfae1a8-unsigned.ipa`（= 已验证的 run 46498321252 / `335090c` artifact，SHA-256 `b074fabf…a98`），旧 `a9fdc4b` 包已删除
- 工作区仍有并行会话未提交的导航图标改动，未触碰
- 回归检查：`ContextMeasureOutboundTests`、`ContextTrimWiringTests` 均 ALL PASSED
- 构建队列多次在 15 分钟未分配 runner 时被取消，已用重试脚本反复 dispatch；最终依赖缓存未命中，完整重建后成功
- 真机动画手感未验证（本机无 iOS 设备）

## 追加诊断（Provider 400，2026-12-01）

- 现象：聊天回复 `Provider error: [400] Model does not support this protocol.`
- 结论：非源码回归。协议选择相关文件（`OpenAIProvider`、`LLMProviderFactory`、`OpenCodeChannel`、`ProviderTypes`、`AIChatViewModel+ProviderFactory`）最后改动均为初始提交 `ff532b9`，两个工作区无 provider 未提交改动
- 根因：OpenCode Go 的 `/models` 按模型标注协议（chat-completions / responses / messages / generate-content）；Psyche 自定义 base 的模型列表不过滤，且一个 provider 实例固定一种协议，选到异构协议模型即每条消息 400
- 处理：切到与实例协议一致的模型；messages / generate-content 模型当前 Psyche 无法通过 OpenCode 使用（Anthropic 通道不带 `x-opencode-session`）

## 追加（2026-12-01）：模型菜单面板 + 引导卡片

- [x] 面板圆角改到面板层：`presentationBackground(Color.clear)`，面板自身用 `ComposerModelFloatingSheetShape` 填充 + 描边，底部设备圆角由 presented view 蒙版决定
- [x] 固定高度：只保留 `.fraction(0.78)` detent，隐藏拖拽指示器，保留 zoom 转场
- [x] 菜单内容切到设置页风格（仅 composer picker）：纯画布、27pt 描边卡片、hairline 分隔线、设置页标题字体
  - 行背景按 first/middle/last 分段绘制，List 仍保持懒加载，未引入整段物化
- [x] 引导卡片：纵向最小高度 64→88，`PsycheSettingsHairline.strokeColor` 细描边，去掉堆叠卡片 opacity 淡入
- [x] 展开动效：`GreetingDeckLayout` 增加 (width, contentKey) 尺寸缓存，动画帧不再重新测量文本；弹簧改为 response 0.38 / damping 1.0
- [x] Docker `swiftc -parse` 通过
- [ ] CI 构建（run 46561768533）验证类型检查
- [ ] 出包并放入 `artifacts/ipa`（待构建成功后）

### 构建与产物（2026-12-01）

- 首次 CI（46561768533）失败：`GreetingDeckLayout.Cache` 为 `private`，不满足 `Layout` 关联类型可见性；改为 `fileprivate` 并把三个协议方法标为 `fileprivate` 后通过
- 成功构建：run **46564009123**（commit `988e6b1`，含 Codex 图标提交 `23e8cba`/`7503697`、Psyche Serene App 图标、`branding/`）
- IPA：`artifacts/ipa/Psyche-0.1.0-988e6b1-unsigned.ipa`（92,887,649 bytes）
- SHA-256：`96889720221428aeff6522cfd6f18506ec682280002372f1ab92424d84e6feb9`
- 旧包 `Psyche-0.1.0-dfae1a8-unsigned.ipa` 已删除
- 主工作区未提交的 App 图标文件是较早的重复版本（HEAD 已用 Lavender/halo 资源），未覆盖；仅补交 `branding/` 源文件

## 追加（2026-12-01）：图标接线 + 输入框展开/加号修复

- [x] 图标：`fromSystemName` 把工具语义映射到 Codex 新绘的 `psyche_nav_*`（terminal/browser/skills/tools/sub-agents/memory/usage/alarms/storage/cloud-sync/files），一处生效约 70 个调用点
- [x] 设置页剩余行改走 `icon:`：Manage Providers / Shared Folders / Mount External / Linux Terminal
- [x] 展开延迟：焦点写入时 `expectKeyboard()` 立即抬起（400ms 无键盘事件自动失效）；面板改为与键盘收起同时揭示，不再等 `keyboardDidHide`
- [x] 加号：浮动路径也调用 `setKeyboardMenuGlyph(true)`；面板改到输入框上方（对齐输入框前缘），移除 `hidesFloatingSource` 与复制加号，X 始终留在原按钮上
- [x] 键盘状态收尾：`keyboardDidHide` 清 `keyboardVisible`，失效的 `.hidingKeyboard`/watchdog 揭示链路删除
- [x] CI 构建验证 + 出包：run 46583956275（commit `37e3347`）通过；IPA `artifacts/ipa/Psyche-0.1.0-37e3347-unsigned.ipa`，92,888,306 bytes，SHA-256 `7ea0798403d44252be099459c47ce72e6be9e76e9ea70918c3c5ba20a0fa46e5`

### 诊断结论

- 图标资源本身在 IPA 内（`Assets.car` 含全部 `psyche_nav_*`，解包 SVG 为新路径）；换不上是接线覆盖问题：约 350 处 `PsycheIconView(systemName:)` 仍映射到旧资源，Explore 彩色 `psyche_mc_*` 与输入框 plus/mic/send 未被重绘
- 展开慢：`f97e18f` 把 `raised` 改成依赖 `keyboardVisible`，而它要等 UIKit 键盘通知 + SwiftUI 提交
- 加号消失：只有键盘路径旋转 glyph；浮动路径直接 `hidesFloatingSource = true`（无动画）且面板覆盖按钮

## 追加（2026-12-01）：剩余图标接线 + 最后两个旧式字形

- [x] 资源审计：全部 218 个 imageset 中只剩 `psyche_plus` / `psyche_mic` 仍是 100×100 填充旧族（其余已是 Codex 的 24×24/2px 描边），两者都在输入框
- [x] 按 `psyche_dictation` 的笔形重绘 `psyche_plus` / `psyche_mic` 为 24×24、stroke 2、圆头；`PsycheIcon.plus.uiImage` 与 `MicButton` 自动生效
- [x] Explore 卡片：`PsycheExploreIconView`（旧 `psyche_mc_*` 彩色）改为 `PsycheIconView(tool.navigationIcon)` + `exploreGlyphColor`，12 张卡片全部用 Codex 新绘
- [x] New Chat：工具栏 `.compose`、FAB `.chatBubbles` 均改 `.chatAdd`
- [x] 附件菜单 Add File：`.doc` → `.paperclip`
- [x] 侧栏文件夹行：`.folder` → `.navFiles`
- [x] 设置页最后三行：moon → `.sun`、shield → `.lock`、doc.text → `.textAlignLeft`
- [x] 其余旧资源调用点：`.terminal` → `.navTerminal`（环境变量空态）、`.speaker` → `.speakerPlain`（模型模态）、`.warning` → `.warningCircle`（MCP 错误）、`.undo` → `.restore`（配置回滚）
- [x] `fromSystemName("speaker.wave.2")` → `.speakerQuiet`（消息“朗读”按钮）
- [ ] CI 构建 + 出包
- [x] 菜单/上下文菜单：`Label(image:)` 里的旧资源统一换成新绘（compose→chatAdd/pencilLine、storage→navStorage、globe→navBrowser、mc_files→navFiles、mc_terminal→navTerminal、mc_mcp→navModelGroups、speaker→speakerQuiet、branch→routeSplit、undo→restore、pencil→pencilLine、旧 sync→cloudSync/cycle），共 21 文件 39 处
- [x] CI 构建：run **46592740373**（commit `6bbb8b4`）通过
- [x] IPA：`artifacts/ipa/Psyche-0.1.0-6bbb8b4-unsigned.ipa`（92,880,058 bytes），SHA-256 `b5997856d6429f1f0f7bd740125e6d84fe6977b0692656561e04ee26d30a6a7d`
- [x] 旧包 `Psyche-0.1.0-37e3347-unsigned.ipa` 已删除

## 追加（2026-12-01）：加号→叉、展开时机、模型面板改原生悬浮 sheet

- [x] 加号→叉根因：旋转施加在 `UIViewRepresentable` 的根视图（UIImageView）上，SwiftUI 的布局过程会重置/压缩该视图，按钮只剩空白；改为纯 SwiftUI `PsycheIconView(.plus)` + `rotationEffect(45°)`，由 `keyboardGlyphExpanded` 驱动 `PsycheMotion.house` 弹簧，移除 `attachGlyph`/`glyphView`/`UIView.animate`
- [x] 展开延迟：`expectKeyboard()` 从 `.onChange(of: inputFocused)`（绑定异步回写之后）提前到 `textViewShouldBeginEditing`（点击同步边沿）与输入框 `.onTapGesture`，面板状态先于键盘通知发布，morph 与键盘同帧起步；无键盘 timing 时回退曲线由 `easeInOut(0.25)` 改为 `easeOut(0.22)`（ease-in 起步慢会被读成延迟）
- [x] 长按输入框的模型菜单：移除 `ComposerModelFloatingSheetSurfaceModifier`（自绘不透明 canvas + 非对称 mask，导致看起来是贴底原生 sheet），交给 iOS 26 系统绘制悬浮 Liquid Glass 面板
- [x] 固定尺寸、不可全屏：单一 `.fraction(0.68)` detent + `.presentationContentInteraction(.scrolls)`，没有 `.large` 可扩展；隐藏 grabber
- [x] 清理：删除 `ComposerModelFloatingSheetShape` / `ComposerModelFloatingSheetMaskAnchor`（207 行）及 `UnifiedModelPicker` 里的旧注释
- [ ] CI 构建 + 出包

## 构建修订（2026-12-01）：iOS 16.4 可用性

- [x] 上一次 CI（run 46601727993 / 08b0df1）唯一编译错误：
  `AIChatView.swift:989 'presentationContentInteraction' is only available in iOS 16.4 or newer`；
  工程部署目标是 iOS 16.0。
- [x] 把 sheet 的呈现策略收进 `ComposerModelSheetPresentationModifier`：
  16.4+ 用 `[.fraction(0.68)]` + `.presentationContentInteraction(.scrolls)` + 隐藏拖拽条；
  16.0–16.3 用 `[.fraction(0.68)]` + 隐藏拖拽条。单一固定 detent、无 `.large`，依旧不可放大成全屏。

### 构建记录（2026-12-01，c177a55）

- [x] CI run 46603387872：`success`（macos-26 / Xcode 26），产物 `Psyche-0.1.0-Release-unsigned-ipa`。
- [x] 包：`artifacts/ipa/Psyche-0.1.0-c177a55-unsigned.ipa`（92,863,088 B，旧 6bbb8b4 包已删除）。
  SHA-256 `95f7a76290737fb7adb9a50e29460cbc4f0bd1e32ecdb9ed3a2a58ca9c60c9fd`。
- [x] 校验：`com.imzhien.psyche` 0.1.0 (95)，MinimumOSVersion 16.0，Payload/Psyche.app 完整。

- [x] 最新提交 8ce2de2 复跑 run 46607588984：`success`，同一份代码（仅 todo.md 变更）。
  包已换为 `artifacts/ipa/Psyche-0.1.0-8ce2de2-unsigned.ipa`，
  SHA-256 `3c88d3e8354d850354e7f296109ebf5e8ba61e7b4c96b092c1725ae11504f477`（92,863,049 B）。

- [x] 尖端 b282a29（含 e257703/adc93b6 集成）构建：dispatch run 46626394253 `success`。
  包 `artifacts/ipa/Psyche-0.1.0-b282a29-unsigned.ipa`（92,871,133 B，0.1.0 build 100），
  SHA-256 `91beda7b266688559c0c5c15bc7800ecff90cde4411f1aeb9d6beede54d049bb`；旧包已删除。
  注：push 触发的 46626227067 被随后多余的 dispatch 按 concurrency 取消，勿在 push 构建进行中再 dispatch。

待真机确认：① 点击加号是否立即转成叉（45°，spring 0.30/0.825）；
② 点输入框时输入条抬升是否与键盘同帧起步；
③ 长按输入框的模型面板是否为固定高度、不可放大、原生悬浮玻璃。

## 2026-12-20 — 首页/群聊 UI、输入区、侧边对话面板、渐隐层、中文化

### 第一轮：基础改造（3 个子代理并行，各自独立 worktree）
- [x] 首页改造（commit 8a22104，已审查并合并）
  - [x] 顶部星标区：主 Bot 84pt 大圆头像 + 名称 + 星标徽章；星标群聊（`BotRoom.pinnedAt`，成员叠放 +N）横向排列
  - [x] `BotRoomStore.togglePin(roomId:)` + 群聊长按菜单「星标群聊 / 取消星标」
  - [x] 下方扁平列表：72pt 头像、行高约 92–96；去掉胶囊徽章/卡片/分隔线；标记信息仅保留在菜单
  - [x] Rooms 区块改扁平；长按菜单保留 Room Settings / Delete
  - [x] 移除首页所有侧边对话入口、Active Side Threads、搜索线程与远程会话结果
  - [x] 状态筛选胶囊（工作中 / 需要回复 / 已暂停 / 空闲 / 出错 / 等待定时），主 Bot、星标群聊、Bots、Rooms 全部参与过滤
  - [x] 顶部去掉 New Group Chat 胶囊；底部「新建」菜单（新建 Bot / 新建群聊）
  - [x] 底部 Dock 搜索与键盘联动：整体上移保持相对距离，搜索框向左扩展挤出新建按钮
- [x] 对话输入区核心（AIChatView + BotRoomChatView）（commit cbab15b，已审查并合并）
  - [x] 单胶囊合并，最小高度 76pt，圆角与屏幕圆角同心，固定 38pt 圆角随多行增高
  - [x] 修复多行增长显示 bug（naturalHeight 纯高度测量，消除 textContainerInset.bottom 反馈与宽度不一致）
  - [x] `+` 裸图标在左；右侧语音裸图标 + 主题色椭圆发送按钮（AIChatView）
  - [x] 空输入发送隐藏，有内容浮现并把语音按钮往左挤；生成中停止按钮保持显示
  - [x] 占位符「跟 <bot name> 聊些什么吧」，关闭 placeholder 轮播
  - [x] 房间补齐附件发送/渲染/成员 Bot 可读 + 语音输入（用户确认扩围到第二轮）（commit 6b3d0e8，已合并）
- [x] 渐隐层修复 + 悬浮 Sheet 基础组件（commit d703f80，已审查并合并）
  - [x] 首页顶部/底部渐隐恢复为设置页同款效果与高度
  - [x] 对话页进入瞬间渐隐立即生效
  - [x] 沉淀可复用玻璃悬浮 sheet 容器组件（`PsycheFloatingGlassSheet`）

### 第二轮：新交互功能（第一轮整合后；3 个子代理并行，基于 a60fe45）
- [x] 模型选择（Agent 4，commit 8d11e8e，已审查并合并）：输入框上方非液态导航条 + 拖动展开模型选择玻璃 sheet（50% 悬浮、双向扩展、新模型选择 UI）；清理旧长按/旧 sheet 入口；提供房间可复用拖拽组件 + 成员默认模型只读列表（房间挂载由主代理整合）
- [x] 附件与媒体（Agent 5，commit 6b3d0e8，已合并）：附件面板悬浮玻璃化 + 自建相册悬浮 sheet（网格、默认 50% 可上拉至 90% + 展开按钮、图片视频、时长、多选 50、权限拒绝说明 + 去设置、对接现有附件加载流程）+ 自建 AVFoundation 相机悬浮 sheet（实时预览、快门、切换镜头、取消、拍后保持打开、权限处理）；移除系统全屏相册/相机
- [x] 群聊房间补齐（Agent 5，commit 6b3d0e8，已合并）：单胶囊加 `+` 附件与语音裸图标；房间附件数据模型/持久化/成员 Bot prompt 可读/气泡渲染；房间语音听写写入草稿；发送椭圆揭示逻辑与主对话一致
- [x] 侧边对话（Agent 6，commit 22dde17，已审查并合并）：Bot 页内新建/打开入口改悬浮面板；液态玻璃居中面板（宽屏幕-24、高约 72%、圆角 36）复用对话页布局按钮；左上关闭仅隐藏（右移渐隐/右缘滑入渐显）；右边缘竖胶囊单条提示并恢复最近/最新；右侧并排其他面板横向滑动切换（吸附+阻尼+两端橡皮筋+懒加载）；`...` 菜单仅重命名、归档（运行中先确认）；关闭期间后台运行不中断
  - [x] 主代理把 `ComposerPullUpSheetHost(.roomMemberModels)` + `RoomMemberModelsSheet` 接入 `BotRoomChatView`（commit 1b880df）
  - 待第三轮复核：快捷指令/startNewNovaChat 等非 Bot 页路径仍会 createSideThread+push；多 AIChatView 实例全局监听与手势冲突需设备验证

### 第三轮：中文化与质量收口
- [x] 新增/修改文案及现有未汉化文案补全 zh-Hans 翻译（commit bfd2f04，已合并；新增 127 key、补全 37 既有缺失、修正 5 旧译文）
- [x] 独立审查与修复：Swift 类型/API/iOS 16 可用性/MainActor 并发/SwiftUI 布局风险（commit ba02f99，已合并；含独立测试断言对齐）
- [x] 独立审查与修复：键盘、拖拽、分页、相册相机生命周期与权限、边界情况（commit 1569109，已合并）
  - 待第三轮复核（未改）：非 Bot 页快捷指令/Context Full 路径仍 createSideThread+push；AIChatView 多实例隐藏页开销；侧边面板横滑与页内横向手势可能冲突；房间附件部分持久化失败静默丢弃；相册“滑动选择”仅点选；HomeBotListView memberBots 未过滤 isPrivate

### 追加需求：相册/相机悬浮 sheet 按参考图重做（commit 6f8e76a，已合并）
- [x] 相册（commit 6f8e76a）：贴底满宽半屏、只圆上方两角、居中 grabber；左上“照片”玻璃标签；满幅 3 列网格；保留选择序号与视频时长角标；左下悬浮圆形 X；右下胶囊未选时“查看全部”（展开到约 90%），选中后“添加 (N)”
- [x] 相机（commit 6f8e76a）：贴底满宽、只圆上方两角、预览铺满、grabber 居中；折叠态左下 ⟨ 返回、中快门、右下 `...`；点 `...` 右侧竖排展开闪光灯（关/自动/开循环）/切换前后镜头/关闭 X（原 `...` 位置变 X，⟨ 仍关闭）；拍后保持打开自动加附件
- [x] 所有玻璃按钮使用 Apple 原生 Liquid Glass（iOS 26 `.glassEffect(.regular.interactive(), in: Circle())`，沿用仓库既有回退约定：旧系统/workaround 用 ultraThinMaterial，降透明不透明）

### 最终整合
- [x] 非 Bot 页外部新建入口（快捷指令 / startNewNovaChat 等）改走主会话，不再 createSideThread+push
- [x] 主代理整合审查、静态检查、提交 push main
- [x] 等待 CI `ios-build.yml` 成功，失败则修复重跑（50606550329 success）
- [x] 下载新 IPA 替换 `artifacts/ipa/` 旧包，报告 commit、run、路径、大小、SHA-256（Psyche-0.1.0-f3f68eb-unsigned.ipa，93,492,134 bytes，7b9210cbaae9fb0f6b0718f322937d3e66ada5d3576d57a5437c841431ac1fbb）

- CI 过程：50605037790（BotRoomModels.swift:1115 `mimeType` 参数遮蔽同名函数）→ 50605215256（26 个 standalone 检查全过，Xcode 主构建 8 个编译错误：HomeStatusResolver 可选 entry、FloatingMediaSheet/PhotoLibraryFloatingSheet 非逃逸闭包转发、PhotoLibraryAssetLoader optional info、ComposerControls 跨文件 private）→ 50606550329 success（f3f68eb）。

## 2026-12-20 — 第四轮：UI 返工（输入区/模型面板/加号菜单/媒体悬浮/侧边对话/首页搜索）

### 已确认口径
- 相机展开态 X：只收起竖排回到 `...`，不关闭相机（关闭由 `⟨` 负责）。
- 输入框高度 76 → 64pt（圆角 32；发送胶囊 68×40 → 边距 12 同心），效果不好再调。
- 套娃圆角：内圆角 = 外圆角 − 间距。面板距屏幕边 12（底角半径 = 屏幕圆角 − 12）；输入框距面板边 12（圆角 = 面板圆角 − 12 ≈ 32）；展开后输入框位置与大小固定。
- 加号菜单：1:1 复刻 Zen `ComposerActionMenuPresenter` 样式与动效，但保留 Psyche 现有 4 项（拍照/照片与视频/添加文件/指令），直接执行，不做 Zen 二级页。
- 侧边对话：保留多面板横滑；右缘竖胶囊基本没出现、右上 `…` 入口点了没反应，都要修。

### 清单

#### A. 输入区 + 模型面板 + 发送动效 + 加号菜单
- [x] 输入框几何 76 → 64（主对话 + 群聊 + 侧边内嵌对话），发送胶囊与输入框同心（间距 12）
- [x] 手柄：去掉外层胶囊只留灰色横条并加粗加宽；位置跟随面板顶边（拖动时随手移动，展开后在面板上方）；删面板内独立横条与顶部预留
- [x] 模型面板：掉帧修复（内容只构建一次，进度只驱动轻量几何叶子/UIKit 层）；内容不随每帧重建
- [x] 模型面板套娃圆角：面板底角与屏幕同心、输入框与面板同心、展开后位置大小固定
- [x] 发送按钮：原位缩放浮现（弹簧）+ 语音图标带弹性被挤向左
- [x] 加号菜单：复刻 Zen 悬浮面板（底左锚定、UIGlassEffect、从加号圆形展开、收回缩进左下角弧圈+材质渐隐、行样式一致、外点关闭、触感、Reduce Motion），映射现有 4 项

#### B. 照片 / 相机悬浮面板
- [x] 改为参考图式带边距的悬浮卡片（四角圆角），遮罩同步
- [x] 显式 UIKit 弹出/收起弹簧过渡（可打断）；修复 onAppear 动画不触发
- [x] 性能：拖拽只驱动叶子层，网格/玻璃不逐帧重建，消除重影；相机预览 update 审计
- [x] 删除照片左上“照片”胶囊；删除相机顶部小导航条
- [x] 相机 X 改为收起竖排回 `...`

#### C. 侧边对话
- [x] 入口修复：放宽 `sideThreadPanelPage` 条件 + `ChatStore` 兜底；`…` 新建侧边对话带 botId 并确保上下文；胶囊显示需 context + 非空线程
- [x] 打开/关闭卡顿修复：只挂载当前页（相邻页 450ms 后预载）；`pager.position` 隔离到 `SideThreadPagerTrack`；页视图 `Equatable`（未改窗口级宿主）
- [ ] 分页手势与页内横向滚动仲裁（本轮未改，真机待验）
- [x] 面板头部关闭与 `…` 改原生 Liquid Glass 按钮

#### D. 首页搜索框
- [x] 键盘同步改用系统 keyboard safe area（移除根视图 `.ignoresSafeArea(.keyboard)`，去掉手动键盘 frame 补位）
- [x] 新建按钮实测宽度并彻底挤出屏幕

### 验证
- [x] 静态检查 + 提交 push + CI ios-build.yml 成功（9ac0375 首跑 50619010444 因 FloatingMediaSheet `panelCornerRadius` 跨 MainActor 编译失败 → 6f26c01 修复，50620132527 success）
- [x] 下载新 IPA 替换 `artifacts/ipa/` 旧包并报告（Psyche-0.1.0-6f26c01-unsigned.ipa，93,520,172 B，SHA-256 a4da750e84df957d5beccf9207d1109786cf33f41c94410723f43805d8dcaf07）

### Review
- 全部四项（A 输入区/模型面板/发送/加号菜单、B 照片相机悬浮、C 侧边对话、D 首页搜索）已提交并构建成功，待真机验证。
- 未完成/待确认：侧边对话分页手势与页内横向滚动仲裁未改；侧边宿主仍为原 overlay（未改窗口级）；侧边 `attach` 仍走 `SideThreadPanelHost.onAppear/onChange(pageContext)`。
- 遗留隐患：`sideThreadPanelPage` 放宽后，若 `navigationPath` 在非 Bot 页但栈顶会话带 `botId` 且非 child 会显示胶囊，需真机确认不误显示。

## 2026-12-20 — 第五轮：删除遗留状态条 / 手柄实色 / 顶栏内联 / 侧边对话窗口级宿主 / 发送动效与 Zen 多行增长 / 首页键盘归属

### 口径
- 删除输入框上方 minis 遗留的悬浮工具状态面板（`FloatingToolBar` / `ToolStatusBar` / `ToolPreviewThumbnail` 及 `chat.toolPreview` 配置项），消息列表不再预留 `floatingBarHeight`。
- 输入框上拉手柄改浅灰实色（不透明）。
- 对话页顶栏改为页面内联 `.toolbar`，删除外部 `UIBarButtonItem` 安装器（右滑退出不再左移，进入页面顶栏模糊即时生效）。
- 侧边对话：ContentView 驱动 `syncPageContext`；协调器 `ensureContext` 自动解析上下文；宿迁到窗口级 `UIHostingController`（`SideThreadPanelWindowAnchor`）。
- 发送按钮：静态 Layout + 原位 opacity/scale 弹簧，语音图标/中心槽 `.offset` 弹性左移；多行增长照 Zen（顶部锚定 + 46% 上限）。
- 首页键盘：仅首页自己持有键盘（搜索聚焦/淡出窗口）时遵循系统 keyboard safe area，其余忽略 `.keyboard`。

### 清单
- [x] 删除遗留工具状态面板与相关配置/测试断言
- [x] 手柄浅灰实色
- [x] 顶栏内联 + 删除安装器 + scroll-edge 首帧重试
- [x] 侧边对话窗口级宿主 + 上下文同步 + 入口自动解析 + 清理 pbxproj 中已删文件引用
- [x] 发送动效优化 + Zen 式多行增长
- [x] 首页 Dock 键盘归属修复

### 验证
- [x] 静态检查 + 提交 push + CI ios-build.yml 成功（dbbcabe 首跑 50634337528 因 AIChatView.body 类型检查超时失败 → 5228499 再失败 → 2a9c09a 再失败 → 9cafb30 拆 body 链后 50638603235 success）
- [x] 下载新 IPA 替换 `artifacts/ipa/` 并报告（Psyche-0.1.0-9cafb30-unsigned.ipa，93,348,122 B，SHA-256 4a270c87b75df5397c95778f9530f6d80117221dee5e95b9628554b287a0937a）

### Review
- 第五轮改动已构建成功并交付 IPA（commit 9cafb30，CI 50638603235 success），待真机验收。
- 期间修复构建：内联 `.toolbar` 使 AIChatView 超长 body 链触发 Swift 类型检查超时；最终把 body 链按原顺序拆为 `bodyBase` + 4 个 AnyView 分块，并把 `onAppear` / `isProcessing` 闭包体抽成方法。
- 未验证项（无真机日志）：侧边对话窗口级宿主的实际显示/触摸穿透、顶栏模糊与右滑退出效果、首页键盘归属、Zen 多行增长手感，均需真机确认。
- 注意：`tasks/lessons.md` 已新建并记录本轮教训。

## 2026-12-21 — 第六轮：侧边胶囊触摸穿透修复 / 接入 Flat Greek 与 Grok 头像分支 / 删除旧 Olympus 与 minis 头像接口

**将调用**：write-swift（SwiftUI/UIKit 触摸命中与 Swift 接口清理）；无其他匹配 skill

### 口径
- 真机反馈：打开对话页后所有按钮不可点、无法退出，右侧竖胶囊可见。根因为 `SideThreadPanelWindowManager.syncInteraction()` 在胶囊可见时把整窗 `UIHostingController` 置为可交互，吞掉下层导航/工具栏/手势触摸。
- 头像：合并 `feat/flat-greek-avatars`（c32f9c2，Flat Greek v3 + 原版 Grok），Bot 头像只保留 Flat Greek 与 Grok 选择器。
- 删除旧 Olympus 头像接口（`OlympusAvatarView` / `OlympusGodPickerSheet` / `OlympusEngine` / `OlympusRig` 渲染侧 / `OlympusDecor` / 旧检查与 CI 步骤），保留 Grok 复用的 `OlympusClips` / `OlympusStates` / `OlympusMotion` / `OlympusGeometry` / `OlympusFace`(表达式) / `OlympusActivityCenter`(状态中心)。
- 删除 minis 遗留：Bot 编辑页 emoji 输入框与快捷 emoji 行、Soul 设置 Choose Emoji… / Choose Image… / Use Default、emoji/图片头像渲染与兼容字段（`SoulIconImage` / `SoulIconSource` / `SoulMetadata.emoji` 等）。

### 清单
- [x] 侧边胶囊：面板宿主仅面板可见时可交互；胶囊改为独立紧凑窗口级宿主（44×88 命中区 + 透传容器 hitTest；commit 82ef11a）
- [x] 合并 `feat/flat-greek-avatars` 到 main（commit e341b64）
- [x] 删除旧 Olympus 接口与 CI/文档/检查引用（保留 Grok 共享运行时）
- [x] 删除 minis 遗留入口、emoji/图片头像渲染与兼容字段（处理房间 emoji 图标回退）
- [x] 静态检查（git diff --check / 符号穷举 / 括号平衡）并核对 CI 静态测试源码扫描断言
- [x] 提交 push + CI ios-build.yml 成功 + 下载 IPA 替换旧包并报告

### 验证
- [x] 静态检查：`git diff --check` 通过；修改的 21 个 Swift 文件括号/字符串平衡；`rg` 穷举确认无 `SoulIconImage` / `SoulIconSource` / `OlympusGod` / `OlympusAvatar*` / `OlympusEngine` / `OlympusRig` / `OlympusDecor` / `rawEmoji` / `photoItem` 等残留引用，`SoulIconView` 无 `cornerRadius:` 调用，`SoulMetadata(` 仅剩三参调用
- [x] CI `ios-build.yml` 50731188095 success（`16a27b6`）：Grok / Flat Greek / Pure Bot 等静态检查与 Xcode 构建全过；`Grok Avatar Preview` 50731188137、`Flat Greek Avatar Preview` 50731188071 均 success
- [x] 新 IPA：`artifacts/ipa/Psyche-0.1.0-16a27b6-unsigned.ipa`（93,749,145 B，SHA-256 `2a6503903017c90e5f21030806305289ac40bebd4f6e5ab62e066b212c15baf1`），旧 `9cafb30` 包已删除

### Review
- 第六轮已交付：侧边胶囊触摸穿透修复（`82ef11a`）、合并 `feat/flat-greek-avatars`（`e341b64`）、删除旧 Olympus 与 minis 头像接口（`16a27b6`）。
- 头像现只剩 Flat Greek 与 Grok：`SoulIconView` 仅识别 `greek:<name>` / `grok:<shape>:<color>`，其余回退默认 sparkle；`soul.icon` 只接受 token 或空串。房间 `room.icon` 的 emoji 回退改为纯 `Text`。
- 待真机确认：对话页所有按钮/退出恢复可点、右缘胶囊单指可点且不吞下层触摸、Soul 设置与 Bot 编辑页仅显示 Greek/Grok 选择入口。

## 2026-12-21 — 第七轮：全面移除头像体系改为字母头像 / 首页搜索键盘 / 返回闪烁 / 筛选条交互

**将调用**：write-swift（SwiftUI 焦点绑定、手势、轻量 View 拆分与 Swift 接口清理）；无其他匹配 skill

### 口径
- 删除全部 Flat Greek / Grok / Olympus 头像引擎、视图、选择器、检查、workflow、文档；删除全部 `icon` 数据接口（`SoulMetadata.icon`、`BotProfile.icon`/`displayIcon`、SOUL.md `icon:`、`soul.icon` 配置项、Backup `BackupBotRecord.icon`、SQLite `bots.icon` 读写、Bot 管理工具 icon 参数）。保留 `BotRoom.icon`、`BotTemplate.icon` 等非 Bot 头像字段。
- 单 Bot 头像统一改为默认纯色圆底 + Bot 名字首字/首字母（按名字稳定哈希取固定调色板，白字高对比）。群聊头像为多个 Bot 头像横向叠放（后者压在前者之上），每个头像外圈描一圈随深浅色变化的 app 背景色描边。
- 首页搜索框：修复父级 `@FocusState searchFocused` 未绑定任何视图导致 `homeOwnsKeyboard` 恒为 false、首页不跟随键盘安全区抬起。
- 首页返回闪烁：稳定首页玻璃控件子树（去掉 pop 时条件插入的 ⌘F 子视图、避免非首页拥有键盘时键盘 hide 事件扰动首页 dock 参数、避免返回时 scroll-edge settle 抖动）。
- 首页右上筛选：展开后最右固定为叉叉按钮，左侧胶囊区域裁剪在其左侧且右滑时无法越过叉叉，直接渐隐/收起。

### 清单
- [x] 删除头像体系文件、检查、workflow、文档及全部 `icon` 字段/配置/持久化/备份/工具接口
- [x] 新增字母头像组件与群聊叠放描边，替换全部 20+ 处头像渲染与导出/设置/编辑页入口
- [x] 更新 Standalone 测试（保留 CI 源扫描断言）与 xcstrings 相关文案清理
- [x] 修复首页搜索框键盘抬起（FocusState 直连）与首页液态控件返回闪烁
- [x] 重做首页筛选条展开布局与右滑收起交互
- [x] 静态检查 + 提交 push + CI ios-build.yml + 下载 IPA 替换旧包并报告

### 验证
- 静态：`SoulIconView`/SoulIcon/displayIcon/botIcon/FlatGreek/GrokAvatar/Olympus/soul.icon/localFocused/novaKeyboard 全部清零；改动 Swift 文件括号/引号平衡检查通过；xcstrings 删除 15 个死 key 后 JSON 校验通过（939 行删除）。
- CI：首次 run 50745098279 失败（`a629d88`，`HomeFilterStrip.spring` 未标注可选类型导致 `Animation?` 未解包）；修复为 `Animation?` 后提交 `ec4a16d`，run 50746129183 success（含全部 standalone 静态检查与 Xcode 26 Release 构建）。
- IPA：`artifacts/ipa/Psyche-0.1.0-ec4a16d-unsigned.ipa`，93,123,816 字节，SHA-256 `9d172d88979af3498c51b054fbb7d6707632685df88fb0b350d5661ae2022297`；旧 `16a27b6` 包已删除。

### Review
- 第七轮已交付（`a629d88` + `ec4a16d`）：删除 Flat Greek / Grok / Olympus 头像体系与所有 bot/soul `icon` 数据接口（SoulMetadata、BotProfile、SOUL.md、`soul.icon` 配置、Backup、SQLite `bots.icon`、create_bot/update_bot_profile 参数），新增 `BotAvatarView`（名字 FNV-1a 哈希取 12 色固定调色板 + 首字/首字母白字，房间头像以 `PsycheColors.bgCanvas` 动态描边并由后一个压在前一个之上）。
- 首页搜索框根因：子视图用 `@FocusState localFocused` 镜像写回父 `FocusState.Binding` 不会更新父值也不触发 onChange，导致 `homeOwnsKeyboard` 恒为 false；改为 TextField 直接 `.focused(externalFocused)`。
- 返回闪烁缓解：⌘F 按钮常驻不再在 pop 时插入子树；键盘观察移入 `HomeKeyboardBridge` 仅首页拥有键盘时上报读数（ContentView 不再随聊天键盘 hide 重渲染）；`PsycheEdgeFade` 同实例 ScrollView 重新挂载时跳过 settle 抖动；筛选条展开结构重排（固定最右 X、左侧裁剪视口、右滑渐隐/收起、减少 movable 过渡）。
- 待真机确认：首页点搜索框键盘抬起；对话页返回时液态控件不闪；筛选条展开最右固定叉叉、胶囊右滑不能越过叉叉且渐隐/收起；各处头像显示字母圆底、房间头像叠放+深浅色描边。

## 2026-12-21 — 第八轮：全面功能与内核审查（确保稳定运行）

**将调用**：zh-code-reviewer（中文结构化审查，已调用）；write-swift（后续 Swift 修复与审查）

### 口径
- 目标：审查 Psyche Bot 的功能与内核（聊天循环/并发工具/流式、上下文测量与压缩、Provider 协议与鉴权、Bots/房间/记忆/定时任务、SQLite 存储与备份恢复、同步/卸载/后台任务、启动与核心 UI 接线），找出真实 bug 与运行时风险并修复，保证当前版本能稳定运行。
- 范围：只修确认的真实问题，做最小改动；只读审查交给并行子代理，主线程负责复核与修复。
- 本机无 Swift 编译器 / Docker daemon 未运行：可运行 Python 静态检查与文本级一致性审计，Swift 编译验证依赖 CI `ios-build.yml`。

### 清单
- [x] 并行子代理审查：Chat 内核 / Providers / Bots / 存储同步备份 / 启动与核心 UI / 横切一致性
- [x] 本机可运行检查：static_check.py、已删除符号与字段残留、SQLite schema、备份兼容、xcstrings JSON
- [x] 汇总并逐条复核发现，按严重度排序出中文审查报告
- [x] 修复确认的问题（最小改动，遵守 CRLF/xcstrings 约束）
- [x] 静态验证 + 提交推送 + CI + IPA 交付

### 已修问题（45 个文件）
- Chat 内核
  - `AIChatViewModel+AgentLoop.swift`：修复 `stopReason == nil` 死代码分支；每回合把 `pendingThoughtSignatures` 应用到当前 provider（Gemini thought signature 在 fallback 重建后不再丢失）。
  - `AIChatViewModel+Fallback.swift`：`activeEntryId` 在 fallback 中变化后按当前 entry 重建 provider，后续发送与 `processStreamEvents` 不再使用旧 provider。
  - `AIChatViewModel+Compaction.swift` / `AIChatViewModel.swift`：Stop 取消 in-loop 压缩后 `defer` 不再把 `isProcessing` 还原为 true；`isCompacting` didSet 在取消后恢复队列 drain。
  - `AIChatViewModel+Cancel.swift`：`cancelWorkBoundToPreviousModel` 结束后清除后台处理状态并恢复 `promptQueue`。
  - `AIChatViewModel+SSEStream.swift`：Antigravity 工具元数据、thinkingDelta 与 session 传递修复。
- Providers
  - `OpenAIProvider.swift` / `OpenAIAgentProvider+ResponsesAPI.swift`：处理 `error` / `response.failed` 事件，分别映射 transient / provider error，不再静默当作正常结束。
  - `AnthropicAgentProvider.swift`：图片降采样 mediaType 跟随 JPEG；`injectMissingToolResults` 覆盖连续 user 消息。
  - `RequestBodyPatcher.swift` / `OAuthHTTPClient.swift`：thinking 意图按 requestToken 存储并在发送前 strip，防止跨请求/重试串味。
  - `OpenAIAgentProvider+ChatCompletions.swift` / `+ResponsesAPI.swift`：`applyModelOverrides` 真正生效；`LLMProviderFactory.swift` oauth 分支保留 customBaseURL / appendV1。
  - `AntigravityProvider.swift` / `AntigravityAgentProvider.swift`：工具调用元数据与流式事件修复。
- Bots
  - `BotRoomOrchestrator.swift`：`roundGenerations` / `activeTurnTokens` / `pendingMentionBatches` 串行化 mention 批处理，消除并发回合串线。
  - `BotRoutineEngine.swift` / `BotRoutineStore.swift`：`updateRoutine` 的 timeZone 判断修复；tick 末尾裁剪 runs / ended waits / undos，防表膨胀。
  - `BotWebhookStore.swift`：`recordAttempt` 保留 `previousAttempts` 支持回滚。
  - `BotHandoffCoordinator.swift`：`requesterRuntime` 替换 `LocalSwiftBotRuntime`。
- 工具 / 原生 offload
  - `BrowserTabPool.swift`：tabIds 只返回活 tab；显式无效 tab_id 报错；ownership gate + `callerSessionId`；超时链式交接；`forgetOwnership` 清理。
  - `BrowserUseManager.swift` / `+CookiesAndJS.swift`：env 文件经 `PsycheFsRouter.hostURL`。
  - `ISHExecutionCoordinator.swift`：`abandon()` 异步 killProcessGroup + finalizeTimedOutPid。
  - `CalendarOffload.m`：`--limit` 严格校验、`cmd_update` 提前解析 start/end、无效 `--due` 报 `INVALID_ARGS`。
  - `AlarmOffload.m`：三处 semaphore 超时返回错误码而非无限等待。
- 存储 / 同步 / 备份
  - `ChatStoreSyncHydrators.swift`：mergeMemoryDaily dateKey 正则、remoteAdded、stableContentHash(FNV-1a)、conflictKey 入 header、mtime 回填。
  - `SyncCore.swift`：冲突与 applyPortables 后清 `recentlyPushedIds`。
  - `ICloudSharedZoneTransport.swift`：fetchSessionPortables queryCursor 分页。
  - `ChatStore+SyncDirty.swift`：forcePullSession 清 v1+v2 dirty/pushed 记录名。
  - `ChatStore+SyncRemoteRecords.swift`：`loadSingleMessage` 补 `model_id` / `model_display_name` / `provider_type` / `provider_instance_id` 四列，出站 MessageV2 不再丢失模型归属。
  - `BackupImporter+Categories.swift`：importChats 为恢复的消息补 `markDirty("Message")`（之前只标 Session，恢复消息不会被重新上传）。
  - `BackupExporter.swift`：跳过已加密成员防二次加密。
- 系统 / UI / 测试
  - `AppGroupChangeWatcher.swift` 并发安全、`FileProviderExtension.swift` atomicInstall、`VoiceOutputPlayer.swift` drain 后释放音频会话。
  - `ConfigConfirmationGate.swift`：resolve 移除已决项并跳过死 waiter。
  - `PrivacyInfo.xcprivacy` 补 Pasteboard CA92.1；`Localizable.xcstrings` key 同步。
  - 测试同步：`StreamDropNoFinishTests.swift`、`ShellStopAbandonTests.swift`、`BrowserUserAgentPerTabTests.swift`；`scripts/ios-unit-tests/static_check.py` Windows rel 路径 `/`；`static-check-allowlist.tsv` 删 2 条 stale。

### 未修（已知、低风险或需单独设计）
- SessionFileV2 无墓碑；SilentAudio 重试死代码；OffloadPermissionManager 并发；clearDirtyRecord 版本号；configRevision 只在 save() 递增；LoadSession 取消压缩不等待旧任务；Rerun retryFromToolBlock 半应用；PromptQueue 空 parts；pendingThoughtSignatures / warmUpDropByMarker / trimOffloadPaths 只增不删；SpeechRecognitionManager 绕过 AudioSessionCoordinator；CalendarOffload `--priority` 未校验；AlarmOffloadBridge 未知 repeatMode 静默降级；preemptedTabIds tab id 复用误报；BackupZipExtractor 边界/OOM；4 个 standalone 测试 source 数组仍列已删 `ToolLiveSheet+PreviewViews.swift`；`GeminiProviderFactoryChokepointTests` 计数期望 3 实际 4（HEAD 基线即有，CI 不运行）；legacy v1 `CloudSyncEngine+RecordMapping` 的 Message 映射不带归属四列。
- 本机无 Swift 编译器：以上修复经静态检查与 CI 编译验证，运行时行为待真机反馈。

### 验证
- [x] `python -I scripts/ios-unit-tests/static_check.py` → `56 hits, 56 allowlisted, 0 unexplained, 0 stale allowlist entries`
- [x] 改动 Swift/ObjC 文件括号平衡检查全部 ok（`BrowserUserAgentPerTabTests.swift` raw string 为 lexer 已知误报，实际 diff 仅 2 行）
- [x] 测试源码扫描断言复核：`ShellStopAbandonTests`、`BrowserUserAgentPerTabTests` 已同步新调用；xcprivacy plist / xcstrings JSON 校验通过
- [x] CI `ios-build.yml` 50804244441 success（`ef39989`）：全部 standalone 静态检查与 Xcode 26 Release 构建通过
- [x] 新 IPA：`artifacts/ipa/Psyche-0.1.0-ef39989-unsigned.ipa`（93,171,868 B，SHA-256 `f9dd7841d8c96b1279cbd56e1fd9e95faf03510d31057d6219a64a419ce41112`），旧 `ec4a16d` 包已删除

### 交付
- 提交：`74fa570` fix(ios): resolve round-8 functional and kernel review findings（45 文件）；`f8d44c0` / `ef39989` 修复 `BrowserTabPool.swift` 闭包显式 `self.sessionId` 编译错误。
- CI：首轮 `50796538431` 失败（`BrowserTabPool.swift:942` 闭包缺显式 self）；`50799915564` 首次因 macOS runner 容量不足未分配而取消，重跑 attempt 2 暴露 `self.owner` 错误（owner 为参数）；`ef39989` 的 run `50804244441` success。

## 2026-12-22 — 第九轮：首页顶/底渐隐缺失与对话页退出工具栏左移

> 将调用：/write-swift（改 Swift/UIKit 宿主与 SwiftUI 视图）

### 问题定位
- [x] 首页顶/底渐隐消失：`PsycheEdgeFade.swift` 第七轮 `a629d88` 新增的 `lastEngagedScrollView` / `lastEngagedContentHeight` 让首页从聊天页 pop 回来、同一 ScrollView 重挂载时把 `hasEngagedEffect` 直接设为 true，跳过 `settlePsycheScrollEdgeEffect()` 的 1pt nudge。系统 `.soft` edge effect 在宿主离窗/交互对象重置后需要这次 nudge 才会重新渲染 → 顶、底两个 host 同时失效。
- [x] 对话页右滑退出时顶部按钮左移：首页根页面 `.toolbar(.hidden, for: .navigationBar)`，聊天页显示导航栏；iOS 26/27 interactive pop 期间导航栏在「聊天页可见 → 首页隐藏」之间切换，栏内控件随隐藏动画左移。第五轮改成页面内联 `.toolbar` 并未消除该状态切换。

### 修复
- [x] `PsycheEdgeFade.swift`：删除 `lastEngagedScrollView` / `lastEngagedContentHeight` 跳过逻辑；`scheduleSettle` 遇到进行中的导航过渡（`transitionCoordinator`）时用 `animate(alongsideTransition:completion:)` 推迟到 pop/push 过渡结束后再 nudge，带 token 的兜底定时器防止 completion 丢失或重复执行，过渡取消时也重新 settle。
- [x] 首页导航栏保持「存在但透明、无 item」：去掉 `.toolbar(.hidden, for: .navigationBar)`，改用 `.toolbarBackground(.hidden, for: .navigationBar)`，消除 pop 时 hide/show 切换。
- [x] 首页继续用自绘悬浮顶栏：根视图 `.ignoresSafeArea(.container, edges: [.top, .bottom])`，用新增的 `PsycheDisplayGeometry.topSafeAreaInset`（key window 状态栏高度）手动补 `homeTopBar` 顶部与 `topInset`。
- [x] 新增 `HomeNavigationBarPassthrough`（UIViewRepresentable）：首页在栈顶时把所属 `UINavigationBar.isUserInteractionEnabled` 置 false，避免透明空栏截走悬浮顶栏触摸；push 后 / 离窗 / 非栈顶立即恢复。

### 验证
- [x] `python -I` / node 括号与字符串平衡检查
- [x] `static_check.py` 与 standalone 源码扫描断言复核
- [x] 提交、推送、CI `ios-build.yml` 成功、下载新 IPA 并清理旧包
- [ ] 真机待确认：首页 pop 回退后顶/底渐隐仍在且不闪；对话页右滑退出顶栏按钮不左移、首页顶栏按钮可点

### 交付
- 提交：`ffb0405` fix(ios): restore home edge fades and stop chat toolbar shift on pop（4 文件）
- CI：run `50960338323` success（`ffb0405`，全部 standalone 静态检查与 Xcode 26 Release 构建通过）
- 新 IPA：`artifacts/ipa/Psyche-0.1.0-ffb0405-unsigned.ipa`（93,186,041 B，SHA-256 `b568b2166e6ec3a4598e7bc95dd994732aba093642b397db886a79915241eaa0`），旧 `ef39989` 包已删除

## 2026-12-22 — 第十轮：首页新建按钮迁移、收件箱页与状态筛选菜单

> 将调用：/write-swift（改 Swift/SwiftUI 首页与收件箱视图）；zh-code-reviewer（改动复核，按需）

### 口径
- 首页右上角：新建 Bot 按钮从底部 dock 的 New 胶囊移到顶栏右侧，改成默认（无 tint）圆形玻璃球按钮；点按直接新建 Bot，长按菜单保留 New Bot / New Group Chat。
- 首页底部 dock：搜索框左侧新增收件箱圆形玻璃按钮（`tray` 图标），点按 push 到新页面 `HomeInboxView`，按分区列出需要用户操作的问题：Needs Permission（待允许工具调用）、Needs Reply（待回复：`user_ask` 待答 / 房间 Bot waiting-on-you）、Errors（Bot 当前会话持久化的模型/回合错误、房间 no-signal）。
- 收件箱行内可 Allow / Deny 待审批；点按行跳转到对应 Bot / 群聊 / 会话。
- 首页底部 dock：搜索框右侧新增筛选圆形玻璃按钮，点按弹出菜单选择 Bot 状态（All Statuses + 现有 `HomeFilterKind` 工作/需要回复/已暂停/空闲/出错/等待定时）；有筛选时按钮以主色 tint 标识；移除原顶栏可展开筛选胶囊条。
- 搜索展开时两侧按钮滑出并淡出（沿用原搜索展开动画，无按钮截断搜索框）。

### 改动清单
- [x] `HomeBotListView.swift`：顶栏改为 gear + 右侧 `homeNewBotButton`（Menu primaryAction 新建 Bot，长按菜单新建 Bot / 群聊）；删除 `homeFilterCapsule` / `homeFilterToggleButton` / `HomeFilterStrip`；底部 dock 改为 inbox 圆按钮 + 搜索胶囊 + filter Menu 圆按钮（56pt 同心尺寸，展开时两侧滑出）；新增 `openInbox()` / `presentNewBot()` / `presentNewRoom()`
- [x] `ContentView.swift`：删除 `isFilterBarExpanded`
- [x] `ContentView+Layout.swift`：`HomeNavRoute` 增加 `.inbox`，`homeNavDestination` 分发到 `HomeInboxView`
- [x] `HomeInboxResolver.swift`（新）：纯解析器，汇总 `BotApprovalCenter.pending`、`UserAskCenter.asks`、房间活动（waitingOnYou / noSignal，按 180s freshness）、`PersistedSessionError`（仅 Bot 当前主会话）；按 approval → needsReply → error 排序
- [x] `HomeInboxView.swift`（新）：收件箱页面（分区卡片、审批 Allow/Deny、行点按跳转、空状态、`.soft` 顶渐隐、`ChatStore.shared.loadLatestSessionErrors()` 异步刷新）
- [x] `ChatStore+Messages.swift`：新增 `PersistedSessionError` 与 `loadLatestSessionErrors()`（按 session 取 sort_order 最大行，仅保留 `error_info` 非空）
- [x] `HomeDockSurfaces.swift`：删除不再使用的 `HomeNewBotGlassCapsule`
- [x] `Localizable.xcstrings`：新增 11 个英文 key 及 zh-Hans 翻译（使用 `scripts/add_localization.py`）

### 验证
- [x] 括号/字符串平衡检查、`git diff --check`、xcstrings JSON 校验
- [x] `static_check.py`（56 hits / 56 allowlisted / 0 unexplained）
- [x] standalone 源码扫描断言复核：`PureBotModeChecks`（保留 `"New Bot"`、`gearshape`、ScrollView、edge host 等断言）、`IdleTimerLeaseTests`（debugMenu lease 计数=2）、`AlwaysOnModeTests` 等目录聚合断言不受新文件影响
- [x] 提交、推送、CI `ios-build.yml` 成功、下载新 IPA 并清理旧包
- [ ] 真机待确认：右上角玻璃球新建 Bot / 长按群聊菜单；搜索框左右收件箱与筛选按钮布局及搜索展开动画；收件箱三类事项显示、Allow/Deny 与跳转

### 交付
- 提交：`57ab13b` feat(ios): move new bot to top bar, add home inbox and filter menu（9 文件）
- CI：run `50966194534` success（`57ab13b`，全部 standalone 静态检查与 Xcode 26 Release 构建通过；`a157e8d` 的并发 run `50963939180` 被自动取消）
- 新 IPA：`artifacts/ipa/Psyche-0.1.0-57ab13b-unsigned.ipa`（93,237,336 B，SHA-256 `c211a44d77c474b49f55bc55955929d7249bb0d7d242a6d6e7a8a1380d552dc1`），旧 `ffb0405` 包已删除

## 2026-12-22 — 第十一轮：导入 Keyline Icons 全套图标库

> 将调用：无匹配 skill（仅引入第三方 SVG 图标资源，不改 Swift / 构建逻辑）

### 口径
- 用户提供 https://keylineicons.com/icons，要求把网站 icon 全部拿过来，并确认「先存为一个图标库」（不接入 app 构建 / `Assets.xcassets`）。

### 改动清单
- [x] `vendor/keyline-icons/icons/`：从上游仓库 `keyline-icons/keyline-icons`（commit `27ee701`）取全套 21,616 个规范化 SVG——2,702 个图标 × 4 风格（stroke / two-tone / duotone / fill）× 圆角 / sharp（`icons/sharp/{stroke,two-tone,duotone,fill}`），24×24 网格、全部使用 `currentColor`
- [x] `vendor/keyline-icons/LICENSE`（MIT，Copyright (c) 2026 Keyline Icons）与上游 `README.md` 原样保留
- [x] `vendor/keyline-icons/UPSTREAM.md`：记录来源仓库、上游 commit、导入日期、目录结构与数量
- [x] `THIRD_PARTY_LICENSES.md`：新增「Vendored icon libraries」条目

### 验证
- [x] 八个目录各 2,702 个 SVG，共 21,616 个；文件名集合逐目录一致
- [x] 与网站 `/icon-art/regular.json`、`/icon-art/sharp.json` 的 2,702 个 slug 集合完全一致
- [x] 全部 SVG 含 `currentColor`；`src/` 无改动（不参与 app 构建）

## 2026-12-22 — 第十二轮：接入 Kubai Icons 线性图标替换 SF Symbols

> 将调用：`/kubai-icons`（本轮已调用，选用线性 line 风格：24 网格圆角线条、留白多、`currentColor`）

### 口径
- 用户要求接入 Kubai Icons，选圆润、留白多的图标替换现有 app 图标（SF Symbols）。
- 方案：把 Kubai 线性 SVG 做成 `Assets.xcassets/KubaiIcons` 模板矢量图（`template` 渲染，继承 `foregroundStyle` / tint），SF Symbol 名 → Kubai 图标名做静态映射；`PsycheIconView`、`PsycheLabel`、`PsycheIcon.uiImage(for:)` 优先取 Kubai 资产，未映射的保留 SF Symbol 回退。未采用 `KubaiIcons` Swift 包（其 `color: .primary` 不继承调用方前景色、要求 iOS 17+、本地副本缺资源）。
- 368 个 SF Symbol 映射到 232 个 Kubai 线性图标；`control`、`escape`、`apple.logo`（Kubai `apple` 是水果）保留 SF 回退；Widget 小组件、App Intents/快捷指令图标属系统表面，不改。

### 改动清单
- [x] `src/ios/Assets.xcassets/KubaiIcons/`（新）：`Contents.json`（`provides-namespace: false`）+ 232 个 `kubai_<slug>.imageset`，SVG 取自 `kubai-icons-static@0.31.1` 的 `svg-line/`，仅将 `currentColor` 换成 `#000000`，`preserves-vector-representation` + `template-rendering-intent: template`
- [x] `src/ios/Views/DesignSystem/PsycheKubaiIcons.swift`（新）：`symbolToSlug` 映射表、`assetName(forSystemName:)`（含 `.fill` 归一化）、`uiImage(forSystemName:pointSize:)`、`PsycheKubaiIconView`
- [x] `PsycheIcons.swift`：`PsycheIconView` / `PsycheLabel`（默认图标尺寸 18pt `@ScaledMetric`）/ `PsycheIcon.uiImage(for:)` / 实例 `uiImage` 优先使用 Kubai 资产，否则回退 SF Symbol（保留 `Image(systemName:` 回退分支）
- [x] 直接 `Image(systemName:)` / `Label(_, systemImage:)` 调用点改为 `PsycheIconView` / `PsycheLabel`：`HomeBotListView.swift`（10 处）、`HomeInboxView.swift`（4 处）、`BotEditorSheet.swift`（2 处）、`BotAPISettingsView.swift`（2 处）、`SettingsSheet.swift`（2 处）
- [x] `PureBotModeChecks.swift`：HomeBotListView 顶栏设置断言改为 `PsycheIconView(systemName: "gearshape"`
- [x] `vendor/kubai-icons/LICENSE-ICONS`、`UPSTREAM.md`；`THIRD_PARTY_LICENSES.md` 新增 Kubai Icons（MIT）条目

### 验证
- [x] 232 个 imageset 与映射表一一对应（无多余、无缺失），无残留 `currentColor`，均为 template + vector
- [x] 新引用的全部 SF 名（gearshape / plus / xmark / tray / filter / magnifyingglass / minus.circle / doc.on.doc / checkmark 等）均在映射表中
- [x] 主 app 源码除 `PsycheIcons.swift` 回退分支外已无 `Image(systemName:)`；无 `Label(_, systemImage:)` 遗留
- [x] `git diff --check`；提交推送、CI 构建与 IPA 交付结果见下

### 交付
- （待 CI 完成后补记）

- 提交：`0efe2524` feat(ios): replace SF Symbol UI icons with Kubai line icon set（分支 `keyline-icons`，基于 `main` + `c25dd766`）
- CI：run `50976762241` success（`0efe2524`，workflow_dispatch 于 `keyline-icons`；全部 standalone 检查与 Xcode 26 Release 构建通过）
- artifact `Psyche-0.1.0-Release-unsigned-ipa`：解压后 `Payload/Psyche.app/Assets.car` 含全部 232 个 `kubai_*` 资产
- 新 IPA：`D:\Psyche-Project\artifacts\ipa\Psyche-0.1.0-0efe252-unsigned.ipa`（93,618,836 B，SHA-256 `54cd7d84b7c1e2557c58de58bfb7cb897b0508a94c1a8bbb6b727156d1b7b35a`），旧 `57ab13b` 包已删除

## 2026-12-22 — 第十三轮：首页渐隐/搜索上抬/设置按钮修复、换 Keyline 图标、移除侧边对话

> 将调用：`/write-swift`（Swift 改动复核）；`/kubai-icons` 为上一轮已调用（仅作上下文）

### 口径
- 用户先要求只讲原因，确认后要求「先修首页渐隐、搜索上抬和设置按钮，改完先不构建，继续改剩下的」：同时换成 Keyline 图标、彻底去掉侧边对话。本轮不构建、不推送（避免触发 CI），仅本地提交。

### 改动清单
- [x] 首页渐隐：HomeBotListView 顶部/底部叠加确定性 `PsycheEdgeFadeBar`（阶梯渐变画布色，不再只依赖 iOS 26 系统 scroll-edge host）；顶部高度 `topSafeArea + topBarInsetHeight + topFadeExtraHeight`，底部 `concentricEdgeInset + pillHeight + homeBottomFadeExtraHeight` 并随键盘抬升。
- [x] 搜索框上抬：首页根视图无条件 `.ignoresSafeArea(.keyboard, edges: .bottom)`；`HomeBottomSearchDock.bottomInset` 在 keyboard overlap > 0 时返回 `keyboardOverlapHeight + keyboardClearance`，原先误以为容器底部会自动收缩。
- [x] 设置按钮：`HomeNavigationBarPassthroughView` 改为记录并禁用导航栏、其包裹容器及页面宿主之外的同级导航 chrome（`savedInteractions` 可恢复），`findNavigationController()` 增加窗口根控制器遍历兜底。
- [x] 图标换 Keyline：新增 `PsycheKeylineIcons.swift`（368 个 SF Symbol → 225 个 Keyline stroke slug）；`Assets.xcassets/KeylineIcons/` 225 个 template 矢量 imageset（来源 `vendor/keyline-icons/icons/stroke`）；删除 `PsycheKubaiIcons.swift`、`Assets.xcassets/KubaiIcons/`、`vendor/kubai-icons/`；`PsycheIcons.swift` 改走 Keyline；更新 `THIRD_PARTY_LICENSES.md`、`vendor/keyline-icons/UPSTREAM.md`。
- [x] 删除侧边对话：删除 `Views/ContentView/SideThreads/`（6 文件）、`BotSegmentsSheet.swift`、`BotThreadToolsTests.swift`；清理 `BotSheetsModifier`、`ContentView`、`AIChatView`（含 `chatPanelEmbedded` 环境键及 `composerPullUpSheetConfiguration`）、`ChatToolbarHost`、`AIChatView+NavigationTitle`、`AIChatView+TrailingMenu`；Agent 侧移除 `start_thread` / `list_threads` / `close_thread`、`BotThreadGuard`、侧边线程创建/归档/重命名 API、handoff 的 side thread 目标、提示词与工具参数；保留 `read_own_chat`、主线程段与 `isChild`/`parentSessionId` 共用字段；`listBotSegments` SQL 过滤历史 `bot-side` / `bot-self-thread` 行；清理 `Localizable.xcstrings` 27 个键及测试文案。

### 验证（静态，未构建）
- [x] Swift 括号/字符串平衡检查（修改的 Swift 文件）、`git diff --check` 归零
- [x] Keyline 映射一致性：368 个 symbol 映射 225 个 slug，imageset 225 个，无缺失/多余，无残留 `currentColor`
- [x] 全仓无 `Kubai`/`kubai_` 引用；侧边对话标识仅剩 SQL 历史过滤与测试负向断言
- [x] 修复发现的问题：删除 `chatPanelEmbedded` 环境键后 `AIChatView.swift` 仍有引用（`anchorsToScreenBottom`、background）及 `ComposerPullUpSheet` / `PsycheFloatingGlassSheet` 注释残留
- [ ] 构建 / CI / IPA（按用户要求暂缓；下次构建时一并验证）
- [ ] 真机待确认：首页顶/底渐隐观感、搜索框随键盘上移、左上角设置按钮可点

### 交付
- 待构建后补记

## 2026-12-22 — 第十四轮：清理死文件与 stale 本地化键

> 将调用：无匹配 skill（仅删除零引用文件、清理工程文件条目与 xcstrings 过期键）

### 改动清单
- [x] 删除 8 个零引用文件（2,743 行 / 约 125 KB）：`MarkdownRenderView.swift`、`PsycheSidebarAsciiField.swift`、`SidebarSurfaces.swift`、`PsycheSidebarAsciiBackdrop.swift`、`ChatTurnScreenshot.swift`、`ISHCommandExecutionExample.swift`、`SpeechLanguagePickerSheet.swift`、`PsycheSidebarAsciiFieldTests.swift`
- [x] `project.pbxproj`：移除 `ChatTurnScreenshot.swift` 与 `MarkdownRenderView.swift` 的 8 行 PBXBuildFile / PBXFileReference / group / Sources 条目
- [x] `Localizable.xcstrings`：删除全部 705 条 `extractionState: stale` 条目，3716 → 3011 条；保留条目内容与顺序与 HEAD 完全一致
- [x] 清理 3 处残留注释（`ContentView.swift`、`MessageListInfrastructure.swift`、`SelectableMarkdownTextView+BlockquoteBars.swift`）

### 验证（静态，未构建）
- [x] 全仓无已删文件符号引用；pbxproj 括号平衡、无悬空 UUID；xcstrings JSON 合法、stale=0
- [x] `git diff --check` 通过
- [ ] 构建 / CI / IPA（仍按上一轮要求暂缓）

## 2026-12-22 — 第十五轮：完全 Psyche 化（清除 Zen 残留）

> 将调用：无匹配 skill（仅删除未参与编译的暂存源码与注释更名）

### 改动清单
- [x] 删除 `vendor/zen-composer/`（57 个未加入 app target、未参与编译的 Zen 输入框暂存文件）
- [x] 编译源码注释与特性标记去 Zen：`T-composer-zen-growth` → `T-composer-growth`，注释中的 Zen 改为中性表述（5 个文件，24 行）
- [x] 保留第三方服务名 OpenCode Zen 及其 URL（属外部品牌，不改）

### 验证（静态，未构建）
- [x] 编译源码与文件名无 Zen/ZenComposer 残留（OpenCode Zen 除外）
- [x] Swift 括号平衡、`git diff --check` 通过

## 2026-12-22 — 第十六轮：清理无用注释并统一为正式风格

> 将调用：无匹配 skill（仅注释文本整理，不改动可执行代码）

### 改动清单
- [x] 扫描全部 1,259 个 Swift 文件，处理 1,238 个文件的注释
- [x] 删除无保护价值的独立 `//` 注释与行尾注释（保留测试固定断言、静态检查白名单命中的行）
- [x] `///` 文档注释压缩为首句摘要（≤220 字符、按 100 列换行），去掉 `[T-*]` 标签、口语化表述与感叹号
- [x] 文件头统一为 `// <文件名> / // Psyche`；保留 `// MARK:`、`// BEGIN/END` 标记
- [x] 统计：总行数 454,447 → 379,026（-75,421）；注释行 doc 41,442 → 14,577、plain 56,141 → 7,542、inline 2,632 → 1,101、tags 3,886 → 259；MARK 3,543 与 BEGIN/END 标记零丢失

### 验证（静态，未构建）
- [x] 词法级对比 HEAD：1,238 个文件中可执行代码（去注释、规范化空白后）0 处变化
- [x] `git diff --check` 无真实空白问题（仓库现有文件为 CRLF，diff 检查会对新增行报 CR）
- [x] 未构建 / 未推送（按用户要求暂缓）
