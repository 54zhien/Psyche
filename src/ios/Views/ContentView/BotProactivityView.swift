//
//  BotProactivityView.swift
//  Psyche - read-only proactivity status, last proactive run, and recent routine results
//

import SwiftUI

struct BotProactivityView: View {
    let botId: String
    let botName: String

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @State private var summary: BotFindingSummary?
    @State private var isLoading = true

    private var bot: BotProfile? {
        botStore.bot(id: botId)
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    Section {
                        HStack {
                            Spacer(minLength: 0)
                            ProgressView()
                            Spacer(minLength: 0)
                        }
                        .listRowSeparator(.hidden)
                    }
                    .settingsOutlinedListRows()
                } else {
                    statusSection
                    lastRunSection
                    routinesSection
                    openItemsSection
                }
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("Proactivity"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await reload() }
            .refreshable { await reload(showSpinner: false) }
        }
    }

    private var statusSection: some View {
        Section {
            LabeledContent("Status") {
                    Text("Proactivity on")
            }
            LabeledContent("Bot") {
                Text(verbatim: bot?.name ?? botName)
            }
        } header: {
            Text("Status").settingsSectionHeading()
        }
        .settingsOutlinedListRows()
    }

    private var lastRunSection: some View {
        Section {
            if let last = summary?.lastProactive {
                LabeledContent("Last run") {
                    Text(verbatim: Date(timeIntervalSince1970: last.at).formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Outcome") {
                    Text(verbatim: outcomeLabel(last.outcome))
                }
                LabeledContent("Items raised") {
                    Text(verbatim: "\(last.itemsRaised)")
                }
            } else {
                Text("No proactive run yet")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        } header: {
            Text("Last proactive run").settingsSectionHeading()
        }
        .settingsOutlinedListRows()
    }

    private var routinesSection: some View {
        Section {
            if let routines = summary?.recentRoutines, !routines.isEmpty {
                ForEach(Array(routines.enumerated()), id: \.offset) { pair in
                    routineResultRow(pair.element)
                }
            } else {
                Text("No routine results yet")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        } header: {
            Text("Recent routines").settingsSectionHeading()
        }
        .settingsOutlinedListRows()
    }

    private var openItemsSection: some View {
        Section {
            if let items = summary?.openItems, !items.isEmpty {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text(verbatim: item.title)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textPrimary)
                        if !item.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(verbatim: item.detail)
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(2)
                        }
                    }
                }
            } else {
                Text("No open findings")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        } header: {
            Text("Open findings").settingsSectionHeading()
        } footer: {
            Text("Open findings also appear in Findings, where you can mark them resolved.").settingsSectionFooter()
        }
        .settingsOutlinedListRows()
    }

    private func routineResultRow(_ result: BotRoutineResult) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.xs) {
                Text(verbatim: result.routine)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer(minLength: 0)
                Text(verbatim: routineOutcomeLabel(result.outcome))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
            }
            if let summaryText = result.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
               !summaryText.isEmpty {
                Text(verbatim: summaryText)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: Date(timeIntervalSince1970: result.at).formatted(date: .abbreviated, time: .shortened))
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textTertiary)
        }
    }

    private func outcomeLabel(_ outcome: BotProactiveOutcome) -> String {
        switch outcome {
        case .quiet: return AppLocalized("Quiet")
        case .raised: return AppLocalized("Raised items")
        case .failed: return AppLocalized("Failed run")
        }
    }

    private func routineOutcomeLabel(_ outcome: String) -> String {
        switch outcome.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "succeeded", "success": return AppLocalized("Succeeded")
        case "failed", "failure": return AppLocalized("Failed run")
        case "skipped": return AppLocalized("Skipped")
        case "running": return AppLocalized("Running")
        case "queued": return AppLocalized("Queued")
        default: return outcome
        }
    }

    private func reload(showSpinner: Bool = true) async {
        if showSpinner { isLoading = true }
        let loaded = await BotAppServices.shared.findingsStore.summary(botId: botId, fallbackName: botName)
        summary = loaded
        isLoading = false
    }
}

// BotProactivity.swift stays Foundation-only for its standalone checks, whose
// badge equality assertions expect the stable English labels.
extension BotLookingBadge {
    var localizedLabel: String {
        AppLocalized(String.LocalizationValue(stringLiteral: label))
    }
}
