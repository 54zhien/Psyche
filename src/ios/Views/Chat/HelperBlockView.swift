import SwiftUI


/// What a helper block's content currently says, in structured form.
struct HelperBlockInfo {
    enum Phase {
        case starting
        /// `tool` is the child's own tool currently executing (shell_execute, browser_use …), shown with its
        /// icon so the agent block reads like any other tool that is mid-flight.
        case running(tool: String?, activity: String, clock: String)
        case finished(status: String, tier: String?, model: String?, elapsedSeconds: Int?,
                      summary: String, escalation: Bool, background: Bool, childSessionId: String?)
    }
    let title: String
    let phase: Phase
    /// tier / resolved / effective model.
    let model: HelperModelIdentity?
    /// Sub agent display name, when the run used a custom one. nil for the built-in, so an ordinary
    /// delegation's block is unchanged.
    let agent: String?
    /// Short attribution for a failed run ("Rate limited"), when the error text could be classified. nil
    /// otherwise - the card then keeps the plain "Failed".
    let errorKind: String?
    /// The child's raw error text, for the detail sheet.
    let errorDetail: String?

    init(title: String, phase: Phase, model: HelperModelIdentity? = nil, agent: String? = nil,
         errorKind: String? = nil, errorDetail: String? = nil) {
        self.title = title; self.phase = phase; self.model = model; self.agent = agent
        self.errorKind = errorKind; self.errorDetail = errorDetail
    }

    /// What the status chip should read.
    var statusText: String {
        guard case .finished(let status, _, _, _, _, _, _, _) = phase else {
            return HelperBlockInfo.statusLabel("running")
        }
        if status == "failed", let kind = errorKind { return kind }
        return HelperBlockInfo.statusLabel(status)
    }

    /// The built-in's name is suppressed: showing "General Sub Agent" on every ordinary delegation would be
    /// noise, and the block already reads "Agent".
    static func customAgentName(_ raw: String?) -> String? {
        guard let n = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { return nil }
        return n == AppLocalized("General Sub Agent") ? nil : n
    }

