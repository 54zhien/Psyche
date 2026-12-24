
import SwiftUI

struct RoomMemberModelsSheet: View {
    let roomId: String

    @ObservedObject private var roomStore = BotRoomStore.shared
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var store = ProviderConfigStore.shared

    init(roomId: String) {
        self.roomId = roomId
    }

    private struct MemberRowModel: Identifiable {
        let id: String
        let bot: BotProfile
        let modelName: String
        let providerLabel: String?
        let hasModel: Bool
    }

    private var room: BotRoom? {
        roomStore.room(id: roomId)
    }

    private var members: [BotProfile] {
        guard let room else { return [] }
        // Private Bots are hidden from rooms (same roster filter as
        // `BotRoomChatView.memberBots`), so they never run in a room turn.
        return room.memberBotIds.compactMap { id in
            guard let bot = botStore.bot(id: id), !bot.isPrivate else { return nil }
            return bot
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if room == nil {
                messageState(
                    icon: .cpu,
                    title: AppLocalized("Room not found")
                )
            } else if members.isEmpty {
                messageState(
                    icon: .cpu,
                    title: AppLocalized("No members in this room yet.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                        ForEach(members.map { rowModel(for: $0) }) { row in
                            memberRow(row)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.sm)
                    .padding(.bottom, PsycheSpacing.lg)
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                Text("Member Models")
                    .font(PsycheTypography.titleLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: PsycheSpacing.sm)
                readOnlyBadge
            }
            Text("Each member uses their own model. Group rooms don't have a shared model.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .padding(.top, PsycheSpacing.xs)
        .padding(.bottom, PsycheSpacing.md)
    }

    private var readOnlyBadge: some View {
        HStack(spacing: PsycheSpacing.xs) {
            PsycheIconView(systemName: "lock.fill", size: 10)
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)
            Text("Read-only")
                .font(PsycheTypography.labelSmall.weight(.semibold))
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, PsycheSpacing.sm)
        .padding(.vertical, PsycheSpacing.xs)
        .background {
            Capsule(style: .continuous)
                .fill(PsycheColors.bgUserBubble)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Read-only"))
    }

    // MARK: - Rows

    private func memberRow(_ row: MemberRowModel) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            BloubAvatar(name: row.bot.name, size: 30, botID: row.bot.id)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.bot.name)
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                Text(verbatim: row.modelName)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(row.hasModel ? PsycheColors.textSecondary : PsycheColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let provider = row.providerLabel, !provider.isEmpty {
                    Text(verbatim: provider)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .frame(minHeight: 50)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PsycheColors.bgUserBubble)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func messageState(icon: PsycheIcon, title: String) -> some View {
        VStack(spacing: PsycheSpacing.xsPlus) {
            PsycheIconView(icon, size: 22)
                .foregroundStyle(PsycheColors.iconTertiary)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xl)
        .padding(.vertical, PsycheSpacing.xl)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Resolution

    private func rowModel(for bot: BotProfile) -> MemberRowModel {
        switch store.chatModel(sessionId: nil, botModelId: bot.modelIdOverride) {
        case .success(let entry):
            return MemberRowModel(
                id: bot.id,
                bot: bot,
                modelName: entry.model.displayName,
                providerLabel: store.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider,
                hasModel: true
            )
        case .failure(let issue):
            return MemberRowModel(
                id: bot.id,
                bot: bot,
                modelName: issue.message,
                providerLabel: nil,
                hasModel: false
            )
        }
    }
}
