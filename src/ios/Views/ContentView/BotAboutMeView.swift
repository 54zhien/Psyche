//
//  BotAboutMeView.swift
//  Psyche - user-level About Me profile editor and learned facts
//

import SwiftUI

struct BotAboutMeView: View {
    let botName: String
    let isPrivate: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var learned: [BotAboutMeLearnedFact] = []
    @State private var loaded = false
    @State private var errorMessage: String?

    private var store: BotAboutMe {
        BotAboutMe(directoryURL: AIChatViewModel.botAboutMeDirectoryURL)
    }

    private var isOverLimit: Bool {
        text.count > BotAboutMe.maxCharsDefault
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsOutlinedListRows()
                }

                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 180)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .scrollContentBackground(.hidden)
                    Text("\(text.count) / \(BotAboutMe.maxCharsDefault) characters")
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(isOverLimit ? PsycheColors.statusErrorText : PsycheColors.textTertiary)
                } header: {
                    Text("About Me").settingsSectionHeading()
                } footer: {
                    if isPrivate {
                        Text("About Me is shared across your Bots. \(botName) is private, so it never reads it.")
                    } else {
                        Text("About Me is shared across your non-private Bots. \(botName) reads it in every conversation.")
                    }
                }
                .settingsOutlinedListRows()

                Section {
                    if learned.isEmpty {
                        Text("Nothing learned yet. As you chat, your Bots may record stable preferences here.")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(learned, id: \.id) { fact in
                            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                Text(verbatim: fact.text)
                                    .font(PsycheTypography.bodySmall)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(AppLocalized("Learned from \(fact.botName)"))
                                    .font(PsycheTypography.labelSmall)
                                    .foregroundStyle(PsycheColors.textTertiary)
                            }
                        }
                    }
                } header: {
                    Text("Learned facts").settingsSectionHeading()
                } footer: {
                    Text("Private Bots never read the About Me profile.").settingsSectionFooter()
                }
                .settingsOutlinedListRows()
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("About Me"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isOverLimit)
                }
            }
            .task { load() }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let current = store
        text = current.readAboutMe()
        learned = current.readState().learned
    }

    private func save() {
        guard !isOverLimit else {
            errorMessage = AppLocalized("About Me is over the character limit. Shorten it and try again.")
            return
        }
        guard store.writeAboutMe(text) else {
            errorMessage = AppLocalized("Couldn't save About Me. Check the character limit and try again.")
            return
        }
        errorMessage = nil
        dismiss()
    }
}