    static func parse(_ block: AssistantBlock) -> HelperBlockInfo {
        let title: String = {
            if let s = block.toolSummary, !s.isEmpty { return s }
            if case .delegateTool(let t) = block.kind, !t.isEmpty { return t }
            return AppLocalized("Agent")
        }()
        let content = block.content.trimmingCharacters(in: .whitespacesAndNewlines)

        if let obj = AIChatViewModel.parseDelegateResult(content) {
            let model = block.helperModel ?? HelperModelIdentity(payload: obj)
            var status = (obj["status"] as? String) ?? "unknown"
            if status == "running" {
                if case .running = block.toolStatus {
                    let activity = (obj["activity"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? AppLocalized("running in background")
                    let tool = (obj["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    return HelperBlockInfo(title: title, phase: .running(tool: tool, activity: activity, clock: ""),
                                           model: model, agent: block.helperAgentName)
                }
                status = "interrupted"
            }
            if status == "queued", block.helperQueueLost, !isControlOnly(block) {
                status = "queue_lost"
            }
            let result = (obj["result"] as? String) ?? (obj["detail"] as? String) ?? ""
            let firstLine = result.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let summary = firstLine.count > 140 ? String(firstLine.prefix(140)) + "…" : firstLine
            return HelperBlockInfo(title: title, phase: .finished(
                status: status,
                tier: obj["tier_used"] as? String,
                model: obj["model_used"] as? String,
                elapsedSeconds: (obj["elapsed_s"] as? Int) ?? (obj["elapsed_s"] as? Double).map(Int.init),
                summary: summary,
                escalation: (obj["escalation_requested"] as? Bool) ?? false,
                background: obj["delivered_as"] != nil,
                childSessionId: obj["child_session_id"] as? String), model: model,
                agent: block.helperAgentName ?? (obj["agent"] as? String),
                errorKind: obj["error_kind"] as? String,
                errorDetail: obj["error_detail"] as? String)
        }

        if content.hasPrefix("◐") {
            var parts = content.components(separatedBy: " · ")
            if parts.count >= 2 { parts.removeFirst(2) }
            let clock = parts.last.flatMap { $0.contains(":") && $0.count <= 6 ? $0 : nil } ?? ""
            if !clock.isEmpty { parts.removeLast() }
            var tool: String? = nil
            if let first = parts.first, Self.looksLikeToolName(first) {
                tool = first
                parts.removeFirst()
            }
            let activity = parts.joined(separator: " · ")
            return HelperBlockInfo(title: title, phase: .running(tool: tool, activity: activity, clock: clock),
                                   model: block.helperModel, agent: block.helperAgentName)
        }
        return HelperBlockInfo(title: title, phase: .starting, model: block.helperModel,
                               agent: block.helperAgentName)
    }

    /// The tier chip text: the tier that ran, with the requested one in front when the resolver degraded it
    /// ("sub → primary").
    static func tierLabel(_ model: HelperModelIdentity?, fallback: String?) -> String? {
        guard let used = model?.tierUsed ?? fallback else { return nil }
        if let model, model.tierDegraded, let req = model.tierRequested { return "\(req) → \(used)" }
        return used
    }

    /// True for a `subagent_task` call that only INSPECTED or STEERED other runs - status, steer, cancel,
    /// resume.
    static func controlSummary(_ block: AssistantBlock) -> String? {
        guard isControlOnly(block) else { return nil }
        let obj = AIChatViewModel.parseDelegateResult(block.content)
        var action: String?
        if let raw = block.toolInputArgs,
           let d = raw.data(using: .utf8),
           let args = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            action = (args["action"] as? String)?.lowercased()
        }
        if action == nil, let obj {
            if obj["agents"] != nil { action = "status" }
            else if obj["child_session_ids"] != nil { action = "resume" }
            else if obj["job_id"] != nil { action = "steer" }
        }
        switch action {
        case "status":
            if let agents = obj?["agents"] as? [Any] {
                return String(format: AppLocalized("Checked %d sub agent(s)"), agents.count)
            }
            return AppLocalized("Checked sub agent status")
        case "resume":
            if let ids = obj?["child_session_ids"] as? [Any] {
                return String(format: AppLocalized("Resumed %d sub agent(s)"), ids.count)
            }
            return AppLocalized("Resumed a sub agent")
        case "steer":
            return AppLocalized("Sent a course correction")
        case "cancel":
            return AppLocalized("Stopped a sub agent")
        default:
            return AppLocalized("Sub agent control")
        }
    }

    /// What the parent SENT with a control call - the steer text, the ids it resumed - for the detail
    /// sheet.
    static func controlPayload(_ block: AssistantBlock) -> String? {
        guard isControlOnly(block), let raw = block.toolInputArgs,
              let d = raw.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return nil }
        if let m = (args["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !m.isEmpty {
            return m
        }
        if let ids = args["child_session_ids"] as? [String], !ids.isEmpty {
            return ids.map { String($0.prefix(8)) }.joined(separator: "\n")
        }
        if let cid = args["child_session_id"] as? String, !cid.isEmpty {
            return String(cid.prefix(8))
        }
        return nil
    }

    static func isControlOnly(_ block: AssistantBlock) -> Bool {
        guard case .delegateTool = block.kind else { return false }
        if let raw = block.toolInputArgs,
           let d = raw.data(using: .utf8),
           let args = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let action = (args["action"] as? String)?.lowercased() {
            return action != "delegate"
        }
        guard let obj = AIChatViewModel.parseDelegateResult(block.content) else { return false }
        if obj["child_session_id"] is String { return false }
        if obj["agents"] != nil { return true }
        if obj["child_session_ids"] != nil { return true }
        if let s = obj["status"] as? String, s == "queued", obj["job_id"] != nil { return true }
        if let r = obj["reason"] as? String,
           ["already_finished", "child_not_running"].contains(r) { return true }
        return false
    }

    static func looksLikeToolName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 32 && s.allSatisfy { $0.isLetter && $0.isLowercase || $0 == "_" || $0.isNumber }
    }

    var isRunning: Bool {
        switch phase {
        case .starting, .running: return true
        case .finished: return false
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "completed": return AppLocalized("Done")
        case "no_deliverable": return AppLocalized("No result")
        case "cancelled": return AppLocalized("Cancelled")
        case "timeout": return AppLocalized("Timed out")
        case "failed": return AppLocalized("Failed")
        case "rejected": return AppLocalized("Rejected")
        case "interrupted": return AppLocalized("Interrupted")
        case "queued": return AppLocalized("Queued")
        case "queue_lost": return AppLocalized("Never started")
        default: return AppLocalized("Status unknown")
        }
    }

    static func statusColor(_ status: String) -> Color {
        switch status {
        case "completed": return PsycheCategoryTint.green.color
        case "no_deliverable": return PsycheCategoryTint.orange.color
        case "cancelled", "timeout", "interrupted": return PsycheCategoryTint.orange.color
        case "queued": return HelperAccent.color
        case "queue_lost": return PsycheCategoryTint.orange.color
        case "failed": return PsycheCategoryTint.red.color
        default: return PsycheColors.textSecondary
        }
    }

    static func elapsedLabel(_ seconds: Int) -> String {
        seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
    }
}

/// Shared accent for every helper surface (capsule, sheet header, block).
enum HelperAccent {
    static let color = PsycheCategoryTint.purple.color
    /// Glyph with its own circular background - for places that draw the icon bare (detail header, tool
    /// sheet nav bar).
    static let icon = "person.2.circle.fill"
    /// Plain glyph for places that already sit it on a filled circle.
    static let glyph = "person.2.fill"

