//
//  QuotaPickerHints.swift
//  Psyche
//

import SwiftUI

extension VerticalAlignment {
    private enum QuotaCapCenter: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    /// Label side: `.alignmentGuide(.quotaCapCenter) { $0.quotaCapCenter }`.
    static let quotaCapCenter = VerticalAlignment(QuotaCapCenter.self)
}

extension ViewDimensions {
    /// Middle of the capital letters of a single-line text: baseline minus half the cap height.
    var quotaCapCenter: CGFloat { self[.firstTextBaseline] * 0.63 }
}

/// After the provider name in a picker section header.
struct QuotaSectionHeaderBadge: View {
    let instanceId: String
    var onTap: (() -> Void)? = nil
    @ObservedObject private var quota = QuotaStore.shared

    var body: some View {
        Group {
            if let head = quota.headline(instanceId: instanceId),
               let text = QuotaPickerHintRules.headerText(pool: head.pool, status: head.status) {
                let tone = QuotaToneRules.pillTone(head.status)
                let level = quota.subjectLevel(instanceId: instanceId)
                Button {
                    onTap?()
                } label: {
                    HStack(spacing: 3) {
                        Text(text)
                            .lineLimit(1)
                        if onTap != nil {
                            PsycheIconView(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(QuotaTagStyle.foreground(level, normal: tone.color))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(QuotaTagStyle.background(level), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(onTap == nil)
                .fixedSize()
                // [T-quota-pill-align] Centred on the name's frame, a capsule
                // with 1 pt of padding rides ~2 pt high (the frame reserves
                // descender space below the capitals). Shift it down 2 pt: its
                // top then sits level with the name's capitals (rendered at
                // @3x: top 0 px from the cap top). Drawing offset only — the
                // header's layout is unchanged.
                .offset(y: 2)
                .textCase(nil)
                .accessibilityLabel(Text(String(format: String(localized: "Account quota: %@"), text)))
                .accessibilityHint(Text("Shows quota details"))
            }
        }
        .quotaWatch(instanceId: instanceId, reason: "pickerAppeared")
    }
}

/// After the model name on a Model Group member row (picker group rows, Model Group settings page): the
/// model's own quota if it has one, else its account's, as "10% ›" (remaining) or "$1.12 ›".
struct ModelQuotaMemberPill: View {
    let instanceId: String
    let modelId: String
    let onTap: () -> Void
    @ObservedObject private var quota = QuotaStore.shared

    var body: some View {
        let view = quota.modelView(instanceId: instanceId, modelId: modelId)
        Group {
            if let pill = QuotaPickerHintRules.memberPill(view, pools: quota.pools) {
                Button(action: onTap) {
                    HStack(spacing: 2) {
                        if pill.isManual {
                            PsycheIconView(.handPointUpLeftFilled, size: 7)
                                .accessibilityHidden(true)
                        }
                        Text(pill.text)
                            .lineLimit(1)
                        PsycheIconView(systemName: "chevron.right")
                            .font(.system(size: 6, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(QuotaTagStyle.foreground(pill.level, normal: pill.tone.color))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(QuotaTagStyle.background(pill.level), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel(Text(Self.spoken(pill)))
                .accessibilityHint(Text("Shows quota details"))
            }
        }
        .quotaWatch(instanceId: instanceId, reason: "groupMemberAppeared")
    }

    static func spoken(_ p: QuotaPickerHintRules.MemberPill) -> String {
        var value = p.text
        switch p.level {
        case .normal: break
        case .low: value += String(localized: ", quota low")
        case .depleted: value += ", " + String(localized: "Quota used up")
        }
        if p.isManual { return String(format: String(localized: "Manually mapped quota for this model: %@"), value) }
        if p.isModelSpecific { return String(format: String(localized: "This model's own quota: %@"), value) }
        return String(format: String(localized: "Account quota: %@"), value)
    }
}

/// At the start of a model row's second line (provider sections only).
struct ModelQuotaHintView: View {
    let instanceId: String
    let modelId: String
    @ObservedObject private var quota = QuotaStore.shared

    var body: some View {
        if let hint = QuotaPickerHintRules.modelRow(quota.modelView(instanceId: instanceId, modelId: modelId)) {
            content(hint)
        }
    }

    @ViewBuilder
    private func content(_ hint: QuotaPickerHintRules.Hint) -> some View {
        switch hint {
        case .modelSpecific(let status, let detail, let isManual):
            HStack(spacing: 2) {
                PsycheIconView(systemName: QuotaHintStyle.icon(status), size: 9)
                    .accessibilityHidden(true)
                Text(detail ?? QuotaHintStyle.word(status))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                if isManual {
                    Text("(manual)", comment: "Picker quota hint: the pool comes from the user's manual mapping")
                        .font(.system(size: 9))
                }
            }
            .foregroundStyle(QuotaHintStyle.color(status))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(Self.spoken(detail ?? QuotaHintStyle.word(status), isManual: isManual)))
        }
    }
}

extension ModelQuotaHintView {
    static func spoken(_ value: String, isManual: Bool) -> String {
        isManual
            ? String(format: String(localized: "Manually mapped quota for this model: %@"), value)
            : String(format: String(localized: "This model's own quota: %@"), value)
    }
}

/// Picker quota tags: gray normally, a yellow tag when under 10% / $1 is left, a red tag at 0 or below
/// (QuotaLevelRules).
enum QuotaTagStyle {
    static func background(_ level: QuotaLevel) -> Color {
        switch level {
        case .normal: return Color(UIColor.tertiarySystemFill)
        case .low: return .yellow
        case .depleted: return .red
        }
    }

    static func foreground(_ level: QuotaLevel, normal: Color) -> Color {
        switch level {
        case .normal: return normal
        case .low: return .black
        case .depleted: return .white
        }
    }
}

enum QuotaHintStyle {
    /// Same mapping as every other quota surface (QuotaToneRules); hints only ever show warnings, so this
    /// is orange or red in practice.
    static func color(_ s: QuotaStatus) -> Color {
        QuotaToneRules.tone(status: s, freshness: .fresh, reliablePercent: false).color
    }

    static func icon(_ s: QuotaStatus) -> String {
        s == .rateLimited ? "timer" : "exclamationmark.circle.fill"
    }

    static func word(_ s: QuotaStatus) -> String {
        switch s {
        case .exhausted: return String(localized: "Quota used up")
        case .rateLimited: return String(localized: "Rate limited")
        case .low: return String(localized: "Quota low")
        case .available, .unknown: return ""
        }
    }
}

// MARK: - Attention  [T-quota-attention-refresh]

/// Marks an instance as WATCHED for as long as this view is on screen (and keyed by the id, so a
/// changed id re-targets).
struct QuotaWatchModifier: ViewModifier {
    let instanceId: String?
    let reason: String

    func body(content: Content) -> some View {
        content.task(id: instanceId) {
            guard let instanceId else { return }
            let quota = QuotaStore.shared
            quota.beginWatching(instanceId: instanceId, reason: reason)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            }
            quota.endWatching(instanceId: instanceId)
        }
    }
}

extension View {
    func quotaWatch(instanceId: String?, reason: String) -> some View {
        modifier(QuotaWatchModifier(instanceId: instanceId, reason: reason))
    }
}

// MARK: - Chat nav bar status dot  [T-quota-low-dot]

/// The dot before the model name in the chat's nav bar.
struct ModelQuotaStatusDot: View {
    let isAuthed: Bool
    let instanceId: String?
    let modelId: String?
    @ObservedObject private var quota = QuotaStore.shared

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .quotaWatch(instanceId: instanceId, reason: "chatNavBar")
    }

    private var color: Color {
        guard isAuthed else { return .orange }
        return Self.isLow(instanceId: instanceId, modelId: modelId, quota: quota) ? .yellow : .green
    }

    @MainActor
    static func isLow(instanceId: String?, modelId: String?, quota: QuotaStore? = nil) -> Bool {
        let quota = quota ?? .shared
        guard let instanceId, let modelId else { return false }
        return QuotaLowRules.isLow(quota.modelView(instanceId: instanceId, modelId: modelId), pools: quota.pools)
    }
}
