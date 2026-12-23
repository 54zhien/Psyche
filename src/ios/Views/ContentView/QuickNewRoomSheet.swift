//
//  QuickNewRoomSheet.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI

// MARK: - Quick Room Creation Sheet

struct QuickNewRoomSheet: View {
    let onCreated: (BotRoom) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared

    @State private var name = ""
    @State private var topic = ""
    @State private var selectedBotIds: Set<String> = []
    @State private var errorMessage: String?
    @State private var isCreating = false

    private var eligibleBots: [BotProfile] {
        botStore.bots.filter { !$0.isPrivate }
    }

    private var hasPrivateBots: Bool {
        botStore.bots.contains(where: \.isPrivate)
    }

    private var canCreate: Bool {
        BotRoomValidator.validateRoomName(name) != nil && !selectedBotIds.isEmpty && !isCreating
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PsycheSpacing.xxl) {
                    roomDetailsCard
                    memberSelectionCard

                    if hasPrivateBots {
                        Text("Private Bots are excluded because they remain isolated from group rooms.")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .padding(.horizontal, PsycheSpacing.sm)
                    }

                    if let errorMessage {
                        errorCard(errorMessage)
                    }
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.top, PsycheSpacing.md)
                .padding(.bottom, PsycheSpacing.xxxl)
            }
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("New Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await createRoom() }
                    }
                    .disabled(!canCreate)
                }
            }
            .onAppear {
                if selectedBotIds.isEmpty {
                    selectedBotIds = Set(eligibleBots.prefix(2).map(\.id))
                }
            }
        }
    }

    private var roomDetailsCard: some View {
        PsycheBotSetupCard("Room Details") {
            TextField("Room name", text: $name)
                .font(PsycheTypography.bodyLarge)
                .textInputAutocapitalization(.words)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)
                .accessibilityLabel(Text("Room name"))

            PsycheBotSetupDivider(leadingInset: PsycheSpacing.lg)

            TextField("Topic (optional)", text: $topic)
                .font(PsycheTypography.bodyLarge)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)
                .accessibilityLabel(Text("Topic (optional)"))
        }
    }

    private var memberSelectionCard: some View {
        PsycheBotSetupCard("Members") {
            if eligibleBots.isEmpty {
                Text("No members in this room yet.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .frame(minHeight: PsycheControlHeight.settingsRow, alignment: .leading)
            } else {
                ForEach(eligibleBots) { bot in
                    if bot.id != eligibleBots.first?.id {
                        PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl + PsycheSpacing.md)
                    }
                    memberRow(bot)
                }
            }
        }
    }

    private func memberRow(_ bot: BotProfile) -> some View {
        let isSelected = selectedBotIds.contains(bot.id)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                if isSelected {
                    selectedBotIds.remove(bot.id)
                } else {
                    selectedBotIds.insert(bot.id)
                }
            }
        } label: {
            HStack(spacing: PsycheSpacing.smPlus) {
                BloubAvatar(name: bot.name, size: 32, botID: bot.id)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: bot.name)
                        .font(PsycheTypography.bodyMedium.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    if !bot.roleSummary.isEmpty {
                        Text(verbatim: bot.roleSummary)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: PsycheSpacing.sm)
                PsycheIconView(isSelected ? .checkCircleFilled : .circle, size: 20)
                    .foregroundStyle(isSelected ? PsycheColors.textAccent : PsycheColors.iconTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .frame(minHeight: PsycheControlHeight.settingsRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(verbatim: bot.name))
        .accessibilityValue(Text(verbatim: bot.roleSummary))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func errorCard(_ message: String) -> some View {
        PsycheBotSetupCard {
            HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
                PsycheIconView(systemName: "exclamationmark.circle.fill", size: 18)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func createRoom() async {
        guard canCreate else { return }
        isCreating = true
        defer { isCreating = false }
        let orderedIds = eligibleBots.filter { selectedBotIds.contains($0.id) }.map(\.id)
        let result = await botRoomStore.createRoom(
            name: name,
            topic: topic,
            memberBotIds: orderedIds
        )
        switch result {
        case .success(let room):
            dismiss()
            onCreated(room)
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}
