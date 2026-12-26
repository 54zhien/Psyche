//
//  HomeInboxView.swift
//  Psyche - Home inbox: Bot approvals, pending replies, and model errors
//
//  Pushed from the Home bottom dock. Reads live stores directly and refreshes
//  persisted turn errors from ChatStore while visible.
//

import SwiftUI

struct HomeInboxView: View {
    @Environment(\.dismiss) private var dismiss
    let sessions: [ChatSession]
    let onOpenBot: (String) -> Void
    let onOpenRoom: (String) -> Void
    let onOpenSession: (String) -> Void

    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var userAskCenter = UserAskCenter.shared
    @State private var persistedErrors: [PersistedSessionError] = []
    @State private var refreshTick = 0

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
        return "\(refreshTick)|\(sessions.count)|\(newest)"
    }

    var body: some View {
        let allItems = items
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if allItems.isEmpty {
                    emptyState
                } else {
                    ForEach(HomeInboxItemKind.allCases) { kind in
                        let section = allItems.filter { $0.kind == kind }
                        if !section.isEmpty {
                            sectionHeader(kind)
                            ForEach(section) { item in
                                inboxRow(item)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardMarginH)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .background(ViewWillDisappearHook(action: {}))
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("Inbox")
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 68)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .center)
                .accessibilityAddTraits(.isHeader)
                .overlay(alignment: .leading) {
                    Button { dismiss() } label: {
                        PsycheIconView(.chevronLeft, size: PsycheIconMetrics.prominent)
                            .flipsForRightToLeftLayoutDirection(true)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                    .padding(.leading, 16)
                    .accessibilityLabel(Text("Back"))
                }
                .background { ChatHeaderFade(overlap: 48) }
        }
        .onAppear { refreshTick &+= 1 }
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
                .foregroundStyle(PsycheColors.textSecondary)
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
        .padding(.vertical, 56)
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
                    ZStack {
                        Circle().fill(item.kind.tint.opacity(0.14))
                        PsycheIconView(systemName: item.kind.iconName, size: PsycheIconMetrics.compact)
                            .foregroundStyle(item.kind.tint)
                    }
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            cardShape.fill(PsycheSettingsHairline.cardFill)
        }
        .overlay {
            cardShape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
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
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Capsule().fill(PsycheColors.interactivePrimaryBg))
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
        case .bot(let botId):
            guard !botId.isEmpty else { return }
            onOpenBot(botId)
        case .room(let roomId):
            guard !roomId.isEmpty else { return }
            onOpenRoom(roomId)
        case .session(let sessionId):
            guard !sessionId.isEmpty else { return }
            onOpenSession(sessionId)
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
