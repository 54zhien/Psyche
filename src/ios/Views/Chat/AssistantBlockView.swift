import SwiftUI
import Combine

// MARK: - Assistant Block View (individual block — isolated invalidation)

struct AssistantBlockView: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: ChatMessage
    let isActiveMessage: Bool
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var onTapBlank: ((CGPoint) -> Void)?
    /// [#414] Asked at tap time whether this block is the text block the usage capsule sits under; when
    /// set, blank taps only count in its last lines.
    var blankTapEligible: (() -> Bool)? = nil
    var onShareMessages: (() -> Void)?
    /// Selection-menu read-aloud hooks, plumbed down to SelectableMarkdownView (nil for non-text or
    /// streaming contexts).
    var onReadAloud: (() -> Void)?
    var onSpeakText: ((String) -> Void)?
    var browserPool: BrowserTabPool?
    var toolSnapshots: [ToolSnapshotItem] = []
    @Binding var highlightedBlockId: UUID?
    @Binding var detailBlock: AssistantBlock?
    private var isHighlighted: Bool { highlightedBlockId == block.id }

    var body: some View {
        switch block.kind {
        case .text:
            if !block.content.isEmpty {
                textBlockView
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(ChatColors.accent.opacity(isHighlighted ? 0.10 : 0))
                    )
            }
        case .thinking:
            ThinkingBlockView(
                block: block,
                isStreaming: isActiveMessage && message.blocks.last?.id == block.id
            )
            .padding(.vertical, 2)
        case .shellTool:
            ToolCapsuleView(block: block, icon: "terminal", category: .green,
                            commandStartTime: commandStartTime, onStop: onStop, browserPool: browserPool,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .fileReadTool:
            ToolCapsuleView(block: block, icon: "doc.text", category: .neutral,
                            commandStartTime: commandStartTime, onStop: onStop,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .fileWriteTool:
            ToolCapsuleView(block: block, icon: "doc.text.fill", category: .blue,
                            commandStartTime: commandStartTime, onStop: onStop,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .fileEditTool:
            ToolCapsuleView(block: block, icon: "square.and.pencil", category: .orange,
                            commandStartTime: commandStartTime, onStop: onStop,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .browserTool:
            ToolCapsuleView(block: block, icon: "globe", category: .blue,
                            commandStartTime: commandStartTime, onStop: onStop, browserPool: browserPool,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .readImageTool:
            ToolCapsuleView(block: block, icon: "photo", category: .purple,
                            commandStartTime: commandStartTime, onStop: onStop,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .memoryTool:
            ToolCapsuleView(block: block, icon: "brain.head.profile", category: .purple,
                            commandStartTime: commandStartTime, onStop: onStop,
                            toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
        case .userAskTool:
            // [T-user-ask] The interactive question card.
            UserAskCardView(block: block)
        case .delegateTool:
            if HelperBlockInfo.controlSummary(block) != nil {
                ToolCapsuleView(block: block, icon: "slider.horizontal.3",
                                category: .purple,
                                commandStartTime: commandStartTime, onStop: onStop,
                                toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
            } else {
                HelperBlockView(block: block, detailBlock: $detailBlock)
            }
        case .info:
            let lines = ChatSearchDisplayText.infoLines(block.content)
            let displayReasons = lines.reasons
            let switchedLine = lines.switched
            let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
            HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                PsycheListIconBadge(systemImage: switchedLine == nil ? "info.circle" : "arrow.triangle.2.circlepath", tint: .orange)
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    ForEach(Array(displayReasons.enumerated()), id: \.offset) { i, line in
                        SearchHighlightText(line, blockId: block.id, field: .line(i), messageId: message.id)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(2)
                    }
                    if let switchedLine {
                        SearchHighlightText(switchedLine, blockId: block.id, field: .title, messageId: message.id)
                            .font(PsycheTypography.labelMedium)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(PsycheSpacing.sm)
            .background(PsycheColors.bgPrimary, in: shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                    .allowsHitTesting(false)
            }
            .contextMenu {
                Button {
                    UIPasteboard.general.string = block.content
                } label: {
                    PsycheLabel(AppLocalized("Copy Error"), icon: .copy)
                }
            }
        }
    }

    @ViewBuilder
    private var textBlockView: some View {
        SelectableMarkdownView(
            markdown: block.content,
            cachedContent: block.cachedMarkdown,
            cachedAttributedString: block.cachedAttributedString,
            messageId: message.id,
            blockId: block.id,
            onTapBlank: onTapBlank,
            blankTapEligible: blankTapEligible,
            onShareMessages: onShareMessages,
            onReadAloud: onReadAloud,
            onSpeakText: onSpeakText
        )
        .fixedSize(horizontal: false, vertical: true)
        .modifier(PsycheOpenURLHandler())
    }
}

// MARK: - Tool Capsule View (unified pill for all tool types)

struct ToolCapsuleView: View {
    @ObservedObject var block: AssistantBlock
    let icon: String
    let category: PsycheCategoryTint
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var browserPool: BrowserTabPool?
    var toolSnapshots: [ToolSnapshotItem] = []
    @Binding var detailBlock: AssistantBlock?
    /// Drives the background-suspension info alert.
    @State private var showBgHintAlert = false
    /// Confirmation + result alerts for undoing a memory_write straight from the tool capsule's long-press
    /// menu.
    @State private var showRevokeMemoryAlert = false
    @State private var revokeMemoryResult: String?
    @State private var showRevokeMemoryResultAlert = false
    @ObservedObject private var keepAlive = BackgroundKeepAliveManager.shared

    /// Show the yellow ⓘ hint only when this tool was flagged as background- suspended AND enhanced
    /// background is not already effective (nothing to suggest if it is on).
    private var showBgSuspendedHint: Bool {
        block.wasBackgroundSuspended && !keepAlive.enhancedBackgroundEffective
    }
    /// The ⓘ is about a slow continued-task period, not a suspension (read when the published flag
    /// re-renders the view).
    private var bgHintRanSlowly: Bool {
        ContinuedRunHintStore.blockIds.contains(block.id)
    }
    /// Used to suppress the "Re-run From Here" long-press menu item while the agent loop is busy - tapping
    /// it mid-run would corrupt the in-flight processing state.
    @EnvironmentObject private var vm: AIChatViewModel

    /// Whether this block is a `memory_write` that carries input args at all - the cheap check that decides
    /// whether the Undo menu item is offered.
    private var isRevocableMemoryWrite: Bool {
        guard case .memoryTool(let action) = block.kind, action == "memory_write" else { return false }
        guard let args = block.toolInputArgs else { return false }
        return !args.isEmpty
    }

    /// The text this block wrote to memory.
    private var memoryWriteContent: String? {
        guard case .memoryTool(let action) = block.kind, action == "memory_write" else { return nil }
        return MemoryWriteRevoker.writtenContent(fromToolInputArgs: block.toolInputArgs)
    }

    /// Display text: prefer LLM-generated toolSummary, fall back to toolDescription.
    private var displayText: String {
        ChatSearchDisplayText.toolCapsule(block)
    }

    /// The message this capsule belongs to (set by the list cell), so its line can carry search highlights.
    @Environment(\.chatSearchMessageId) private var searchMessageId
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// Human-readable, paste-back-able dump of this tool call + its result for the "Copy Tool Details" menu
    /// action.
    private var toolDetailsClipboard: String {
        let toolName: String
        switch block.kind {
        case .shellTool:     toolName = "shell_execute"
        case .fileReadTool:  toolName = "file_read"
        case .fileWriteTool: toolName = "file_write"
        case .fileEditTool:  toolName = "file_edit"
        case .browserTool:   toolName = "browser_use"
        case .readImageTool: toolName = "read_image"
        case .memoryTool:    toolName = "memory"
        case .delegateTool:  toolName = SubAgentDefinition.toolName
        case .userAskTool:   toolName = UserAskTool.name
        case .text, .thinking, .info: toolName = "unknown"
        }

        let inputBlock: String
        if let raw = block.toolInputArgs, !raw.isEmpty {
            if let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                inputBlock = prettyStr
            } else {
                inputBlock = raw
            }
        } else {
            inputBlock = "(no input captured)"
        }

        var resultText = block.content
        if resultText.isEmpty, let tuId = block.toolUseId,
           let snap = toolSnapshots.first(where: { $0.id == tuId }) {
            resultText = snap.snapshot.text ?? ""
        }
        let hasScreenshot = block.imageFilePath != nil
            || (block.toolUseId.flatMap { tuId in toolSnapshots.first(where: { $0.id == tuId }) }?.snapshot.type == .image)

        let statusStr: String
        switch block.toolStatus {
        case .success:   statusStr = "success"
        case .failed:    statusStr = "failed"
        case .cancelled: statusStr = "cancelled"
        case .running:   statusStr = "running"
        case .streaming: statusStr = "streaming"
        case .none:      statusStr = "unknown"
        }

        var resultMeta = "(\(resultText.count) chars, \(statusStr)"
        if hasScreenshot { resultMeta += ", screenshot" }
        resultMeta += ")"

        return """
        ## Tool Call
        name: \(toolName)
        id: \(block.toolUseId ?? "(none)")
        input:
        \(inputBlock)

        ## Tool Result
        \(resultMeta)
        \(resultText)
        """
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        HStack {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheListIconBadge(systemImage: icon, tint: iconTint)

                HStack(spacing: 0) {
                    SearchHighlightText(displayText, blockId: block.id, field: .body, messageId: searchMessageId)
                        .font(PsycheTypography.sectionHeader.weight(.medium))
                        .foregroundStyle(isSubAgentControl ? category.color : PsycheColors.textPrimary)
                        .lineLimit(1)
                    if case .streaming? = block.toolStatus {
                        PsycheShimmeringText(Text("…"))
                            .font(PsycheTypography.sectionHeader)
                            .accessibilityHidden(true)
                    }
                }
                .lineLimit(1)

                if let dur = durationText {
                    Text(dur)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                if case .running = block.toolStatus {
                    Button {
                        onStop?()
                    } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(PsycheColors.statusErrorText)
                            .frame(width: 10, height: 10)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                            .padding(-3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(AppLocalized("Stop")))
                }
            }
            .padding(.horizontal, PsycheSpacing.md)
            .frame(height: PsycheControlHeight.compact)
            .background(PsycheColors.bgPrimary, in: shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture {
                detailBlock = block
            }
            .contextMenu {
                EquatableMenuGate(key: ToolMenuKey(
                    blockId: block.id,
                    isProcessing: vm.isProcessing,
                    canRevokeMemoryWrite: isRevocableMemoryWrite,
                    canSearchInChat: searchHighlights?.openSearch != nil
                )) {
                    Button {
                        UIPasteboard.general.string = toolDetailsClipboard
                    } label: {
                        PsycheLabel(AppLocalized("Copy Tool Details"), icon: .copy)
                    }
                    if let open = searchHighlights?.openSearch {
                        Button {
                            open(nil)
                        } label: {
                            PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                        }
                    }
                    if !vm.isProcessing {
                        Divider()
                        Button(role: .destructive) {
                            NotificationCenter.default.post(
                                name: .rerunFromToolBlock,
                                object: nil,
                                userInfo: ["blockId": block.id]
                            )
                        } label: {
                            PsycheLabel(AppLocalized("Re-run From Here"), icon: .refresh)
                        }
                    }
                    if isRevocableMemoryWrite {
                        Divider()
                        Button(role: .destructive) {
                            showRevokeMemoryAlert = true
                        } label: {
                            PsycheLabel(AppLocalized("Undo This Memory Write"), icon: .trashSlash)
                        }
                    }
                }
                .equatable()
            }
            if showBgSuspendedHint {
                Button {
                    showBgHintAlert = true
                } label: {
                    PsycheIconView(.infoCircleFilled, size: 15)
                        .foregroundStyle(.yellow)
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
                .accessibilityLabel(Text(AppLocalized("Background suspension info")))
            }
            Spacer(minLength: 0)
        }
        .alert(
            bgHintRanSlowly
                ? AppLocalized("Ran slowly in the background")
                : AppLocalized("Task may have been paused"),
            isPresented: $showBgHintAlert
        ) {
            Button(AppLocalized("Go Enable")) {
                DeepLinkCoordinator.shared.setFocus(
                    rawQueryValue: BackgroundInterruptionTracker.enableFocusQuery)
                DeepLinkCoordinator.shared.pendingSettingsTarget = .background
            }
            Button(AppLocalized("Maybe Later"), role: .cancel) {}
        } message: {
            Text(bgHintRanSlowly
                 ? AppLocalized("This tool ran slowly in the background. Turning on Enhanced Background helps background tasks run faster.")
                 : AppLocalized("This tool may have been paused by the system while running in the background. Enable enhanced background execution to improve background task reliability."))
        }
        .alert(
            AppLocalized("Revoke Memory"),
            isPresented: $showRevokeMemoryAlert
        ) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Revoke"), role: .destructive) {
                if let written = memoryWriteContent {
                    revokeMemoryResult = MemoryWriteRevoker.revoke(writtenContent: written)
                } else {
                    revokeMemoryResult = AppLocalized("No written content to revoke.")
                }
                showRevokeMemoryResultAlert = true
            }
        } message: {
            Text(AppLocalized("Remove this memory entry from the daily log? This cannot be undone."))
        }
        .alert(revokeMemoryResult ?? "", isPresented: $showRevokeMemoryResultAlert) {
            Button(AppLocalized("OK")) {}
        }
    }

    private var iconTint: PsycheCategoryTint {
        switch block.toolStatus {
        case .success where !isSubAgentControl: return .green
        case .failed: return .red
        case .cancelled: return .orange
        default: return category
        }
    }

    /// True for a status / steer / resume / cancel call on a sub agent.
    private var isSubAgentControl: Bool { HelperBlockInfo.isControlOnly(block) }

    /// Formatted execution duration.
    private var durationText: String? {
        guard let dur = block.toolDuration else { return nil }
        if dur < 1 { return String(format: "%.1fs", dur) }
        if dur < 60 { return String(format: "%.0fs", dur) }
        let mins = Int(dur) / 60
        let secs = Int(dur) % 60
        return "\(mins)m \(secs)s"
    }

}


// MARK: - Tool Group Row (folded run of tool calls)

/// The one line that stands in for a folded run of tool calls: "› Ran 5 tools", then a red "1 failed" /
/// grey "1 cancelled" when any member ended that way.
struct ToolGroupRowView: View {
    let firstBlockId: UUID
    let toolCount: Int
    let failedCount: Int
    let cancelledCount: Int
    /// Summed execution time of the folded calls.
    var duration: TimeInterval? = nil
    let isExpanded: Bool

    /// Fixed so the list can estimate the row exactly (see `estimateItemHeight`), with no first-measure
    /// correction.
    static let rowHeight: CGFloat = 28

    private var title: String { AppLocalized("Ran \(toolCount) tools") }
    private var failedText: String { AppLocalized("\(failedCount) failed") }
    private var cancelledText: String { AppLocalized("\(cancelledCount) cancelled") }
    private var durationText: String? { duration.map(Self.durationText) }

    /// The tool capsule's own duration format ("0.4s", "45s", "2m 10s"), so the total reads like the
    /// per-call times it adds up.
    static func durationText(_ dur: TimeInterval) -> String {
        if dur < 1 { return String(format: "%.1fs", dur) }
        if dur < 60 { return String(format: "%.0fs", dur) }
        let mins = Int(dur) / 60
        let secs = Int(dur) % 60
        return "\(mins)m \(secs)s"
    }

    private var accessibilityText: String {
        var parts = [title]
        if let durationText { parts.append(durationText) }
        if failedCount > 0 { parts.append(failedText) }
        if cancelledCount > 0 { parts.append(cancelledText) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                PsycheIconView(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title)
                if let durationText {
                    Text(verbatim: "·")
                    Text(verbatim: durationText).monospacedDigit()
                }
                if failedCount > 0 {
                    Text(verbatim: "·")
                    Text(failedText).foregroundStyle(.red)
                }
                if cancelledCount > 0 {
                    Text(verbatim: "·")
                    Text(cancelledText)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(ChatColors.secondaryText)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                NotificationCenter.default.post(name: .toolGroupToggled, object: firstBlockId)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .accessibilityHint(isExpanded ? AppLocalized("Hides the tool calls") : AppLocalized("Shows each tool call"))
            .accessibilityAddTraits(.isButton)
            Spacer(minLength: 0)
        }
    }
}

extension Notification.Name {
    static let thinkingBlockToggled = Notification.Name("thinkingBlockToggled")
    /// Posted by `ToolGroupRowView` on tap. `object` is the group's first folded block id (UUID); the
    /// message list flips that group's expanded state and re-lays it out.
    static let toolGroupToggled = Notification.Name("toolGroupToggled")
    /// Posted when a long-press selection menu's "Add to Chat Input" action fires. userInfo["text"] is the
    /// selected text to append.
    static let chatInputAppendRequested = Notification.Name("chatInputAppendRequested")
    /// Posted when an inline media attachment (image / video thumbnail / audio waveform) finishes async
    /// loading and its intrinsic content size changes.
    static let psycheAttachmentSizeChanged = Notification.Name("psycheAttachmentSizeChanged")
    /// Posted from a tool capsule's long-press menu "Re-run from here". userInfo["blockId"] is the
    /// AssistantBlock.id (UUID) of the tapped tool_use.
    static let rerunFromToolBlock = Notification.Name("rerunFromToolBlock")
}

/// Listens for `.rerunFromToolBlock` and drives the re-run.
struct RerunFromToolBlockListener: ViewModifier {
    let vm: AIChatViewModel

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .rerunFromToolBlock)) { note in
            guard let blockId = note.userInfo?["blockId"] as? UUID else { return }
            vm.retryFromToolBlock(blockId: blockId)
            vm.forceScrollToBottom.send()
        }
    }
}

/// View-modifier wrapper around the `chatInputAppendRequested` listener.
struct DismissImmersiveCoversListener: ViewModifier {
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .dismissAllImmersivePresentations)) { _ in
            onDismiss()
        }
    }
}

struct ChatInputAppendListener: ViewModifier {
    let vm: AIChatViewModel
    @Binding var inputFocused: Bool

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .chatInputAppendRequested)) { note in
            guard let text = note.userInfo?["text"] as? String else { return }
            vm.appendToInputText(text)
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
    }
}

