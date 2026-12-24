//
//  MCPJSONImportSheet.swift
//  PsycheApp
//
//  Paste an MCP server config (Claude-Desktop mcpServers JSON or compatible
//  variants), preview the parsed servers, then commit. Mirrors the Skills
//  import UX.
//

import SwiftUI

struct MCPJSONImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MCPStore.shared

    @State private var text: String = ""
    @State private var parsed: [MCPServerConfig] = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $text)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .scrollContentBackground(.hidden)
                        .background(PsycheColors.bgCanvas)
                        .frame(minHeight: 220)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: text) { _ in
                            parsed = []
                            errorMessage = nil
                        }
                        .psycheSettingsFlatRow()
                } header: {
                    Text(AppLocalized("Paste MCP JSON"))
                        .settingsSectionHeading()
                }
                .listSectionSeparator(.hidden)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .settingsSectionFooter()
                    }
                    .listSectionSeparator(.hidden)
                }

                if !parsed.isEmpty {
                    Section {
                        Text(String(format: AppLocalized("Found %d server(s)"), parsed.count))
                            .font(PsycheTypography.labelLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .settingsSectionFooter()
                        ForEach(parsed) { server in
                            HStack(spacing: PsycheSpacing.md) {
                                PsycheSettingsIconBadge(
                                    systemImage: server.isSTDIO ? "terminal" : "globe",
                                    tint: server.isSTDIO ? .blue : .green
                                )
                                Text(server.id)
                                    .font(PsycheTypography.bodyLarge)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Spacer()
                                PsycheStatusPill(
                                    localized: server.isSTDIO ? "STDIO" : "HTTP",
                                    tone: .neutral
                                )
                            }
                            .psycheSettingsFlatRow()
                        }
                    } header: {
                        Text(AppLocalized("Preview"))
                            .settingsSectionHeading()
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle(Text("Import JSON"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if parsed.isEmpty {
                        Button(AppLocalized("Parse")) { parse() }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button(AppLocalized("Import")) { commit() }
                    }
                }
            }
        }
    }

    private func parse() {
        do {
            parsed = try store.parseImport(text)
            errorMessage = nil
        } catch {
            parsed = []
            errorMessage = error.localizedDescription
        }
    }

    private func commit() {
        store.commitImport(parsed)
        dismiss()
    }
}
