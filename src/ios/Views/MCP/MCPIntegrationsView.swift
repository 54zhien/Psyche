//
//  MCPIntegrationsView.swift
//  PsycheApp
//
//  Management screen for MCP (Model Context Protocol) servers. Mirrors
//  SkillsManagementView: a list of servers with status dot + name + transport,
//  swipe-to-delete, and a toolbar "+" menu offering form-add or JSON-import.
//

import SwiftUI

struct MCPIntegrationsView: View {
    /// [T-mcp-oauth-deeplink] When set (psyche://settings/mcp-servers/<id>),
    /// open this server's edit form on appear — that's where the Authorize
    /// button lives. Unknown/deleted ids fall through to the plain list.
    var initialEditServerId: String? = nil

    @ObservedObject private var store = MCPStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editingServer: MCPServerConfig?
    @State private var showAddForm = false
    @State private var showJSONImport = false
    /// [T-mcp-tools-refresh] Server whose tools sheet is presented.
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
                .listSectionSeparator(.hidden)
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
                        // [T-mcp-tools-refresh] Per-server tools entry: opens the
                        // sheet, which force-reconnects + re-pulls tools/list.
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
                .listSectionSeparator(.hidden)
            }
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle(Text("MCP Integrations"))
        .navigationBarTitleDisplayMode(.inline)
        // [T-ios-mcp-list-reload-on-appear] Re-read servers.json on appear so a
        // server written by psyche-mcp-cli after launch shows up without an app
        // restart (MCPStore.load() otherwise runs only in init). Mirrors
        // SkillsManagementView's .onAppear { store.reload() }.
        .onAppear {
            store.load()
            // [T-mcp-oauth-deeplink] Deep-linked server → open its edit form
            // once. Slightly deferred so the sheet presents after the push
            // animation settles (presenting during the transition is dropped
            // by UIKit on some iOS versions).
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

/// Live tools list for one server. Opening the sheet performs a FORCED
/// refresh (`psyche-mcp-cli refresh <name>`: evict the daemon session,
/// re-handshake, tools/list) so tools the remote server added after we first
/// connected appear without restarting the app or the daemon.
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
                    .listSectionSeparator(.hidden)
                } else if tools.isEmpty {
                    Text("The server reported no tools.")
                        .font(PsycheTypography.bodyMedium)
                        .settingsSectionFooter()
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
                    .listSectionSeparator(.hidden)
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