// MARK: - Thinking Block View

/// Retired hitch monitor.
@MainActor
final class ThinkingHitchMonitor {
    static let shared = ThinkingHitchMonitor()

    /// Retained so `ThinkingBlockView` keeps compiling; nothing reads it.
    var bodyEvalCount = 0
    var contentLenProvider: (() -> Int)?

    func start(owner: UUID) {}
    func stop(owner: UUID) {}
}

/// "Expand Thinking While Streaming" (Settings > Appearance > Deep Thinking), also offered on a
/// thinking block's long-press menu.
enum ThinkingAutoExpand {
    static let key = "chat.autoExpandThinking"
    static var isOn: Bool { (UserDefaults.standard.object(forKey: key) as? Bool) ?? true }

    /// Menu toggle. `get` runs when the menu opens, so the checkmark is never stale and no cell has to
    /// observe the setting.
    static func binding(liveBlock: @escaping () -> AssistantBlock?) -> Binding<Bool> {
        Binding(get: { isOn }, set: { set($0, liveBlock: liveBlock()) })
    }

    /// Saves the setting and applies it to the block streaming right now, so the change is visible at once
    /// - unless the user already opened or closed that block by hand.
    static func set(_ on: Bool, liveBlock: AssistantBlock?) {
        UserDefaults.standard.set(on, forKey: key)
        guard let b = liveBlock, !b.thinkingUserToggled, b.isThinkingExpanded != on else { return }
        if on { b.flushThinkingBuffer() }
        b.isThinkingExpanded = on
        NotificationCenter.default.post(name: .thinkingBlockToggled, object: b.id)
    }
}

