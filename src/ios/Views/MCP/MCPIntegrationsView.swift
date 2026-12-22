//
//  MCPIntegrationsView.swift
//  Psyche
//

import SwiftUI

struct MCPIntegrationsView: View {
    /// When set (psyche://settings/mcp-servers/<id>), open this server's edit form on appear - that is
    /// where the Authorize button lives.
    var initialEditServerId: String? = nil

    @ObservedObject private var store = MCPStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editingServer: MCPServerConfig?
    @State private var showAddForm = false
    @State private var showJSONImport = false
    /// Server whose tools sheet is presented.
    @State private var toolsServer: MCPServerConfig?
    /// One-shot consumption of initialEditServerId.
    @State private var consumedInitialEdit = false

    var body: some View {
        List {
            if store.servers.isEmpty {
                Section {
                    PsycheEmptyStateCard(
                        systemImage: "square.stack.3d.up",
                        title: "No MCP Servers",
                        subtitle: "Add an MCP server to give the agent extra tools. Tap + to add one manually or import a JSON config."
                    ) {
                        Button {
                            showAddForm = true
                        } label: {
                            PsycheLabel(AppLocalized("Add Server"), icon: .plus, iconSize: 15)
                                .font(PsycheTypography.labelLarge)
                        }
                        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    }
                    .psycheSettingsFlatRow()
                }
            } else {
                Section {
                    ForEach(store.servers) { server in
                        Button {
                            editingServer = server
                        } label: {
                            row(for: server)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .psycheSettingsFlatRow()
                        .contextMenu {
                            Button {
                                toolsServer = server
                            } label: {
                                PsycheLabel(AppLocalized("Refresh Tools"), icon: .refresh)
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            Button {
                                toolsServer = server
                            } label: {
                                PsycheLabel(AppLocalized("Tools"), icon: .refresh)
                            }
                            .tint(PsycheColors.textAccent)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { store.servers[$0].id }
                        for id in ids { store.delete(id: id) }
                    }
                }
            }
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle(Text("MCP Integrations"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.load()
            if !consumedInitialEdit, let id = initialEditServerId {
                consumedInitialEdit = true
                if let server = store.servers.first(where: { $0.id == id }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        editingServer = server
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showAddForm = true
                    } label: {
                        PsycheLabel(AppLocalized("Add Server"), icon: .plus)
                    }
                    Button {
                        showJSONImport = true
                    } label: {
                        PsycheLabel(AppLocalized("Import JSON"), icon: .doc)
                    }
                } label: {
                    PsycheIconView(.plus, size: 17)
                }
                .accessibilityLabel(AppLocalized("Add Server"))
            }
        }
        .sheet(isPresented: $showAddForm) {
            MCPFormSheet(server: nil)
        }
        .sheet(item: $editingServer) { server in
            MCPFormSheet(server: server)
        }
        .sheet(isPresented: $showJSONImport) {
            MCPJSONImportSheet()
        }
        .sheet(item: $toolsServer) { server in
            MCPToolsSheet(serverName: server.id)
        }
    }

    private func row(for server: MCPServerConfig) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(
                systemImage: server.isSTDIO ? "terminal" : "globe",
                tint: server.enabled ? .blue : .neutral
            )
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Circle()
                        .fill(server.enabled ? PsycheColors.connectionReady : PsycheColors.iconTertiary)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(server.id)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    PsycheStatusPill(
                        localized: server.isHTTP ? "HTTP" : (server.isSTDIO ? "STDIO" : "—"),
                        tone: server.enabled ? .accent : .neutral
                    )
                }
                Text(server.transportSummary)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: PsycheSpacing.sm)
            PsycheIconView(.chevronRight, size: PsycheMetrics.Settings.disclosureSize)
                .foregroundStyle(PsycheColors.iconDisclosure)
                .accessibilityHidden(true)
        }
        .padding(.vertical, PsycheSpacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(server.enabled ? Text(AppLocalized("Enabled")) : Text(AppLocalized("Disabled")))
    }
}

// MARK: - Tools sheet [T-mcp-tools-refresh]

/// Live tools list for one server.
struct MCPToolsSheet: View {
    let serverName: String
    @Environment(\.dismiss) private var dismiss
    @State private var tools: [MCPStore.MCPToolInfo] = []
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    HStack(spacing: PsycheSpacing.smPlus) {
                        ProgressView()
                        Text("Reconnecting and fetching tools…")
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                } else if let errorText {
                    Section {
                        HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                            PsycheIconView(.warningCircle, size: 17)
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .accessibilityHidden(true)
                            Text(errorText)
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .psycheSettingsFlatRow()
                    }
                } else if tools.isEmpty {
                    Text("The server reported no tools.")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .psycheSettingsFlatRow()
                } else {
                    Section {
                        ForEach(tools) { tool in
                            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                Text(tool.name)
                                    .font(PsycheTypography.code)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                if !tool.description.isEmpty {
                                    Text(tool.description)
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textSecondary)
                                        .lineLimit(3)
                                }
                            }
                            .padding(.vertical, PsycheSpacing.xxs)
                            .psycheSettingsFlatRow()
                        }
                    } footer: {
                        Text("Fetched live from the server just now.")
                            .settingsSectionFooter()
                    }
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle(Text(verbatim: serverName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await refresh() }
                    } label: {
                        PsycheIconView(.refresh, size: 17)
                    }
                    .disabled(isLoading)
                    .accessibilityLabel(Text("Refresh tools"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLocalized("Done")) { dismiss() }
                }
            }
            .task { await refresh() }
        }
    }

    private func refresh() async {
        isLoading = true
        errorText = nil
        do {
            tools = try await MCPStore.shared.refreshTools(server: serverName)
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }
}
