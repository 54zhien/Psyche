//
//  RoomMemberModelsSheet.swift
//  Psyche - read-only room member models sheet content
//
//  Group rooms have no shared model: every member Bot runs its own default
//  model (per-Bot override → its model group → Agent Loop default). This view
//  is the `sheetContent` for `ComposerPullUpSheetHost` in room chat: it lists
//  each member with the model that Bot currently resolves to, read-only, and
//  explains why nothing here is selectable.
//
//  Drop it into the reusable host as shown below (see `ComposerPullUpSheetHost`
//  docs for the composer anchor + reserved top height):
//
//  ```swift
//  ComposerPullUpSheetHost(
//      configuration: .roomMemberModels,
//      isHandleVisible: isRoomHandleVisible,
//      onPullBegan: { dismissKeyboard() }
//  ) {
//      roomComposerStack
//  } sheetContent: { _ in
//      RoomMemberModelsSheet(roomId: room.id)
//  }
//  ```
//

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
                    icon: .navModelGroups,
                    title: AppLocalized("Room not found")
                )
            } else if members.isEmpty {
                messageState(
                    icon: .navModelGroups,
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
            PsycheIconView(systemName: "lock.fill", size: 10, fallbackWeight: .semibold)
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
            SoulIconView(icon: row.bot.displayIcon, size: 30, botId: row.bot.id)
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
        let raw = botStore.resolvedDefaultModelId(for: bot)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw != "unknown" else {
            return MemberRowModel(
                id: bot.id,
                bot: bot,
                modelName: AppLocalized("No model selected"),
                providerLabel: nil,
                hasModel: false
            )
        }
        if let entry = resolvedEntry(for: bot, modelId: raw) {
            let provider = store.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
            return MemberRowModel(
                id: bot.id,
                bot: bot,
                modelName: entry.model.displayName,
                providerLabel: provider,
                hasModel: true
            )
        }
        return MemberRowModel(
            id: bot.id,
            bot: bot,
            modelName: modelDisplayName(from: raw),
            providerLabel: nil,
            hasModel: true
        )
    }

    /// Mirrors `BotStore.resolvedDefaultModelId(for:)`'s source order so the
    /// displayed entry matches the model id the Bot will actually use:
    /// explicit per-Bot override → its model group → Agent Loop pool.
    private func resolvedEntry(for bot: BotProfile, modelId: String) -> ModelEntry? {
        let override = bot.modelIdOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !override.isEmpty {
            if let exact = store.entry(for: override) { return exact }
            return bestEntry(matching: modelId, in: store.modelEntries)
        }
        if let groupId = bot.modelGroupId, let group = store.group(for: groupId) {
            // BotStore only takes the group path when a member is usable
            // (visible, enabled instance, has a credential); otherwise it falls
            // through to the Agent Loop pool. Mirror that gate so the displayed
            // provider is the one that actually serves the Bot.
            let usable = group.memberEntryIds.compactMap { store.entry(for: $0) }.filter { entry in
                guard !entry.isHidden, let instance = store.instance(for: entry.providerInstanceId) else {
                    return false
                }
                return instance.isEnabled && instance.hasAnyCredential
            }
            if let match = bestEntry(matching: modelId, in: usable) { return match }
        }
        // BotStore's final fallback is the first Agent Loop pool entry; prefer
        // that exact entry so the provider label matches what actually serves
        // the Bot instead of an arbitrary duplicate model id from another
        // provider.
        if let agentLoopDefault = store.resolvedAgentLoopEntries.first,
           agentLoopDefault.model.id == modelId || agentLoopDefault.baseModel.id == modelId {
            return agentLoopDefault
        }
        if let match = bestEntry(matching: modelId, in: store.modelEntries) { return match }
        return store.entry(for: modelId)
    }

    private func bestEntry(matching modelId: String, in entries: [ModelEntry]) -> ModelEntry? {
        let matches = entries.filter { $0.model.id == modelId || $0.baseModel.id == modelId }
        guard !matches.isEmpty else { return nil }
        if let usable = matches.first(where: { entry in
            guard !entry.isHidden,
                  let instance = store.instance(for: entry.providerInstanceId) else { return false }
            return instance.isEnabled && instance.hasAnyCredential
        }) {
            return usable
        }
        return matches.first(where: { !$0.isHidden }) ?? matches.first
    }
}