struct ThinkingBlockView: View {
    @ObservedObject var block: AssistantBlock
    let isStreaming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var thinkingUserScrolledAway = false
    @State private var lastThinkingDragAt: Date = .distantPast
    @State private var frozenThinkingContent: String? = nil
    /// Body height (capped like the ScrollView) last reported to the list, so a streaming expanded block
    /// asks for a re-measure once per line of growth, not per flush.
    @State private var lastReportedBodyHeight: CGFloat = 0

    /// The expanded body's height cap (the ScrollView's maxHeight).
    static let bodyMaxHeight: CGFloat = 300
    /// Growth that triggers a re-measure: about one 13pt line with spacing.
    static let bodyRemeasureStep: CGFloat = 20

    /// Bind to block.isThinkingExpanded so state survives cell reuse and triggers cell re-sizing.
    private var isExpanded: Binding<Bool> {
        Binding(
            get: { block.isThinkingExpanded },
            set: { block.isThinkingExpanded = $0 }
        )
    }

    init(block: AssistantBlock, isStreaming: Bool) {
        self.block = block
        self.isStreaming = isStreaming
    }

    var body: some View {
        let cardShape = RoundedRectangle(
            cornerRadius: isExpanded.wrappedValue ? PsycheRadius.card : PsycheRadius.control,
            style: .continuous
        )
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                PsycheIconView(systemName: "brain.head.profile")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PsycheCategoryTint.neutral.color)
                    .frame(width: PsycheSpacing.lg, height: PsycheSpacing.lg)
                    .background(PsycheColors.bgListIcon, in: RoundedRectangle(cornerRadius: PsycheRadius.xs))
                    .accessibilityHidden(true)
                let title = Text(AppLocalized("Deep Thinking"))
                Group {
                    if isStreaming {
                        PsycheShimmeringText(title)
                    } else {
                        title.foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .font(PsycheTypography.sectionHeader.weight(.semibold))
                Spacer()
                HStack(spacing: 4) {
                    if block.content.count > 0 || block.thinkingContentBuffer.count > 0 {
                        let charCount = max(block.content.count, block.thinkingContentBuffer.count)
                        Text(charCount > 1000 ? "\(charCount / 1000)K" : "\(charCount)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    PsycheIconView(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down", size: 11, fallbackWeight: .medium)
                        .foregroundStyle(PsycheColors.iconDisclosure)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                AppLogger(category: "ThinkingCollapse").info("[ThinkingCollapse] tap block=\(block.id.uuidString.prefix(8)) wasExpanded=\(isExpanded.wrappedValue) streaming=\(isStreaming) contentLen=\(block.content.count)")
                block.thinkingUserToggled = true
                if !isExpanded.wrappedValue {
                    block.flushThinkingBuffer()
                }
                isExpanded.wrappedValue.toggle()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(AppLocalized("Deep Thinking")))
            .accessibilityHint(Text(AppLocalized(isExpanded.wrappedValue ? "Show less" : "Show more")))
            .accessibilityAddTraits(.isButton)

            if isExpanded.wrappedValue, !block.content.isEmpty {
                let windowSize = isStreaming ? 2000 : 8000
                let total = block.content.count
                let isTruncated = total > windowSize
                let displayContent: String = frozenThinkingContent ?? {
                    guard isTruncated else { return block.content }
                    let startIdx = block.content.index(block.content.endIndex, offsetBy: -windowSize)
                    let cleanStart = block.content[startIdx...].firstIndex(of: "\n")
                        .map { block.content.index(after: $0) } ?? startIdx
                    return String(block.content[cleanStart...])
                }()

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if isTruncated {
                                Text("Showing last \(displayContent.count / 1000)K of \(total / 1000)K characters", comment: "Thinking window truncation hint")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 4)
                            }
                            let thinkingText = Text(displayContent)
                                .font(.system(size: 13))
                                .foregroundStyle(ChatColors.tertiaryText)
                                .lineSpacing(3)
                            Group {
                                if isStreaming {
                                    thinkingText
                                } else {
                                    thinkingText.textSelection(.enabled)
                                }
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 10)
                                .id("thinkingBottom")
                        }
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ThinkingBodyHeightKey.self, value: g.size.height)
                        })
                    }
                    .frame(maxHeight: Self.bodyMaxHeight)
                    .onPreferenceChange(ThinkingBodyHeightKey.self) { height in
                        remeasureIfGrown(height)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onEnded { value in
                                lastThinkingDragAt = Date()
                                if value.translation.height > 12 {
                                    if !thinkingUserScrolledAway {
                                        thinkingUserScrolledAway = true
                                        frozenThinkingContent = displayContent
                                        AppLogger(category: "ThinkPerf").info("[ThinkPerf] user scrolled away (dy=\(Int(value.translation.height))) — follow paused, content frozen at \(displayContent.count) chars")
                                    }
                                } else if value.translation.height < -12, thinkingUserScrolledAway {
                                    thinkingUserScrolledAway = false
                                    frozenThinkingContent = nil
                                    AppLogger(category: "ThinkPerf").info("[ThinkPerf] user scrolled back (dy=\(Int(value.translation.height))) — following resumed")
                                }
                            }
                    )
                    // [T-thinking-stream-jank] Follow the tail at FLUSH pace
                    // (content updates every 0.3s), not per token. The old
                    // trigger was the per-delta contentUpdateSeq — with it
                    // @Published, an expanded block re-ran body + an animated
                    // scrollTo for every delta (~60-105/s measured); the flush
                    // pace is ~3-4/s for the same visual result.
                    .onChange(of: block.content.count) { len in
                        guard isStreaming, !thinkingUserScrolledAway else { return }
                        if len > 3000 {
                            proxy.scrollTo("thinkingBottom", anchor: .bottom)
                        } else {
                            withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                                proxy.scrollTo("thinkingBottom", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: isStreaming) { streaming in
                        if !streaming {
                            thinkingUserScrolledAway = false
                            frozenThinkingContent = nil
                        }
                    }
                }
            }
        }
        .task(id: isExpanded.wrappedValue) {
            if isExpanded.wrappedValue {
                ThinkingHitchMonitor.shared.contentLenProvider = { [weak block] in
                    block?.thinkingContentBuffer.count ?? -1
                }
                ThinkingHitchMonitor.shared.start(owner: block.id)
            } else {
                ThinkingHitchMonitor.shared.stop(owner: block.id)
            }
        }
        .onDisappear {
            ThinkingHitchMonitor.shared.stop(owner: block.id)
        }
        .background(PsycheColors.bgPrimary, in: cardShape)
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                .allowsHitTesting(false)
        }
        .task(id: block.id) {
            if ThinkingAutoExpand.isOn, isStreaming, !block.thinkingUserToggled, !block.isThinkingExpanded {
                block.isThinkingExpanded = true
            }
        }
        .onChange(of: isStreaming) { streaming in
            if !streaming, !block.thinkingUserToggled {
                AppLogger(category: "ThinkingCollapse").info("[ThinkingCollapse] auto-collapse block=\(block.id.uuidString.prefix(8)) streaming→false userToggled=false contentLen=\(block.content.count)")
                block.isThinkingExpanded = false
                NotificationCenter.default.post(name: .thinkingBlockToggled,
                                                object: block.id)
            } else if !streaming {
                AppLogger(category: "ThinkingCollapse").info("[ThinkingCollapse] stream-end-skip block=\(block.id.uuidString.prefix(8)) userToggled=\(block.thinkingUserToggled) currentlyExpanded=\(block.isThinkingExpanded)")
            }
        }
        .onChange(of: block.isThinkingExpanded) { newValue in
            if !newValue { lastReportedBodyHeight = 0 }
            AppLogger(category: "ThinkingCollapse").info("[ThinkingCollapse] post block=\(block.id.uuidString.prefix(8)) expanded=\(newValue) userToggled=\(block.thinkingUserToggled) streaming=\(isStreaming)")
            NotificationCenter.default.post(name: .thinkingBlockToggled,
                                            object: block.id)
        }
    }
}

