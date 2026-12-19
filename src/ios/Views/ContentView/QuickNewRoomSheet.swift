//
//  QuickNewRoomSheet.swift
//  PsycheApp (split from HomeBotListView.swift)
//

import SwiftUI

// MARK: - Quick Room Creation Sheet

struct QuickNewRoomSheet: View {
    let onCreated: (BotRoom) -> Void

    @Environment(\.dismiss) private var dismiss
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
            Form {
                Section("Room Details") {
                    TextField("Room name", text: $name)
                    TextField("Topic (optional)", text: $topic)
                }

                Section {
                    ForEach(eligibleBots) { bot in
                        let isSelected = selectedBotIds.contains(bot.id)
                        Button {
                            if isSelected {
                                selectedBotIds.remove(bot.id)
                            } else {
                                selectedBotIds.insert(bot.id)
                            }
                        } label: {
                            HStack(spacing: PsycheSpacing.smPlus) {
                                SoulIconView(icon: bot.displayIcon, size: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: bot.name)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                    if !bot.roleSummary.isEmpty {
                                        Text(verbatim: bot.roleSummary)
                                            .font(.caption)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                PsycheIconView(isSelected ? .checkCircleFilled : .circle, size: 20)
                                    .foregroundStyle(isSelected ? PsycheColors.themeGold : PsycheColors.textTertiary)
                                    .psycheGoldOutline(isSelected)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Members")
                } footer: {
                    if hasPrivateBots {
                        Text("Private Bots are excluded because they remain isolated from group rooms.")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .font(.footnote)
                    }
                }
            }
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
