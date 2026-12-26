//
//  BotFindingsView.swift
//  Psyche - per-Bot findings list with resolve action
//

import SwiftUI

struct BotFindingsView: View {
    let botId: String
    let botName: String

    @Environment(\.dismiss) private var dismiss
    @State private var items: [BotFindingItem] = []
    @State private var showResolved = false
    @State private var isLoading = true
    @State private var busyIds: Set<String> = []
    @State private var errorMessage: String?
    @State private var persistenceError: String?

    private var store: BotFindingsStore { BotAppServices.shared.findingsStore }

    private var notice: String? {
        errorMessage ?? persistenceError
    }

    var body: some View {
        NavigationStack {
            List {
                if let notice {
                    Section {
                        Text(verbatim: notice)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsOutlinedListRows()
                }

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
                } else if items.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
                            Text("No findings yet")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            if showResolved {
                                Text("Nothing has been recorded for this Bot yet.")
                            } else {
                                Text("Open findings from this Bot's routines and check-ins appear here.")
                            }
                        }
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.vertical, PsycheSpacing.sm)
                    }
                    .settingsOutlinedListRows()
                } else {
                    Section {
                        ForEach(items) { item in
                            findingRow(item)
                        }
                    } header: {
                        Text("Findings").settingsSectionHeading()
                    } footer: {
                        Text("Findings are things this Bot flagged for you while it worked.").settingsSectionFooter()
                    }
                    .settingsOutlinedListRows()
                }

                Section {
                    Toggle("Show resolved", isOn: $showResolved)
                        .font(PsycheTypography.bodySmall)
                } footer: {
                    Text("Resolved findings stay here until the store trims old items.").settingsSectionFooter()
                }
                .settingsOutlinedListRows()
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("Findings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: showResolved) { await reload() }
            .refreshable { await reload(showSpinner: false) }
        }
    }

    private func findingRow(_ item: BotFindingItem) -> some View {
        let isBusy = busyIds.contains(item.id)
        return VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                Text(verbatim: item.title)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer(minLength: 0)
                Text(verbatim: statusLabel(item.status))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(item.isOpen ? PsycheColors.textAccent : PsycheColors.textTertiary)
            }

            if !item.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: item.detail)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(verbatim: findingMeta(item))
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textTertiary)

            if item.isOpen {
                Button {
                    Task { await resolve(item) }
                } label: {
                    if isBusy {
                        ProgressView()
                    } else {
                        Text("Mark Resolved")
                    }
                }
                .buttonStyle(.borderless)
                .font(PsycheTypography.labelSmall)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    private func findingMeta(_ item: BotFindingItem) -> String {
        var parts: [String] = []
        parts.append(originLabel(item.provenance.origin))
        if let routine = item.provenance.routineName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !routine.isEmpty {
            parts.append(routine)
        }
        parts.append(Date(timeIntervalSince1970: item.createdAt).formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func statusLabel(_ status: String) -> String {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "open": return AppLocalized("Open finding")
        case "resolved": return AppLocalized("Resolved finding")
        case "dismissed": return AppLocalized("Dismissed finding")
        case "closed": return AppLocalized("Closed finding")
        case "archived": return AppLocalized("Archived finding")
        default: return status
        }
    }

    private func originLabel(_ origin: BotFindingOrigin) -> String {
        switch origin {
        case .proactive: return AppLocalized("Proactive")
        case .routine: return AppLocalized("Routine")
        case .checkIn: return AppLocalized("Check-in")
        case .manual: return AppLocalized("Manual")
        case .handoff: return AppLocalized("Handoff")
        case .imported: return AppLocalized("Imported")
        }
    }

    private func reload(showSpinner: Bool = true) async {
        if showSpinner { isLoading = true }
        let loaded = await store.listItems(botId: botId, includeResolved: showResolved)
        let persistError = await store.lastPersistenceError()
        items = loaded
        persistenceError = persistError
        isLoading = false
    }

    private func resolve(_ item: BotFindingItem) async {
        busyIds.insert(item.id)
        defer { busyIds.remove(item.id) }
        let resolved = await store.resolveItem(botId: botId, itemId: item.id)
        if resolved {
            errorMessage = nil
            await reload(showSpinner: false)
        } else {
            errorMessage = AppLocalized("Couldn't mark this finding as resolved.")
        }
    }
}