extension ThinkingBlockView {
    /// Grow the list cell with a STREAMING, expanded thinking body.
    func remeasureIfGrown(_ naturalHeight: CGFloat) {
        guard isStreaming, isExpanded.wrappedValue,
              let shown = Self.remeasureHeight(natural: naturalHeight, lastReported: lastReportedBodyHeight)
        else { return }
        lastReportedBodyHeight = shown
        NotificationCenter.default.post(name: .thinkingBlockToggled, object: block.id)
    }

    // Kept byte-identical with PsycheTests/Standalone/ThinkingExpandHeightTests.swift.
    // BEGIN remeasureHeight
    /// The capped body height to report, or nil when the cell need not be re-measured: the first visible
    /// height, each ~line of growth, and the moment the cap is reached - never again once capped.
    static func remeasureHeight(natural: CGFloat, lastReported: CGFloat,
                                cap: CGFloat = bodyMaxHeight, step: CGFloat = bodyRemeasureStep) -> CGFloat? {
        let shown = min(natural, cap)
        let firstReport = lastReported == 0 && shown > 0
        let grownALine = shown - lastReported >= step
        let reachedCap = shown >= cap && lastReported < cap
        return (firstReport || grownALine || reachedCap) ? shown : nil
    }
    // END remeasureHeight
}

