import SwiftUI
import Combine

// MARK: - Assistant Block View (individual block — isolated invalidation)

extension Notification.Name {
    static let psycheUISettingChanged = Notification.Name("PsycheUISettingChanged")
    static let psycheUIBlockResized = Notification.Name("PsycheUIBlockResized")
}

struct AssistantBlockView: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: ChatMessage
    let isActiveMessage: Bool
    var allowsIntelligentUI = true
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var onTapBlank: ((CGPoint) -> Void)?
    /// [#414] Asked at tap time whether this block is the text block the usage
    /// capsule sits under; when set, blank taps only count in its last lines.
    var blankTapEligible: (() -> Bool)? = nil
    var onShareMessages: (() -> Void)?
    /// [T-selection-menu-psyche-tts] Selection-menu read-aloud hooks, plumbed
    /// down to SelectableMarkdownView (nil for non-text or streaming contexts).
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
            EmptyView()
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
                // [T-subagent-control-capsule] A status / steer / cancel /
                // resume call is the model operating on its own sub agents —
                // a tool call like any other, so it gets the ordinary tool
                // capsule rather than a bespoke row.
                //
                // The first cut was a centred grey line. It read as a section
                // divider rather than an action, said nothing about WHAT was
                // sent, could not be opened, and its own vertical padding made
                // it taller than the capsules around it. The shared capsule
                // fixes all four at once: same metrics as every other tool, a
                // tappable detail sheet carrying the full arguments and result,
                // and the sub agent accent so it still reads as agent work.
                ToolCapsuleView(block: block, icon: "slider.horizontal.3",
                                category: .purple,
                                commandStartTime: commandStartTime, onStop: onStop,
                                toolSnapshots: toolSnapshots, detailBlock: $detailBlock)
            } else {
                // [T-p2-helper-block-render] Own view: status / tier / elapsed /
                // summary instead of the generic capsule's raw content.
                HelperBlockView(block: block, detailBlock: $detailBlock)
            }
        case .info:
            // Reason lines (⚠️, the middle elided past nine) then the final
            // switched line. [T-in-chat-search] Shared with the search, which
            // must see exactly these lines.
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

    private var precedingCards: Int {
        guard let source = block.interactiveSource, message.blocks.count > 1 else { return 0 }
        return message.blocks.prefix(while: { $0.id != block.id }).reduce(0) { count, prior in
            guard prior.kind == .text, prior.interactiveSource == source,
                  PsycheUIParser.candidate(prior.content) else { return count }
            return count + PsycheUIParser.cardCount(PsycheUIParser.parts(prior.content))
        }
    }

    @ViewBuilder
    private var textBlockView: some View {
        if allowsIntelligentUI, PsycheUIParser.candidate(block.content),
           UserDefaults.standard.bool(forKey: PsycheUIOptions.key) {
            let scope = block.interactiveSource.map { "chat:\($0)" } ?? ""
            PsycheUIResponse(text: block.content, scope: scope, precedingCards: precedingCards,
                             streaming: isActiveMessage, onResize: {
                NotificationCenter.default.post(name: .psycheUIBlockResized, object: message.id,
                                                userInfo: ["block": block.id])
            }) { value in
                renderedMarkdown(value, reuseOriginal: value == block.content)
            }
            .id(block.id)
        } else {
            renderedMarkdown(block.content, reuseOriginal: true)
        }
    }

    private func renderedMarkdown(_ text: String, reuseOriginal: Bool) -> some View {
        SelectableMarkdownView(
            markdown: text,
            fitBubbleWidth: true,
            cachedContent: reuseOriginal ? block.cachedMarkdown : nil,
            cachedAttributedString: reuseOriginal ? block.cachedAttributedString : nil,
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
    /// [T-tool-bg-suspended-hint] Drives the background-suspension info alert.
    @State private var showBgHintAlert = false
    /// [T-ios-memory-write-revoke] Confirmation + result alerts for undoing a
    /// memory_write straight from the tool capsule's long-press menu.
    @State private var showRevokeMemoryAlert = false
    @State private var revokeMemoryResult: String?
    @State private var showRevokeMemoryResultAlert = false
    @ObservedObject private var keepAlive = BackgroundKeepAliveManager.shared

    /// Show the yellow ⓘ hint only when this tool was flagged as background-
    /// suspended AND enhanced background isn't already effective (nothing to
    /// suggest if it's on). Mirrors the BackgroundInterruptionTracker gate.
    private var showBgSuspendedHint: Bool {
        block.wasBackgroundSuspended && !keepAlive.enhancedBackgroundEffective
    }
    /// [T-bka-continued-hint] The ⓘ is about a slow continued-task period,
    /// not a suspension (read when the published flag re-renders the view).
    private var bgHintRanSlowly: Bool {
        ContinuedRunHintStore.blockIds.contains(block.id)
    }
    /// [T-ios-retry-hide-when-processing] Used to suppress the "Re-run From
    /// Here" long-press menu item while the agent loop is busy — tapping it
    /// mid-run would corrupt the in-flight processing state.
    @EnvironmentObject private var vm: AIChatViewModel

    /// [T-ios-memory-write-revoke] Whether this block is a `memory_write` that
    /// carries input args at all — the cheap check that decides whether the Undo
    /// menu item is offered. Deliberately does NOT parse the JSON: this feeds
    /// `ToolMenuKey`, which is rebuilt on every eager body pass, and re-running
    /// `JSONSerialization` there is exactly the per-frame work the menu gate
    /// exists to avoid. Other tools and `memory_get` never match.
    private var isRevocableMemoryWrite: Bool {
        guard case .memoryTool(let action) = block.kind, action == "memory_write" else { return false }
        guard let args = block.toolInputArgs else { return false }
        return !args.isEmpty
    }

    /// The text this block wrote to memory. Parsed lazily — only when the menu
    /// item is actually tapped — same treatment as `toolDetailsClipboard`.
    /// Nil when the args carry no non-empty `content` (e.g. a malformed or
    /// still-streaming tool call), which the confirm action treats as a no-op.
    private var memoryWriteContent: String? {
        guard case .memoryTool(let action) = block.kind, action == "memory_write" else { return nil }
        return MemoryWriteRevoker.writtenContent(fromToolInputArgs: block.toolInputArgs)
    }

    /// Display text: prefer LLM-generated toolSummary, fall back to toolDescription.
    /// [T-subagent-control-capsule] A control call describes itself from the
    /// action it performed ("Resumed 2 sub agent(s)"), which is the whole
    /// point of the row. Its `tool_title` names the RUN it acted on, so
    /// preferring the summary here would label three different operations
    /// on the same sub agent identically.
    /// [T-in-chat-search] Defined once in ChatSearchDisplayText, which the
    /// search reads too.
    private var displayText: String {
        ChatSearchDisplayText.toolCapsule(block)
    }

    /// [T-in-chat-search] The message this capsule belongs to (set by the
    /// list cell), so its line can carry search highlights.
    @Environment(\.chatSearchMessageId) private var searchMessageId
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// [T-ios-tool-bubble-longpress-menu] Human-readable, paste-back-able
    /// dump of this tool call + its result for the "Copy Tool Details"
    /// menu action. Pulls tool name from the block kind, the input JSON
    /// from toolInputArgs (pretty-printed when it parses), and the result
    /// text + status from the block's content / toolStatus (with the
    /// snapshot text as a fallback source).
    private var toolDetailsClipboard: String {
        // Tool name from the block kind.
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

        // Pretty-print the input JSON when possible; otherwise emit raw.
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

        // Result text: prefer the live block content, fall back to the
        // snapshot text matched by toolUseId.
        var resultText = block.content
        if resultText.isEmpty, let tuId = block.toolUseId,
           let snap = toolSnapshots.first(where: { $0.id == tuId }) {
            resultText = snap.snapshot.text ?? ""
        }
        let hasScreenshot = block.imageFilePath != nil
            || (block.toolUseId.flatMap { tuId in toolSnapshots.first(where: { $0.id == tuId }) }?.snapshot.type == .image)

        // Status string.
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

                // Execution duration (shown after completion). The HH:mm:ss
                // start time is surfaced inside the detail view's bottom bar
                // (ToolLiveSheet.bottomBar) instead of here — the inline
                // pill list stays clean.
                if let dur = durationText {
                    Text(dur)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                // Stop button for running commands
                if case .running = block.toolStatus {
                    Button {
                        onStop?()
                    } label: {
                        // Visual: 10×10 red square unchanged. Hit area enlarged to
                        // 24×24 via an expanded contentShape, while the negative
                        // padding pins the *layout* footprint back to 18×18 so the
                        // capsule width/height is identical to before.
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
                // [T-ios-msg-contextmenu-recursion-crash] Gate the eager menu
                // tree behind an Equatable key so this tool cell's body churn
                // during `gh`/shell streaming doesn't rebuild + re-diff the menu
                // subtree every frame (part of the deep ContextMenuModifier
                // recursion in incident 98E8805F). `toolDetailsClipboard` is read
                // lazily at TAP time, so the key only tracks structure: the tool
                // (blockId), whether the Re-run branch is shown (isProcessing),
                // and whether the memory-Undo branch is shown. All three are
                // cheap reads — the expensive payloads (clipboard dump, written
                // memory text) are built at tap time, never in the key.
                EquatableMenuGate(key: ToolMenuKey(
                    blockId: block.id,
                    isProcessing: vm.isProcessing,
                    canRevokeMemoryWrite: isRevocableMemoryWrite,
                    canSearchInChat: searchHighlights?.openSearch != nil
                )) {
                    // [T-ios-tool-bubble-longpress-menu]
                    Button {
                        UIPasteboard.general.string = toolDetailsClipboard
                    } label: {
                        PsycheLabel(AppLocalized("Copy Tool Details"), icon: .copy)
                    }
                    // [T-in-chat-search] Read at tap time, like the clipboard dump.
                    if let open = searchHighlights?.openSearch {
                        Button {
                            open(nil)
                        } label: {
                            PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                        }
                    }
                    // [T-ios-retry-hide-when-processing] Only expose the
                    // destructive Re-run action when the agent loop is idle.
                    // Re-running mid-stream would tear down an in-flight turn
                    // and confuse downstream state — hide both the divider and
                    // the button as a group so the menu doesn't leave a
                    // trailing separator with nothing under it.
                    if !vm.isProcessing {
                        Divider()
                        Button(role: .destructive) {
                            // Re-run the whole assistant turn that owns this
                            // tool_use. Routed via notification so we don't have
                            // to thread a vm closure through the 4-layer cell
                            // hosting chain — AIChatView's RerunFromToolBlockListener
                            // maps blockId → owning assistant msg → preceding user
                            // msg → vm.retryFromMessage.
                            NotificationCenter.default.post(
                                name: .rerunFromToolBlock,
                                object: nil,
                                userInfo: ["blockId": block.id]
                            )
                        } label: {
                            PsycheLabel(AppLocalized("Re-run From Here"), icon: .refresh)
                        }
                    }
                    // [T-ios-memory-write-revoke] Undo the daily-log entry this
                    // memory_write produced, without a detour through
                    // Memories in Session → detail sheet. Only appears for a
                    // memory_write that carries input args.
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
            // [T-tool-bg-suspended-hint] Yellow ⓘ just outside the capsule's
            // trailing edge when this tool was likely suspended by the OS in the
            // background. Tapping shows an alert offering to enable enhanced
            // background (deep-links to Settings → Permissions → Background).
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
                // Deep-link to Settings → Permissions → Background, nudging the
                // recommended rows ON — they highlight only while still OFF
                // (= psyche://settings/background?focus=…:true,…:true). Location
                // Tracking is included too: it is the background heartbeat that
                // keeps the Live Activity refreshing.
                DeepLinkCoordinator.shared.setFocus(
                    rawQueryValue: BackgroundInterruptionTracker.enableFocusQuery)
                DeepLinkCoordinator.shared.pendingSettingsTarget = .background
            }
            Button(AppLocalized("Maybe Later"), role: .cancel) {}
        } message: {
            Text(bgHintRanSlowly
                 // Deliberately mechanism-free (no audio / continued-task
                 // wording): App Review reads this text.
                 ? AppLocalized("This tool ran slowly in the background. Turning on Enhanced Background helps background tasks run faster.")
                 : AppLocalized("This tool may have been paused by the system while running in the background. Enable enhanced background execution to improve background task reliability."))
        }
        // [T-ios-memory-write-revoke] Mirrors the Revoke Memory confirmation in
        // SessionMemoryView: confirm, then report the outcome in place — the
        // user stays in the transcript, no navigation. The bubble itself is
        // left alone; only the underlying daily-log file changed.
        .alert(
            AppLocalized("Revoke Memory"),
            isPresented: $showRevokeMemoryAlert
        ) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Revoke"), role: .destructive) {
                // The menu item is gated on the cheap enum+args check, so the
                // `content` parse can still come back empty here (malformed or
                // still-streaming args). Report that rather than failing silently.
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
    /// `isControlOnly`, not `controlSummary`: same answer, and this is read on
    /// every body pass of every tool capsule — no point building a localized
    /// label only to compare it against nil.
    private var isSubAgentControl: Bool { HelperBlockInfo.isControlOnly(block) }

    /// Formatted execution duration (e.g. "1.2s", "45s", "2m 10s").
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

/// [T-fold-consecutive-tools] The one line that stands in for a folded run of
/// tool calls: "› Ran 5 tools", then a red "1 failed" / grey "1 cancelled"
/// when any member ended that way. Deliberately light — no fill, border or
/// icons — so it reads as a quiet summary between two replies rather than
/// another capsule. Type breakdown and durations live on the member capsules,
/// visible once the row is expanded.
///
/// Tapping posts `.toolGroupToggled` (object: `firstBlockId`) instead of
/// calling back into the list: the list owns the expanded state and the
/// height invalidation, the same split the thinking block uses.
struct ToolGroupRowView: View {
    let firstBlockId: UUID
    let toolCount: Int
    let failedCount: Int
    let cancelledCount: Int
    /// [T-fold-tool-duration] Summed execution time of the folded calls.
    var duration: TimeInterval? = nil
    let isExpanded: Bool

    /// Fixed so the list can estimate the row exactly (see
    /// `estimateItemHeight`), with no first-measure correction.
    static let rowHeight: CGFloat = 28

    private var title: String { AppLocalized("Ran \(toolCount) tools") }
    private var failedText: String { AppLocalized("\(failedCount) failed") }
    private var cancelledText: String { AppLocalized("\(cancelledCount) cancelled") }
    private var durationText: String? { duration.map(Self.durationText) }

    /// The tool capsule's own duration format ("0.4s", "45s", "2m 10s"), so
    /// the total reads like the per-call times it adds up.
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
                PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.badge)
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
    static let answerCardToggled = Notification.Name("answerCardToggled")
    /// [T-fold-consecutive-tools] Posted by `ToolGroupRowView` on tap.
    /// `object` is the group's first folded block id (UUID); the message list
    /// flips that group's expanded state and re-lays it out.
    static let toolGroupToggled = Notification.Name("toolGroupToggled")
    /// Posted when a long-press selection menu's "Add to Chat Input" action
    /// fires. userInfo["text"] is the selected text to append. The active
    /// chat's AIChatView listens and forwards to `vm.appendToInputText`.
    static let chatInputAppendRequested = Notification.Name("chatInputAppendRequested")
    /// Posted when an inline media attachment (image / video thumbnail /
    /// audio waveform) finishes async loading and its intrinsic content
    /// size changes. The collection view listens and invalidates self-sizing
    /// caches so cells re-measure. notification.object is the source URL
    /// string (for logging only — handler invalidates all visible cells).
    /// [T-attachment-size-invalidate 2026-05-21]
    static let psycheAttachmentSizeChanged = Notification.Name("psycheAttachmentSizeChanged")
    /// Posted from a tool capsule's long-press menu "Re-run from here".
    /// userInfo["blockId"] is the AssistantBlock.id (UUID) of the tapped
    /// tool_use. The active AIChatView listens, maps the block to its
    /// owning assistant message, finds the preceding user message, and
    /// re-runs the agent loop from there. [T-ios-tool-bubble-longpress-menu]
    static let rerunFromToolBlock = Notification.Name("rerunFromToolBlock")
}

/// Listens for `.rerunFromToolBlock` and drives the re-run. Extracted into
/// its own ViewModifier (like ChatInputAppendListener) to keep AIChatView's
/// body within the Swift type-checker budget. [T-ios-tool-bubble-longpress-menu]
///
/// "Re-run from here" semantics (block boundary —
/// T-ios-rerun-from-tool-block-position): re-run from the exact point this
/// tool_use was about to be issued. retryFromToolBlock keeps the blocks
/// BEFORE the target tool_use within its assistant turn, drops the target
/// block + later blocks in that turn + all later messages (rewriting the
/// trimmed assistant row in the DB), then re-runs the agent loop. If the
/// target is the first block with nothing preceding it, that path degrades
/// to a preceding-user-message truncation automatically.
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
/// Extracted out of AIChatView.body because that body sits at the Swift
/// type-checker's expression budget and inlining another `.onReceive` block
/// trips the "compiler unable to type-check this expression in reasonable
/// time" diagnostic.
/// Listens for `.dismissAllImmersivePresentations` and calls the host
/// view's clear method. Extracted into its own modifier so AIChatView's
/// body type stays demangleable — adding the onReceive directly to body
/// trips the Swift type-checker timeout (same class of issue as the
/// 2026-04-17 inputBar / 2026-05-24 attachmentMenu blow-ups).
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
            // Focus the composer + pop the keyboard so the user can
            // immediately continue typing after a long-press → Add to Chat
            // Input. Independent of the post-reply auto-pop Settings
            // toggle (#354 / eb6d8164) — that gate is for *passive*
            // moments (reply finished, scroll, etc.); this is a direct
            // user gesture and should always focus. (T-add-to-input-focus)
            //
            // Async hop so the inputText `didSet` settles into the
            // composer's TextField before the focus binding flips —
            // without it the keyboard occasionally pops first and the
            // text appears mid-animation.
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
    }
}

// MARK: - Typing Indicator

struct TypingIndicator: View {
    var botID: String? = nil
    @ObservedObject var work: BotWorkMotion = .resting
    var showsAvatar = true

    var body: some View {
        let activity: BloubActivity = work.phase == .idle ? .thinking : work.phase
        HStack(spacing: 8) {
            if showsAvatar {
                BloubAvatar(name: "", size: BotBubbleMetrics.avatarSize, botID: botID,
                            activity: activity, live: true)
            }
            BotActivityLabel(activity: activity)
        }
        .padding(.leading, showsAvatar ? 0 : BotBubbleMetrics.avatarColumn)
        .accessibilityElement(children: .combine)
    }
}

struct BotActivityLabel: View {
    let activity: BloubActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let status = activity.replyStatus
        Text(verbatim: status)
            .font(.footnote)
            .foregroundStyle(PsycheColors.textPrimary.opacity(contrast == .increased ? 0.78 : 0.5))
            .lineLimit(1)
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: status)
    }
}

private extension BloubActivity {
    var replyStatus: String {
        switch self {
        case .idle, .thinking: AppLocalized("Thinking…")
        case .orbit: AppLocalized("Calling tools…")
        case .hexagon: AppLocalized("Working with files")
        case .wide: AppLocalized("Analyzing media")
        case .comet: AppLocalized("Delegating task…")
        case .swirl: AppLocalized("Organizing memory…")
        case .egg: AppLocalized("Loading conversation")
        case .notify: AppLocalized("Waiting for your reply")
        case .sleep: AppLocalized("Waiting to run")
        case .play: AppLocalized("Replying")
        case .burst: AppLocalized("Reply complete")
        case .wink: AppLocalized("Reading finished")
        case .alert: AppLocalized("Task failed")
        case .exclaim: AppLocalized("Interrupted")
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
