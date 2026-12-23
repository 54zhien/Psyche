//
//  BotApprovalCardView.swift
//  Psyche - per-Bot tool approval prompt (banner host + card)
//
//  `BotApprovalBannerHost` is mounted in the chat's bottom composer stack
//  (see AIChatView+MessagesArea.swift `chatMessagesWithBottomBar`), directly
//  above the input bar. It shows the first pending `BotApprovalCenter`
//  request belonging to the visible session, so the human can answer without
//  scrolling to the tool block or sending a message. The card itself only
//  reports the tap to the center; the waiting tool task resumes from
//  `BotApprovalCenter` and either executes or returns the denial to the model.
//
//  Kept in the AIChatView folder (file-system synchronized Xcode group) so no
//  pbxproj edit is needed to add it.
//

import SwiftUI

/// Always-visible banner slot for pending Bot tool approvals in one session.
/// Renders nothing when the session has no pending requests.
struct BotApprovalBannerHost: View {
    let sessionId: String?

    @ObservedObject private var center = BotApprovalCenter.shared
    @ObservedObject private var botStore = BotStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pendingRequests: [BotApprovalRequest] {
        guard let sid = sessionId, !sid.isEmpty else { return [] }
        return center.pendingApprovals(inSession: sid)
    }

    var body: some View {
        let requests = pendingRequests
        Group {
            if let request = requests.first {
                BotApprovalCardView(
                    request: request,
                    bot: botStore.bot(id: request.botId),
                    remaining: max(0, requests.count - 1),
                    onAllow: { center.approve(id: request.id) },
                    onDeny: { center.deny(id: request.id) }
                )
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.top, PsycheSpacing.xsPlus)
                .padding(.bottom, PsycheSpacing.sm)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: requests.map(\.id))
    }
}

/// Approval prompt card: Bot identity, the tool it wants to run, a readable
/// argument summary, and the Allow once / Deny actions.
struct BotApprovalCardView: View {
    let request: BotApprovalRequest
    let bot: BotProfile?
    /// How many more requests are queued for this session behind this one.
    let remaining: Int
    let onAllow: () -> Void
    let onDeny: () -> Void

    private var botDisplayName: String {
        let live = bot?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return live.isEmpty ? request.botName : live
    }

    private var summaryText: String {
        request.argumentSummary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            header
            toolRow
            if !summaryText.isEmpty {
                argumentBox
            }
            Text(AppLocalized("This step is paused until you decide. Allow runs this tool call once; Deny refuses it and tells the Bot."))
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            actionRow
        }
        .padding(PsycheSpacing.lg)
        .background(
            RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                .fill(PsycheColors.bgElevatedPrimary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                .stroke(PsycheColors.borderDefault, lineWidth: PsycheMetrics.AgentCard.borderWidth)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 16, x: 0, y: 6)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: PsycheSpacing.smPlus) {
            BloubAvatar(name: bot?.name ?? "", size: 32, botID: bot?.id, activity: .alert)
                .frame(width: 36, height: 36)
                .background(
                    PsycheColors.bgListIcon,
                    in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                        .stroke(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: PsycheSpacing.xs) {
                    PsycheIconView(systemName: "hand.raised.fill", size: 10, fallbackWeight: .semibold)
                        .foregroundStyle(PsycheColors.statusWarningText)
                    Text(AppLocalized("Permission needed"))
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.statusWarningText)
                }
                Text(verbatim: botDisplayName)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: PsycheSpacing.sm)

            if remaining > 0 {
                Text(verbatim: "+\(remaining)")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.xsPlus)
                    .padding(.vertical, PsycheSpacing.xxs)
                    .background(PsycheColors.bgTertiary, in: Capsule())
                    .accessibilityLabel(Text(AppLocalized("More pending approvals")))
            }
        }
    }

    // MARK: - Tool

    private var toolRow: some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(systemName: "wrench.and.screwdriver", size: 13, fallbackWeight: .medium)
                .foregroundStyle(PsycheColors.iconAccent)
            Text(verbatim: request.toolName)
                .font(PsycheTypography.code)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.vertical, PsycheSpacing.xsPlus)
        .background(
            PsycheColors.bgTertiary,
            in: RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
        )
    }

    // MARK: - Arguments

    private var argumentBox: some View {
        Text(verbatim: summaryText)
            .font(PsycheTypography.code)
            .foregroundStyle(PsycheColors.textSecondary)
            .lineLimit(3)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PsycheSpacing.smPlus)
            .padding(.vertical, PsycheSpacing.sm)
            .background(
                PsycheColors.bgCodeBlock,
                in: RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
            )
            .textSelection(.enabled)
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Button(role: .cancel) {
                onDeny()
            } label: {
                Text(AppLocalized("Deny"))
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: PsycheControlHeight.standard)
                    .background(
                        PsycheColors.interactiveSecondaryBg,
                        in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                    )
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text(AppLocalized("Deny tool call")))
            .accessibilityHint(Text(AppLocalized("Refuses this tool call and tells the Bot it was denied.")))

            Button {
                onAllow()
            } label: {
                Text(AppLocalized("Allow"))
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: PsycheControlHeight.standard)
                    .background(
                        PsycheColors.interactivePrimaryBg,
                        in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                    )
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text(AppLocalized("Allow tool call once")))
            .accessibilityHint(Text(AppLocalized("Runs this tool call once. It does not change always-allow settings.")))
        }
        .padding(.top, PsycheSpacing.xxs)
    }
}