/// Natural height of an expanded thinking body (inside its ScrollView), read by `ThinkingBlockView`.
private struct ThinkingBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Typing Indicator

struct TypingIndicator: View {
    /// Live Soul name so the indicator reads "<custom name> is thinking…" when the user has renamed the
    /// assistant in Soul settings.
    @State private var soulName: String = {
        let n = SoulStore.cachedMetadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Psyche" : n
    }()

    var body: some View {
        PsycheShimmeringText(Text("\(soulName) is thinking"))
        .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
            let n = SoulStore.cachedMetadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
            soulName = n.isEmpty ? "Psyche" : n
        }
        .font(.system(size: 15, weight: .medium))
    }
}

// MARK: - Thinking Level Sheet

struct ThinkingLevelSheetView: View {
    let currentLevel: ThinkingLevel
    let availableLevels: [ThinkingLevel]
    let onSelect: (ThinkingLevel) -> Void

    var body: some View {
        NavigationStack {
            List {
                thinkingRow(level: .off, isSelected: !currentLevel.isEnabled)
                Section {
                    ForEach(availableLevels, id: \.self) { level in
                        thinkingRow(level: level, isSelected: currentLevel == level)
                    }
                }
            }
            .navigationTitle(AppLocalized("Thinking Intensity"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func thinkingRow(level: ThinkingLevel, isSelected: Bool) -> some View {
        Button {
            onSelect(level)
        } label: {
            HStack {
                PsycheIconView(.thinking, size: 16)
                    .opacity(level == .off ? 0.4 : 1.0)
                Text(level.displayName)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    PsycheIconView(systemName: "checkmark")
                        .foregroundStyle(.blue)
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Tool Copy Button

private struct ToolCopyButton: View {
    var accentColor: Color = .green
    let content: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = content()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                copied = false
            }
        } label: {
            PsycheIconView(systemName: copied ? "checkmark" : "doc.on.doc", size: 11)
                .frame(width: 16, height: 16)
                .foregroundStyle(copied ? accentColor : accentColor.opacity(0.4))
        }
        .animation(.easeInOut(duration: 0.15), value: copied)
    }
}
