//
//  HomeInboxView.swift
//  Psyche - Home inbox: Bot approvals, pending replies, and model errors
//
//  Presented by the Home navigation stack. Reads live stores directly and refreshes
//  persisted turn errors from ChatStore while visible.
//

import SwiftUI

private struct HomeInboxContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

/// A system sheet supplies its own glass, drag handle, dimming and dismissal.
/// Measure the header and the intrinsic scroll content, never the viewport.
struct HomeInboxPresentation: View {
    let sessions: [ChatSession]
    let onOpen: (HomeInboxTarget) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 234

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Inbox")
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    PsycheIconView(.close, size: PsycheIconMetrics.action)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.top, 14)
            .background { heightReader }

            ScrollView {
                HomeInboxView(sessions: sessions, onOpen: onOpen)
                    .background { heightReader }
            }
        }
        .onPreferenceChange(HomeInboxContentHeightKey.self) { height in
            guard height > 0, abs(height - contentHeight) > 0.5 else { return }
            contentHeight = ceil(height)
        }
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("home.inbox.sheet")
    }

    private var heightReader: some View {
        GeometryReader { geometry in
            Color.clear.preference(key: HomeInboxContentHeightKey.self, value: geometry.size.height)
        }
    }
}

struct HomeInboxView: View {
    let sessions: [ChatSession]
    let onOpen: (HomeInboxTarget) -> Void

    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var userAskCenter = UserAskCenter.shared
    @State private var persistedErrors: [PersistedSessionError] = []

    private var items: [HomeInboxItem] {
        HomeInboxResolver.items(
            bots: botStore.bots,
            sessions: sessions,
            rooms: botRoomStore.rooms,
            pendingApprovals: approvalCenter.pending,
            pendingAsks: Array(userAskCenter.asks.values),
            persistedErrors: persistedErrors
        )
    }

    private var errorRefreshKey: String {
        let newest = sessions.map(\.updatedAt.timeIntervalSince1970).max() ?? 0
        return "\(sessions.count)|\(newest)"
    }

    var body: some View {
        let allItems = items
        VStack(alignment: .leading, spacing: 10) {
            if allItems.isEmpty {
                emptyState
            } else {
                ForEach(HomeInboxItemKind.allCases) { kind in
                    let section = allItems.filter { $0.kind == kind }
                    if !section.isEmpty {
                        sectionHeader(kind)
                        ForEach(section) { item in
                            inboxRow(item)
                            if item.id != section.last?.id {
                                Divider().padding(.leading, 46)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: errorRefreshKey) {
            await refreshPersistedErrors()
        }
    }

    @MainActor
    private func refreshPersistedErrors() async {
        let loaded = await ChatStore.shared.loadLatestSessionErrors()
        guard !Task.isCancelled else { return }
        persistedErrors = loaded
    }

    // MARK: - Sections

    private var emptyState: some View {
        VStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: "checkmark.circle", size: 32)
                .foregroundStyle(PsycheColors.iconPrimary)
                .accessibilityHidden(true)
            Text("You're All Caught Up")
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.center)
            Text("Bots that need a reply, approval, or hit an error will show up here.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    private func sectionHeader(_ kind: HomeInboxItemKind) -> some View {
        HStack(spacing: 6) {
            PsycheIconView(systemName: kind.iconName, size: PsycheIconMetrics.badge)
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            Text(kind.sectionTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Rows

    private func inboxRow(_ item: HomeInboxItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                open(item)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    PsycheIconView(systemName: item.kind.iconName, size: PsycheIconMetrics.action)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .frame(width: 34, height: 34)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: item.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if let timestamp = item.timestamp {
                                Text(timestamp, style: .relative)
                                    .font(PsycheTypography.labelSmall)
                                    .foregroundStyle(PsycheColors.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        if let code = item.codeDetail, !code.isEmpty {
                            Text(verbatim: code)
                                .font(PsycheTypography.code)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.leading)
                        }
                        if !item.detail.isEmpty {
                            Text(verbatim: item.detail)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(4)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    PsycheIconView(.chevronRight)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the Bot or group chat"))

            if let approvalId = item.approvalId {
                approvalButtons(approvalId: approvalId)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func approvalButtons(approvalId: String) -> some View {
        HStack(spacing: 10) {
            Button {
                approvalCenter.deny(id: approvalId)
            } label: {
                Text("Deny")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(Capsule().fill(PsycheColors.statusErrorBg))
            }
            .buttonStyle(PsychePressableButtonStyle())

            Button {
                approvalCenter.approve(id: approvalId)
            } label: {
                Text("Allow")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PsycheColors.glassButtonLabel)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Capsule().fill(HomeGold.accent))
            }
            .buttonStyle(PsychePressableButtonStyle())

            Spacer(minLength: 0)
        }
        .padding(.leading, 46)
    }

    // MARK: - Navigation

    private func open(_ item: HomeInboxItem) {
        if let id = item.questionID, let ask = userAskCenter.asks[id], ask.state == .pending {
            let roomID: String?
            if case .room(let room) = item.target { roomID = room } else { roomID = nil }
            PsycheQuestionFocus.shared.open(ask, roomID: roomID)
        }
        switch item.target {
        case .bot(let id), .room(let id), .session(let id):
            guard !id.isEmpty else { return }
            onOpen(item.target)
        }
    }
}

private extension HomeInboxItemKind {
    var sectionTitle: LocalizedStringKey {
        switch self {
        case .approval: return "Needs Permission"
        case .needsReply: return "Needs Reply"
        case .error: return "Errors"
        }
    }

    var iconName: String {
        switch self {
        case .approval: return "hand.raised.fill"
        case .needsReply: return "questionmark.bubble.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .approval: return PsycheColors.statusWarningText
        case .needsReply: return PsycheColors.textAccent
        case .error: return PsycheColors.statusErrorText
        }
    }
}
