import SwiftUI


extension Notification.Name {
    /// Posted by AgentCallbackCellView on tap. `userInfo["callback"]` is the parsed `AgentCallback`;
    /// `userInfo["sessionId"]` the parent session it belongs to, so only that conversation's host presents
    /// the sheet.
    static let openAgentCallback = Notification.Name("openAgentCallback")
}

struct AgentCallbackDetailTarget: Identifiable {
    let id = UUID()
    let callback: AgentCallback
    /// The callback re-expressed as an agent tool block so the tap opens the same ToolLiveSheet frame every
    /// other tool result uses (HelperDetailCard inside), instead of a bespoke list.
    let block: AssistantBlock
    /// The chat the card was tapped in.
    var hostSessionId: String?

    /// A scheduled fire opens its own task page (`ScheduledTaskDetailView`) instead of the agent sheet,
    /// which read the fire's `status="running"` as an interrupted agent run.
    var opensScheduledTaskPage: Bool { callback.kind == .scheduled }

    init(callback: AgentCallback, hostSessionId: String? = nil) {
        self.callback = callback
        self.block = callback.syntheticBlock()
        self.hostSessionId = hostSessionId
    }

    /// A real delegate_task block from the transcript (debug RPC path).
    init(block: AssistantBlock) {
        self.callback = AgentCallback(kind: .finished, jobId: "", childSessionId: block.helperChildSessionId,
                                      title: block.toolSummary ?? "", status: "done", tier: nil, elapsed: nil,
                                      tool: nil, activity: nil, turn: nil, summary: nil, body: "")
        self.block = block
    }
}

extension AgentCallback {
    /// Elapsed "1m02s" / "45s" → seconds.
    var elapsedSeconds: Int? {
        guard let e = elapsed else { return nil }
        if let m = e.range(of: "m") {
            let mins = Int(e[e.startIndex..<m.lowerBound]) ?? 0
            let secs = Int(e[m.upperBound...].replacingOccurrences(of: "s", with: "")) ?? 0
            return mins * 60 + secs
        }
        return Int(e.replacingOccurrences(of: "s", with: ""))
    }

    /// A delegate_task-shaped tool block carrying this callback's payload, in the JSON dialect
    /// HelperBlockInfo / HelperDetailCard already parse.
    func syntheticBlock() -> AssistantBlock {
        let finishedStatus: String = {
            guard status == "done" else { return status }
            return AIChatViewModel.resolvedStatus(
                "completed", result: body.trimmingCharacters(in: .whitespacesAndNewlines))
        }()
        var obj: [String: Any] = [
            "status": kind == .progress ? "running" : finishedStatus,
            "job_id": jobId,
            "callback_kind": kind.rawValue,
        ]
        if let childSessionId { obj["child_session_id"] = childSessionId }
        if let tier { obj["tier_used"] = tier }
        if let modelIdentity { obj.merge(modelIdentity.payload()) { _, new in new } }
        if let s = elapsedSeconds { obj["elapsed_s"] = s }
        if let summary, !summary.isEmpty { obj["summary"] = summary }
        if kind == .progress {
            obj["last_message"] = body
            if let tool, !tool.isEmpty { obj["tool"] = tool }
            var activity: [String] = []
            if let tool, !tool.isEmpty { activity.append(tool) }
            if let a = self.activity, !a.isEmpty { activity.append(a) }
            if let turn, turn > 0 { activity.append(AppLocalized("Turn") + " \(turn)") }
            obj["activity"] = activity.joined(separator: " · ")
        } else {
            obj["result"] = body
            obj["delivered_as"] = "new turn in this conversation"
        }
        let json = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let toolStatus: ToolBlockStatus = {
            if kind == .progress { return .running }
            switch finishedStatus {
            case "completed": return .success
            case "cancelled": return .cancelled
            default: return .failed(message: AgentCallback.localizedStatus(finishedStatus))
            }
        }()
        let block = AssistantBlock(kind: .delegateTool(title: title), content: json, toolStatus: toolStatus)
        block.toolSummary = title
        block.helperChildSessionId = childSessionId
        if let s = elapsedSeconds { block.toolDuration = TimeInterval(s) }
        return block
    }
}

struct AgentCallbackCellView: View {
    /// Fixed card height so CollectionViewMessageListV3 can precalc the row without a TextKit measurement
    /// (rowHeight = card + 2 × 4pt padding).
    static let cardHeight: CGFloat = 56
    static let rowHeight: CGFloat = cardHeight + 8

    /// The card's horizontal inset, applied by the CALLER so it lands OUTSIDE the message list's
    /// content-width cap.
    static let horizontalInset: CGFloat = 16

    let callback: AgentCallback
    let sessionId: String?