    /// A wire tool name made presentable: `shell_execute` -> "Shell execute", `browser-use` -> "Browser
    /// use".
    static func displayName(forTool name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ")
                         .replacingOccurrences(of: "-", with: " ")
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }

    /// SF Symbol for a child's tool name - the same vocabulary ToolLiveSheet.toolIcon uses for the parent's
    /// own blocks.
    static func symbol(forTool name: String) -> String {
        switch name {
        case "shell_execute": return "terminal"
        case "file_read", "read_file": return "doc.text"
        case "file_write", "write_file": return "doc.text.fill"
        case "file_edit", "edit_file": return "square.and.pencil"
        case "browser_use": return "globe"
        case "read_image": return "photo"
        case "memory": return "brain.head.profile"
        case SubAgentDefinition.toolName: return glyph
        case "web_search": return "magnifyingglass"
        default: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Inline block

struct HelperBlockView: View {
    @ObservedObject var block: AssistantBlock
    @Binding var detailBlock: AssistantBlock?

    /// Set the moment Resume is tapped so the button cannot be pressed twice while the restart is in
    /// flight.
    @State private var resuming = false

    private var info: HelperBlockInfo { HelperBlockInfo.parse(block) }

    /// Set by the list cell; lets the title and status line carry search highlights.
    @Environment(\.chatSearchMessageId) private var searchMessageId

    /// The run the app lost when it was killed - the only status that offers a Resume.
    private func isInterrupted(_ i: HelperBlockInfo) -> Bool {
        if case .finished(let status, _, _, _, _, _, _, _) = i.phase { return status == "interrupted" }
        return false
    }

    /// Restart this interrupted sub agent.
    private func resume() {
        let childId = block.helperChildSessionId
            ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
        guard let childId else { return }
        resuming = true
        Task { @MainActor in
            // The parent id comes from the CHILD SESSION ROW, not from the
            // environment: each cell is its own UIHostingConfiguration, a fresh
            // SwiftUI hierarchy that AIChatView's .environment does not reach
            // (see CollectionViewMessageListV3's note on that), so
            // @Environment(\.chatSessionId) would be nil here and the button
            // would silently do nothing.
            guard let child = await ChatStore.shared.getSession(childId),
                  let parentSid = child.parentSessionId,
                  await ChatStore.shared.sessionExists(id: parentSid) else {
                AppLogger(category: "HelperBlockView").warning("[agent] resume: no parent for child \(childId.prefix(8))")
                resuming = false
                return
            }
            let (parent, fresh) = ViewModelCache.shared.getOrCreate(for: parentSid)
            if fresh { await parent.loadSession() }
            let why = await parent.resumeInterruptedHelper(childSessionId: childId)
            if let why {
                AppLogger(category: "HelperBlockView").warning("[agent] resume refused — \(why)")
                resuming = false
            }
        }
    }

    /// The card's top-left chip: the generic label while the delegation starts up, the sub agent's own name
    /// once it is running.
    private func badgeLabel(_ info: HelperBlockInfo) -> String {
        guard let n = info.agent?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else {
            return AppLocalized("Agent")
        }
        return n == SubAgentDefinition.builtInName ? AppLocalized("General Sub Agent") : n
    }

    var body: some View {
        let info = self.info
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        HStack(alignment: .center, spacing: PsycheSpacing.md) {
            leadingIcon(info)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(badgeLabel(info))
                        .font(PsycheTypography.labelSmall.weight(.semibold))
                        .foregroundStyle(HelperAccent.color)
                        .lineLimit(1)
                    SearchHighlightText(info.title, blockId: block.id, field: .title, messageId: searchMessageId)
                        .font(PsycheTypography.sectionHeader.weight(.medium))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                }
                secondLine(info)
            }
            Spacer(minLength: 4)
            if info.isRunning, let childId = block.helperChildSessionId {
                Button {
                    let stopped = AgentJobRegistry.shared.stopSubAgentByUser(
                        childSessionId: childId, reason: "user stopped this sub agent")
                    if stopped == 0 { ViewModelCache.shared.get(for: childId)?.cancel() }
                } label: {
                    ZStack {
                        Circle().fill(Color.red).frame(width: 24, height: 24)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white).frame(width: 9, height: 9)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalized("Stop agent"))
            } else if isInterrupted(info) {
                Button { resume() } label: {
                    ZStack {
                        Circle().fill(PsycheColors.interactiveSecondaryBg)
                            .frame(width: 24, height: 24)
                        PsycheIconView(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(HelperAccent.color)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(resuming)
                .accessibilityLabel(AppLocalized("Resume sub agent"))
            }
            PsycheIconView(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PsycheColors.iconDisclosure)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, PsycheSpacing.md)
        .background(PsycheColors.bgPrimary, in: shape)
        .overlay {
            shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .onTapGesture { detailBlock = block }
        .accessibilityIdentifier("assistantDelegateBlock")
    }

    @ViewBuilder
    private func leadingIcon(_ info: HelperBlockInfo) -> some View {
        ZStack {
            let slot = RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
            slot.fill(PsycheColors.bgListIcon)
                .overlay { slot.strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px) }
                .frame(width: 34, height: 34)
            if info.isRunning {
                ReattachingSpinner(size: 15, lineWidth: 2, color: HelperAccent.color)
            } else if case .finished(let status, _, _, _, _, _, _, _) = info.phase {
                PsycheIconView(systemName: Self.finishedGlyph(status), size: 13, fallbackWeight: .bold)
                    .foregroundStyle(HelperBlockInfo.statusColor(status))
            } else {
                PsycheIconView(systemName: HelperAccent.glyph, size: 13).foregroundStyle(HelperAccent.color)
            }
        }
    }

    /// Glyph for a block that is no longer running: done, waiting, or wrong.
    private static func finishedGlyph(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark"
        case "no_deliverable": return "exclamationmark"
        case "queued": return "pause.fill"
        case "queue_lost": return "exclamationmark"
        default: return "exclamationmark"
        }
    }

    @ViewBuilder
    private func secondLine(_ info: HelperBlockInfo) -> some View {
        switch info.phase {
        case .starting:
            Text(AppLocalized("starting")).font(.system(size: 11)).foregroundStyle(ChatColors.secondaryText)
        case .running(let tool, let activity, let clock):
            HStack(spacing: 6) {
                if let tool {
                    HStack(spacing: 3) {
                        PsycheIconView(systemName: HelperAccent.symbol(forTool: tool), size: 10, fallbackWeight: .semibold)
                        Text(HelperAccent.displayName(forTool: tool)).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(HelperAccent.color)
                    .lineLimit(1)
                    .fixedSize()
                }
                Group {
                    if activity.isEmpty {
                        Text(AppLocalized("working…"))
                    } else {
                        SearchHighlightText(activity, blockId: block.id, field: .activity, messageId: searchMessageId)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(ChatColors.secondaryText).lineLimit(1)
                if !clock.isEmpty {
                    Text(clock).font(.system(size: 11, design: .monospaced)).foregroundStyle(ChatColors.tertiaryText)
                        .fixedSize()
                }
            }
        case .finished(let status, let tier, _, let elapsed, _, let escalation, let background, _):
            HStack(spacing: 6) {
                SearchHighlightText(info.statusText, blockId: block.id, field: .activity, messageId: searchMessageId)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HelperBlockInfo.statusColor(status))
                    .fixedSize()
                if let tier = HelperBlockInfo.tierLabel(info.model, fallback: tier) {
                    Text(tier)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(ChatColors.secondaryBg)
                        .clipShape(Capsule())
                        .fixedSize()
                }
                if let model = info.model, let line = model.compactLine() {
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(model.hasEffective ? ChatColors.secondaryText : ChatColors.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                }
                if let elapsed {
                    Text(HelperBlockInfo.elapsedLabel(elapsed))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(ChatColors.tertiaryText)
                        .fixedSize()
                }
                if escalation {
                    PsycheIconView(systemName: "arrow.up.circle").font(.system(size: 11)).foregroundStyle(.orange)
                }
                if background {
                    PsycheIconView(systemName: "arrow.turn.down.left", size: 10).foregroundStyle(ChatColors.tertiaryText)
                }
            }
        }
    }
}

// MARK: - Floating bar thumbnail (100×65)

struct HelperThumbnailView: View {
    @ObservedObject var block: AssistantBlock

    var body: some View {
        let info = HelperBlockInfo.parse(block)
        let modelLine: String? = {
            var parts: [String] = []
            if let t = HelperBlockInfo.tierLabel(info.model, fallback: { if case .finished(_, let tier, _, _, _, _, _, _) = info.phase { return tier }; return nil }()) {
                parts.append(t)
            }
            let tierLen = parts.first?.count ?? 0
            if let m = info.model?.thumbnailLine(max: tierLen > 8 ? 11 : 16) { parts.append(m) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                PsycheIconView(systemName: HelperAccent.glyph, size: 7, fallbackWeight: .bold)
                Text(AppLocalized("Agent")).font(.system(size: 6, weight: .bold))
            }
            .foregroundStyle(HelperAccent.color)
            Text(info.title).font(.system(size: 7, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(modelLine == nil ? 2 : 1)
            Spacer(minLength: 0)
            switch info.phase {
            case .starting:
                Text(AppLocalized("starting")).font(.system(size: 6)).foregroundStyle(.white.opacity(0.7))
            case .running(let tool, let activity, let clock):
                if let tool {
                    HStack(spacing: 2) {
                        PsycheIconView(systemName: HelperAccent.symbol(forTool: tool), size: 6, fallbackWeight: .bold)
                        Text(HelperAccent.displayName(forTool: tool)).font(.system(size: 6, weight: .semibold))
                    }
                    .foregroundStyle(HelperAccent.color)
                    .lineLimit(1)
                }
                Text([activity, clock].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 6)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            case .finished(let status, _, _, let elapsed, _, _, _, _):
                Text([info.statusText, elapsed.map(HelperBlockInfo.elapsedLabel) ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 6, weight: .semibold)).foregroundStyle(HelperBlockInfo.statusColor(status))
                    .lineLimit(1)
            }
            if let modelLine {
                HStack(spacing: 2) {
                    if info.model?.modelGroupUnavailable == true {
                        PsycheIconView(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 6, weight: .bold))
                            .foregroundStyle(.yellow.opacity(0.9))
                    }
                    Text(modelLine)
                        .font(.system(size: 6, design: .monospaced))
                        .foregroundStyle(info.model?.hasEffective == true ? .white.opacity(0.85) : .white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    info.model?.modelGroupUnavailable == true
                        ? "\(modelLine) — " + AppLocalized("Pinned group unavailable — ran on the conversation's model")
                        : modelLine
                )
            }
        }
        .padding(5)
        .frame(width: 100, height: 65, alignment: .topLeading)
        .background(Color(white: 0.12))
    }
}

// MARK: - Tool live sheet content

struct HelperDetailCard: View {
    @ObservedObject var block: AssistantBlock
    @State private var latestImagePath: String?
    /// What the child's session shows of the run; nil until that session has been read (and when there is
    /// none).
    @State private var digest: SubAgentRunDigest?
    @State private var clock = SubAgentRunClock()
    @State private var now = Date()

    private var childId: String? {
        block.helperChildSessionId
            ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
    }

    var body: some View {
        let info = HelperBlockInfo.parse(block)
        let result = Self.resultText(block)
        let taskArgs = SubAgentTaskArgs.parse(block.toolInputArgs)
        let budget = budgetMinutes(taskArgs)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerCard(info, args: taskArgs, budgetMinutes: budget)

                let remaining: TimeInterval? = {
                    guard info.isRunning, let budget, let started = clock.startedAt else { return nil }
                    return SubAgentTimeBudget.remaining(budgetMinutes: budget, startedAt: started, now: now)
                }()
                if let digest, !digest.isEmpty || remaining != nil {
                    SubAgentStatChips(digest: digest, remaining: remaining,
                                      budgetMinutes: info.isRunning ? budget : nil)
                        .padding(.horizontal, 2)
                }

                if let taskArgs {
                    SubAgentTaskCard(args: taskArgs)
                }

                if case .running(let tool, let activity, _) = info.phase, tool != nil || !activity.isEmpty {
                    AgentDetailCard(title: AppLocalized("Current tool"),
                                    icon: tool.map(HelperAccent.symbol(forTool:)) ?? "wrench.and.screwdriver") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let tool {
                                HStack(spacing: 6) {
                                    PsycheIconView(systemName: HelperAccent.symbol(forTool: tool), size: 13, fallbackWeight: .semibold)
                                    Text(HelperAccent.displayName(forTool: tool)).font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundStyle(HelperAccent.color)
                            }
                            if !activity.isEmpty {
                                Text(activity).font(.system(size: 13)).foregroundStyle(Color(UIColor.label))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                if let digest, digest.total > 0 {
                    SubAgentToolTimelineCard(digest: digest)
                }

                if let path = latestImagePath, let img = UIImage(contentsOfFile: path) {
                    AgentDetailCard(title: AppLocalized("Latest screenshot"), icon: "photo") {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(UIColor.separator).opacity(0.5), lineWidth: 0.5))
                    }
                }

                if let detail = info.errorDetail, !detail.isEmpty {
                    AgentDetailCard(title: AppLocalized("Error"),
                                    icon: "exclamationmark.octagon") {
                        Text(detail)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Color(UIColor.label))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if let payload = HelperBlockInfo.controlPayload(block) {
                    AgentDetailCard(title: AppLocalized("Sent to the sub agent"),
                                    icon: "arrow.up.message") {
                        SelectableMarkdownView(markdown: payload)
                    }
                }

                let isFinished: Bool = { if case .finished = info.phase { return true }; return false }()
                if !isFinished, (result ?? "").isEmpty, let latest = digest?.latestText {
                    AgentDetailCard(title: AppLocalized("Latest output"), icon: "text.bubble") {
                        SubAgentCollapsibleText(text: latest)
                    }
                }
                let resultTitle = isFinished ? AppLocalized("Result") : AppLocalized("Last message")
                let resultIcon: String = {
                    guard isFinished else { return "text.bubble" }
                    return (result ?? "").isEmpty ? "exclamationmark.triangle" : "checkmark.seal"
                }()
                if isFinished || !(result ?? "").isEmpty {
                    AgentDetailCard(title: resultTitle, icon: resultIcon) {
                        if let result, !result.isEmpty {
                            SelectableMarkdownView(markdown: result)
                        } else {
                            Text(AppLocalized("No deliverable was returned"))
                                .font(.system(size: 13))
                                .foregroundStyle(Color(UIColor.secondaryLabel))
                        }
                    }
                }

                if info.isRunning, let childId {
                    SubAgentActionsCard(childSessionId: childId, canSteer: clock.jobIsLive)
                }

            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: childId) {
            await loadChildFacts()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                if HelperBlockInfo.parse(block).isRunning { await loadChildFacts() }
            }
        }
        .onChange(of: info.isRunning) { running in
            if !running { Task { await loadChildFacts() } }
        }
    }

    /// The minutes the run was given: its own start record when the block holds one, else the delegation's
    /// argument clamped as the runner does.
    private func budgetMinutes(_ args: SubAgentTaskArgs?) -> Int? {
        let recorded: Int? = {
            guard let v = AIChatViewModel.parseDelegateResult(block.content)?["budget_minutes"] else { return nil }
            return (v as? Int) ?? (v as? Double).map { Int($0) }
        }()
        return SubAgentTimeBudget.minutes(recorded: recorded, requested: args?.maxMinutes, hasArgs: args != nil,
                                          defaultMinutes: AIChatViewModel.helperDefaultMinutes,
                                          maxMinutes: AIChatViewModel.helperMaxMinutes)
    }

    // MARK: Header card

    @ViewBuilder
    private func headerCard(_ info: HelperBlockInfo, args: SubAgentTaskArgs?, budgetMinutes: Int?) -> some View {
        let rows = metaRows(info, args: args, budgetMinutes: budgetMinutes)
        AgentDetailCard(title: info.title, icon: HelperAccent.icon, iconTint: HelperAccent.color,
                        trailing: { statusTrailing(info) },
                        bodyPadding: rows.isEmpty ? 0 : 12) {
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        HStack(alignment: .top, spacing: 8) {
                            Text(r.0).font(.system(size: 12)).foregroundStyle(Color(UIColor.secondaryLabel))
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .frame(width: 84, alignment: .leading)
                            Text(r.1).font(.system(size: 12, design: r.mono ? .monospaced : .default))
                                .foregroundStyle(Color(UIColor.label))
                                .textSelection(.enabled)
                            if let level = r.badge {
                                HStack(spacing: 2) {
                                    PsycheIconView(.thinking, size: 7)
                                        .opacity(level.isEnabled ? 1.0 : 0.4)
                                    Text(level.displayName)
                                        .font(.system(size: 8, weight: .medium))
                                }
                                .foregroundStyle(ChatColors.secondaryText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.10)))
                            }
                        }
                    }
                }
            }
        }
    }

    /// Status · tier · elapsed, right-aligned in the title bar.
    @ViewBuilder
    private func statusTrailing(_ info: HelperBlockInfo) -> some View {
        HStack(spacing: 6) {
            switch info.phase {
            case .starting:
                Text(AppLocalized("starting")).font(.system(size: 11, weight: .semibold)).foregroundStyle(HelperAccent.color)
            case .running(_, _, let clock):
                ReattachingSpinner(size: 11, lineWidth: 1.6, color: HelperAccent.color)
                Text(AppLocalized("running")).font(.system(size: 11, weight: .semibold)).foregroundStyle(HelperAccent.color)
                if !clock.isEmpty {
                    Text(clock).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(UIColor.tertiaryLabel))
                }
            case .finished(let status, let tier, _, let elapsed, _, _, _, _):
                Text(info.statusText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HelperBlockInfo.statusColor(status))
                if let tier = HelperBlockInfo.tierLabel(info.model, fallback: tier) {
                    Text(tier)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(HelperAccent.color.opacity(0.15))
                        .foregroundStyle(HelperAccent.color)
                        .clipShape(Capsule())
                }
                if let elapsed {
                    Text(HelperBlockInfo.elapsedLabel(elapsed))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(UIColor.tertiaryLabel))
                }
            }
        }
    }

    /// Secondary facts, one short line each: model, tools, turns, tokens, escalation, delivery.
    private func metaRows(_ info: HelperBlockInfo, args: SubAgentTaskArgs?,
                          budgetMinutes: Int?) -> [(String, String, mono: Bool, badge: ThinkingLevel?)] {
        var rows: [(String, String, mono: Bool, badge: ThinkingLevel?)] = []
        let payload = AIChatViewModel.parseDelegateResult(block.content)
        if let kind = payload?["callback_kind"] as? String {
            let label: String
            switch kind {
            case "progress": label = AppLocalized("Progress report")
            case "finished": label = AppLocalized("Final result")
            case "scheduled": label = AppLocalized("Scheduled run")
            default: label = kind
            }
            rows.append((AppLocalized("Interaction"), label, mono: false, badge: nil))
        }
        if let job = payload?["job_id"] as? String, !job.isEmpty {
            rows.append((AppLocalized("Job"), String(job.prefix(8)), mono: true, badge: nil))
        }
        let ranAt: ThinkingLevel? = (payload?["thinking_level"] as? String)
            .flatMap { ThinkingLevel.parse($0) }
            .flatMap { $0.isEnabled ? $0 : nil }
        rows.append(contentsOf: Self.modelRows(info, thinking: ranAt))
        if let started = clock.startedAt {
            rows.append((AppLocalized("Started"), Self.clockFormatter.string(from: started), mono: true, badge: nil))
        }
        if let finished = clock.finishedAt, !info.isRunning {
            rows.append((AppLocalized("Finished"), Self.clockFormatter.string(from: finished), mono: true, badge: nil))
        }
        if let budgetMinutes {
            rows.append((AppLocalized("Time budget"),
                         String(format: AppLocalized("%lld min"), budgetMinutes), mono: false, badge: nil))
        }
        var deliveryShown = false
        if case .finished(_, _, _, _, _, let escalation, let background, _) = info.phase {
            if escalation { rows.append((AppLocalized("Escalation"), AppLocalized("The agent asked for a stronger model"), mono: false, badge: nil)) }
            if background {
                rows.append((AppLocalized("Delivery"), AppLocalized("Result posted as a new message"), mono: false, badge: nil))
                deliveryShown = true
            }
        }
        if let args {
            if !deliveryShown {
                rows.append((AppLocalized("Delivery"),
                             args.wait == true ? AppLocalized("The conversation waits for the result")
                                               : AppLocalized("Result arrives as a new message"),
                             mono: false, badge: nil))
            }
            if let level = args.progressReport, level != "none" {
                rows.append((AppLocalized("Progress report"),
                             level == "frequent" ? AppLocalized("Frequent (every 15 s when something changed)")
                                                 : AppLocalized("Moderate (every 60 s)"),
                             mono: false, badge: nil))
            }
        }
        if let summary = Self.runSummary(block) {
            let chipsCoverIt = !(digest?.isEmpty ?? true)
            for part in summary.components(separatedBy: " · ") {
                let t = part.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("tools ") { if !chipsCoverIt { rows.append((AppLocalized("Tools"), String(t.dropFirst(6)), mono: true, badge: nil)) } }
                else if t.hasPrefix("turns ") { if !chipsCoverIt { rows.append((AppLocalized("Turns"), String(t.dropFirst(6)), mono: true, badge: nil)) } }
                else if t.hasPrefix("tokens ") { if !chipsCoverIt { rows.append((AppLocalized("Tokens"), String(t.dropFirst(7)), mono: true, badge: nil)) } }
                else if !t.isEmpty { rows.append((AppLocalized("Summary"), t, mono: false, badge: nil)) }
            }
        }
        return rows
    }

    /// The three identity facts, one row each, in full - this is the only surface with room to spell them
    /// out.
    static func modelRows(_ info: HelperBlockInfo,
                          thinking: ThinkingLevel? = nil) -> [(String, String, mono: Bool, badge: ThinkingLevel?)] {
        var rows: [(String, String, mono: Bool, badge: ThinkingLevel?)] = []
        guard let model = info.model else {
            if case .finished(_, let tier, let used, _, _, _, _, _) = info.phase {
                if let tier { rows.append((AppLocalized("Model tier"), tier, mono: true, badge: nil)) }
                if let used, !used.isEmpty { rows.append((AppLocalized("Model"), used, mono: false, badge: nil)) }
            }
            return rows
        }
        if let tier = HelperBlockInfo.tierLabel(model, fallback: nil) {
            rows.append((AppLocalized("Model tier"), tier, mono: true, badge: nil))
        }
        if let strategy = model.strategyLabel {
            rows.append((AppLocalized("Model strategy"), strategy, mono: false, badge: nil))
        }
        if let actual = model.actualModelLabel {
            rows.append((AppLocalized("Actual model"), actual, mono: false, badge: thinking))
        } else {
            rows.append((AppLocalized("Actual model"),
                         info.isRunning ? AppLocalized("Starting…") : AppLocalized("Not reported"),
                         mono: false, badge: thinking))
        }
        if model.entryFellBack, let to = model.effectiveLabel {
            rows.append((AppLocalized("Switched"),
                         String(format: AppLocalized("Fell back to %@"), to), mono: false, badge: nil))
        }
        if model.modelGroupUnavailable {
            rows.append((AppLocalized("Model group"),
                         AppLocalized("Pinned group unavailable — ran on the conversation's model"),
                         mono: false, badge: nil))
        }
        return rows
    }

    /// 24-hour clock time, locale-pinned (a bare "HH:mm:ss" still follows a 12-hour region setting).
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: Child session facts

    /// Everything the card reads from the child's session: the run digest (tool calls, turns, tokens,
    /// latest text), the run's clock, and its most recent browser / image snapshot.
    @MainActor
    private func loadChildFacts() async {
        now = Date()
        clock = SubAgentRunClock.read(childSessionId: childId, block: block)
        guard let childId else { latestImagePath = nil; digest = nil; return }
        let (vm, fresh) = ViewModelCache.shared.getOrCreate(for: childId, kind: .child)
        if fresh || vm.messages.isEmpty { await vm.loadSession() }
        let read = SubAgentRunDigest.make(child: vm)
        if read != digest { digest = read }
        for msg in vm.messages.reversed() where msg.role == .assistant {
            for b in msg.blocks.reversed() {
                if let path = b.imageFilePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                    latestImagePath = path
                    return
                }
            }
        }
        latestImagePath = nil
    }