    private var accent: Color {
        if callback.kind == .scheduled { return .orange }
        switch callback.status {
        case "running": return HelperAccent.color
        case "done": return .green
        case "cancelled", "timeout": return .yellow
        default: return .red
        }
    }

    private var icon: String {
        switch callback.kind {
        case .progress: return "arrow.triangle.2.circlepath"
        case .scheduled: return "calendar.badge.clock"
        case .finished:
            switch callback.status {
            case "done": return "checkmark.circle.fill"
            case "cancelled": return "xmark.circle.fill"
            case "timeout": return "clock.badge.exclamationmark"
            default: return "exclamationmark.triangle.fill"
            }
        }
    }

    /// Whether this card's job is still a live timer worth offering to cancel.
    private var isCancellable: Bool {
        AgentJobRegistry.shared.isLiveScheduled(jobId: callback.jobId)
    }

    /// Parse the envelope's `next_fire_at`, ignoring a value already in the past - a card rendered from
    /// history would otherwise promise a firing that has since happened or been cancelled.
    private static let isoFormatter = ISO8601DateFormatter()

    static func nextFireDate(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty,
              let date = Self.isoFormatter.date(from: iso),
              date > Date() else { return nil }
        return date
    }

    /// This fire was the task's last: the envelope promises no next fire, or nothing was left after it.
    static func isLastFire(_ cb: AgentCallback) -> Bool {
        cb.nextFireAt?.isEmpty ?? true || cb.remaining == 0
    }

    /// "in 4 min" / "in 2 hr", localized by the system formatter.
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func relativeLabel(_ date: Date) -> String {
        let f = relativeFormatter
        f.locale = Locale.current
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// "<kind> · <title>".
    private var headline: String { ChatSearchDisplayText.callbackHeadline(callback).text }

    /// Set by the row that hosts this card.
    @Environment(\.chatSearchMessageId) private var searchMessageId

    private var subline: String {
        if callback.kind == .scheduled {
            var parts: [String] = []
            if let fire = callback.fireIndex, fire > 0 {
                parts.append(String(format: AppLocalized("Run %d"), fire))
            }
            if let remaining = callback.remaining {
                parts.append(String(format: AppLocalized("%d left"), remaining))
            }
            if let next = Self.nextFireDate(callback.nextFireAt) {
                parts.append(String(format: AppLocalized("Next %@"), Self.relativeLabel(next)))
            } else if Self.isLastFire(callback) {
                parts.append(AppLocalized("Task complete"))
            }
            if let t = callback.triggerLabel, !t.isEmpty { parts.append(t) }
            if parts.isEmpty {
                let firstLine = callback.body
                    .split(whereSeparator: \.isNewline)
                    .first.map(String.init) ?? ""
                if !firstLine.isEmpty { parts.append(firstLine) }
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = [AgentCallback.localizedStatus(callback.status)]
        if let e = callback.elapsed, !e.isEmpty { parts.append(e) }
        if callback.kind == .progress {
            if let t = callback.tool, !t.isEmpty { parts.append(t) }
            if let turn = callback.turn, turn > 0 { parts.append(AppLocalized("Turn") + " \(turn)") }
        } else if let s = callback.summary, !s.isEmpty {
            parts.append(s)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(accent.opacity(0.15))
                PsycheIconView(systemName: icon, size: 14, fallbackWeight: .semibold)
                    .foregroundStyle(accent)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                SearchHighlightText(headline,
                                    key: searchMessageId.map { ChatSearchUnitKey(messageId: $0, blockId: nil, field: .title) },
                                    searchOffset: ChatSearchDisplayText.callbackHeadline(callback).titleOffset)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ChatColors.primaryText)
                    .lineLimit(1)
                Text(subline)
                    .font(.system(size: 12))
                    .foregroundStyle(ChatColors.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            PsycheIconView(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ChatColors.tertiaryText)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.cardHeight)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.secondarySystemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(accent.opacity(0.25), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture {
            var info: [String: Any] = ["callback": callback]
            if let sessionId { info["sessionId"] = sessionId }
            NotificationCenter.default.post(name: .openAgentCallback, object: nil, userInfo: info)
        }
        .contextMenu {
            if callback.kind == .scheduled, isCancellable {
                Button(role: .destructive) {
                    AgentJobRegistry.shared.cancel(jobId: callback.jobId,
                                                   reason: "user cancelled via card",
                                                   silent: false)
                } label: {
                    PsycheLabel(AppLocalized("Cancel scheduled task"), systemName: "calendar.badge.minus")
                }
            }
            Button {
                UIPasteboard.general.string = callback.body
            } label: {
                PsycheLabel(callback.kind == .scheduled
                        ? AppLocalized("Copy prompt")
                        : AppLocalized("Copy result"),
                      systemName: "doc.on.doc")
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("agentCallback")
    }
}