    // MARK: Payload helpers

    /// The agent's final text (or, for a progress payload, its last message).
    static func resultText(_ block: AssistantBlock) -> String? {
        guard let obj = AIChatViewModel.parseDelegateResult(block.content) else {
            let c = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return c.hasPrefix("◐") ? nil : c
        }
        return (obj["result"] as? String) ?? (obj["last_message"] as? String) ?? (obj["detail"] as? String)
    }

    /// "Summary: …" run line with its label stripped, when the payload has one.
    static func runSummary(_ block: AssistantBlock) -> String? {
        guard let s = AIChatViewModel.parseDelegateResult(block.content)?["summary"] as? String,
              !s.isEmpty else { return nil }
        return s.hasPrefix("Summary: ") ? String(s.dropFirst(9)) : s
    }
}

/// The card container shared by the agent detail: title bar (icon + title + trailing) on its own
/// background, divider, body - same colours, radius and stroke as ToolLiveSheet.fileEditorContent.
struct AgentDetailCard<Trailing: View, Content: View>: View {
    let title: String
    let icon: String
    var iconTint: Color = Color(UIColor.secondaryLabel)
    var trailing: () -> Trailing
    var bodyPadding: CGFloat = 12
    @ViewBuilder var content: () -> Content

    init(title: String, icon: String, iconTint: Color = Color(UIColor.secondaryLabel),
         @ViewBuilder trailing: @escaping () -> Trailing,
         bodyPadding: CGFloat = 12,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon; self.iconTint = iconTint
        self.trailing = trailing; self.bodyPadding = bodyPadding; self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheIconView(systemName: icon, size: 13)
                    .foregroundStyle(iconTint)
                    .frame(width: PsycheSpacing.xxl, height: PsycheSpacing.xxl)
                    .background(PsycheColors.bgListIcon, in: RoundedRectangle(cornerRadius: PsycheRadius.md))
                    .accessibilityHidden(true)
                Text(title)
                    .font(PsycheTypography.sectionHeader.weight(.medium))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                trailing()
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.sm)
            .background(PsycheColors.bgSecondary)

            if bodyPadding > 0 {
                PsycheColors.borderLight.frame(height: PsycheSpacing.px)
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(bodyPadding)
            }
        }
        .background(PsycheColors.bgPrimary, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                .allowsHitTesting(false)
        }
    }
}

extension AgentDetailCard where Trailing == EmptyView {
    init(title: String, icon: String, iconTint: Color = Color(UIColor.secondaryLabel),
         bodyPadding: CGFloat = 12,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, icon: icon, iconTint: iconTint, trailing: { EmptyView() },
                  bodyPadding: bodyPadding, content: content)
    }
}

struct ReattachingSpinner: View {
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2
    var color: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                ring
            } else {
                TimelineView(.animation) { ctx in
                    let turn = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    ring.rotationEffect(.degrees(turn * 360))
                }
            }
        }
        .accessibilityLabel(AppLocalized("running"))
    }

    private var ring: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: size, height: size)
    }
}
