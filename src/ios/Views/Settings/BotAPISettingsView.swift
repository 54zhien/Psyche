//
//  BotAPISettingsView.swift
//  Psyche - Settings screen for the on-device Bot API server
//
//  Lives under Settings > Bot API (registered in SettingsSheet). Lets the user
//  toggle the server, change its port, manage the per-Bot endpoint key
//  (create / rotate / enable / delete), copy request URLs, and inspect recent
//  attempts. Plaintext keys are shown exactly once (create / rotate) and are
//  never read back from storage.
//

import SwiftUI
import UIKit

struct BotAPISettingsView: View {
    @ObservedObject private var service = BotAPIService.shared
    @ObservedObject private var botStore = BotStore.shared

    @State private var selectedBotId: String?
    @State private var portText: String = ""
    @State private var portError: String?
    @FocusState private var portFocused: Bool

    @State private var showCreateAlert = false
    @State private var newEndpointName = "Bot API"
    @State private var endpointPendingDelete: BotWebhookEndpoint?
    @State private var revealedKey: BotAPIRevealedKey?
    @State private var copiedField: String?
    @State private var actionError: String?
    @State private var refreshTick = 0

    private var selectedBot: BotProfile? {
        if let id = selectedBotId, let match = botStore.bots.first(where: { $0.id == id }) {
            return match
        }
        return botStore.bots.first
    }

    var body: some View {
        let _ = refreshTick
        let bot = selectedBot
        let endpoints = bot.map { service.store.listEndpoints(botId: $0.id) } ?? []
        let attempts = bot.map { Array(service.store.listAttempts(botId: $0.id, limit: 20).reversed()) } ?? []

        List {
            if service.store.isUnreadable {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Endpoint storage is unreadable")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PsycheColors.statusErrorText)
                        Text(verbatim: service.store.loadErrorDescription ?? AppLocalized("The saved endpoints file could not be decoded. New endpoints cannot be saved until it is repaired or removed."))
                            .font(.caption)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .settingsNovaListCardRow()
                }
                .listSectionSeparator(.hidden)
            }

            serverSection
            endpointsSection(bot: bot, endpoints: endpoints)
            if let bot {
                requestURLsSection(bot: bot)
                attemptsSection(bot: bot, attempts: attempts)
            }
        }
        .settingsGroupedCanvas()
        .listStyle(.plain)
        .navigationTitle("Bot API")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    refreshTick += 1
                } label: {
                    PsycheIconView(.refresh, size: 20)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .accessibilityLabel(Text("Refresh"))
                }
            }
        }
        .onAppear {
            if portText.isEmpty {
                portText = String(service.port)
            }
            refreshTick += 1
        }
        .onChange(of: service.port) { newPort in
            portText = String(newPort)
            portError = nil
        }
        .onChange(of: portText) { _ in
            portError = nil
        }
        .alert("Create Bot API Endpoint", isPresented: $showCreateAlert) {
            TextField("Endpoint name", text: $newEndpointName)
            Button("Create") {
                if let bot {
                    createEndpoint(for: bot)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A new API key will be generated and shown once. Clients authenticate with it as a Bearer token.")
        }
        .confirmationDialog(
            "Delete Endpoint?",
            isPresented: Binding(
                get: { endpointPendingDelete != nil },
                set: { if !$0 { endpointPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Endpoint", role: .destructive) {
                if let endpoint = endpointPendingDelete {
                    deleteEndpoint(endpoint)
                }
                endpointPendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                endpointPendingDelete = nil
            }
        } message: {
            Text("Clients using this endpoint's key will stop working immediately. This cannot be undone.")
        }
        .sheet(item: $revealedKey) { revealed in
            BotAPIKeyRevealSheet(revealed: revealed)
        }
    }

    // MARK: - Server

    private var serverSection: some View {
        Section {
            Toggle(
                "Enable Bot API Server",
                isOn: Binding(
                    get: { service.isEnabled },
                    set: { service.setEnabled($0) }
                )
            )
            .tint(.green)
            .settingsNovaListCardRow()

            HStack(alignment: .top, spacing: 12) {
                Text("Status")
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer(minLength: 8)
                Text(verbatim: service.statusDescription)
                    .font(.footnote)
                    .foregroundStyle(service.isRunning ? Color.green : PsycheColors.textSecondary)
                    .multilineTextAlignment(.trailing)
            }
            .settingsNovaListCardRow()

            VStack(alignment: .leading, spacing: 6) {
                Text("Port (1024–65535)")
                    .font(.footnote)
                    .foregroundStyle(PsycheColors.textSecondary)
                HStack(spacing: 10) {
                    TextField("8787", text: $portText)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.plain)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .focused($portFocused)
                        .accessibilityLabel(Text("Port"))
                    Button("Apply") {
                        applyPort()
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                }
                if let portError {
                    Text(verbatim: portError)
                        .font(.caption)
                        .foregroundStyle(PsycheColors.statusErrorText)
                }
            }
            .settingsNovaListCardRow()
        } header: {
            Text("Server")
                .settingsSectionHeading()
        } footer: {
            Text("Accepts local network requests only while Psyche is in the foreground.")
                .settingsSectionFooter()
        }
        .listSectionSeparator(.hidden)
    }

    // MARK: - Endpoints

    @ViewBuilder
    private func endpointsSection(bot: BotProfile?, endpoints: [BotWebhookEndpoint]) -> some View {
        Section {
            if botStore.bots.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Bots")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text("Create a Bot first, then come back to generate an API endpoint for it.")
                        .font(.caption)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .settingsNovaListCardRow()
            } else if let bot {
                SettingsMenuPicker(
                    "Bot", value: Text(verbatim: bot.name),
                    selection: Binding(
                        get: { bot.id },
                        set: { newValue in
                            selectedBotId = newValue
                            actionError = nil
                        }
                    )
                ) {
                    ForEach(botStore.bots) { candidate in
                        Text(candidate.name).tag(candidate.id)
                    }
                }
                .settingsNovaListCardRow()

                if endpoints.isEmpty {
                    Button {
                        newEndpointName = "Bot API"
                        showCreateAlert = true
                    } label: {
                        HStack(spacing: 10) {
                            PsycheIconView(systemName: "plus.circle", size: PsycheIconMetrics.compact)
                            Text("Create Endpoint")
                            Spacer()
                        }
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .settingsNovaListCardRow()
                } else {
                    ForEach(endpoints) { endpoint in
                        endpointCard(endpoint, bot: bot)
                    }
                }

                if let actionError {
                    Text(verbatim: actionError)
                        .font(.caption)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .settingsSectionFooter()
                }
            }
        } header: {
            Text("Endpoints")
                .settingsSectionHeading()
        } footer: {
            Text(verbatim: endpointsFooter(endpoints))
                .settingsSectionFooter()
        }
        .listSectionSeparator(.hidden)
    }

    private func endpointsFooter(_ endpoints: [BotWebhookEndpoint]) -> String {
        if endpoints.count > 1 {
            return AppLocalized("Multiple endpoints exist for this Bot; the router authenticates with the first one only. Delete the extra endpoints.")
        }
        return AppLocalized("Each Bot has one API endpoint. The key is stored only as a hash and is shown a single time when created or rotated. Clients send it as `Authorization: Bearer <key>`.")
    }

    private func endpointCard(_ endpoint: BotWebhookEndpoint, bot: BotProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(endpoint.name)
                        .font(PsycheTypography.bodyLarge.weight(.semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(verbatim: endpoint.enabled ? AppLocalized("Enabled") : AppLocalized("Disabled"))
                        .font(.caption)
                        .foregroundStyle(endpoint.enabled ? Color.green : PsycheColors.textSecondary)
                }
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { endpoint.enabled },
                        set: { newValue in setEndpointEnabled(newValue, endpoint: endpoint) }
                    )
                )
                .labelsHidden()
                .tint(.green)
            }

            Text(verbatim: AppLocalized("ID: \(endpoint.id)"))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(PsycheColors.textSecondary)
                .textSelection(.enabled)

            if let lastCalledAt = endpoint.lastCalledAt {
                Text(verbatim: AppLocalized("Last called \(lastCalledAt.formatted(date: .abbreviated, time: .shortened)) · \(endpoint.callCount) calls"))
                    .font(.caption)
                    .foregroundStyle(PsycheColors.textSecondary)
            }

            HStack(spacing: 18) {
                Button("Rotate Key") {
                    rotateKey(endpoint, bot: bot)
                }
                .buttonStyle(.borderless)
                .font(.footnote.weight(.semibold))

                Button("Delete", role: .destructive) {
                    endpointPendingDelete = endpoint
                }
                .buttonStyle(.borderless)
                .font(.footnote.weight(.semibold))
            }
        }
        .settingsNovaListCardRow()
    }

    // MARK: - Request URLs

    private func requestURLsSection(bot: BotProfile) -> some View {
        Section {
            urlRow(title: AppLocalized("Base URL"), value: service.baseURL(), field: "base")
            urlRow(title: AppLocalized("Messages (POST send / GET poll)"), value: service.messagesURL(botId: bot.id), field: "messages")
            urlRow(title: AppLocalized("Status"), value: service.statusURL(botId: bot.id), field: "status")
        } header: {
            Text("Request URLs")
                .settingsSectionHeading()
        } footer: {
            Text("Send JSON like {\"message\":\"Hello\",\"wait\":30} to the Messages URL with `Content-Type: application/json` and `Authorization: Bearer <key>`. Poll with GET ?thread=<thread>. Use your Mac/PC on the same Wi-Fi network; the address shown is this device's current local IP.")
                .settingsSectionFooter()
        }
        .listSectionSeparator(.hidden)
    }

    private func urlRow(title: String, value: String, field: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.caption)
                    .foregroundStyle(PsycheColors.textSecondary)
                Text(verbatim: value)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Button {
                copyToPasteboard(value, field: field)
            } label: {
                Text(verbatim: copiedField == field ? AppLocalized("Copied") : AppLocalized("Copy"))
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
        }
        .settingsNovaListCardRow()
    }

    // MARK: - Attempts

    private func attemptsSection(bot: BotProfile, attempts: [BotWebhookAttempt]) -> some View {
        Section {
            if attempts.isEmpty {
                Text("No requests recorded yet.")
                    .font(.footnote)
                    .settingsSectionFooter()
            } else {
                ForEach(attempts, id: \.id) { attempt in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(attempt.method) \(attempt.path)")
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(verbatim: "\(attempt.status) · \(attemptOutcomeLabel(attempt.outcome)) · \(attempt.timestamp.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(PsycheColors.textSecondary)
                        if let note = attempt.note, !note.isEmpty {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }
                    .settingsNovaListCardRow()
                }
            }
        } header: {
            Text("Recent Attempts")
                .settingsSectionHeading()
        }
        .listSectionSeparator(.hidden)
    }

    // MARK: - Actions

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed),
              let port = UInt16(exactly: value),
              BotAPIConfiguration.isValidPort(port) else {
            portError = AppLocalized("Enter a port between 1024 and 65535")
            return
        }
        portError = nil
        if !service.setPort(port) {
            portError = AppLocalized("Enter a port between 1024 and 65535")
        }
        portFocused = false
    }

    private func createEndpoint(for bot: BotProfile) {
        let trimmed = newEndpointName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created = try service.store.createEndpoint(
                botId: bot.id,
                name: trimmed.isEmpty ? nil : trimmed
            )
            actionError = nil
            refreshTick += 1
            revealedKey = BotAPIRevealedKey(
                botName: bot.name,
                endpointName: created.endpoint.name,
                key: created.key
            )
        } catch {
            actionError = error.localizedDescription
            refreshTick += 1
        }
    }

    private func setEndpointEnabled(_ enabled: Bool, endpoint: BotWebhookEndpoint) {
        do {
            _ = try service.store.updateEndpoint(id: endpoint.id, enabled: enabled)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        refreshTick += 1
    }

    private func rotateKey(_ endpoint: BotWebhookEndpoint, bot: BotProfile) {
        do {
            if let rotated = try service.store.rotateKey(id: endpoint.id) {
                actionError = nil
                refreshTick += 1
                revealedKey = BotAPIRevealedKey(
                    botName: bot.name,
                    endpointName: rotated.endpoint.name,
                    key: rotated.key
                )
            }
        } catch {
            actionError = error.localizedDescription
            refreshTick += 1
        }
    }

    private func deleteEndpoint(_ endpoint: BotWebhookEndpoint) {
        do {
            _ = try service.store.deleteEndpoint(id: endpoint.id)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        refreshTick += 1
    }

    private func attemptOutcomeLabel(_ outcome: BotWebhookAttemptOutcome) -> String {
        switch outcome {
        case .accepted:
            return AppLocalized("Accepted")
        case .rejected:
            return AppLocalized("Rejected")
        case .ignored:
            return AppLocalized("Ignored")
        case .duplicate:
            return AppLocalized("Duplicate request")
        }
    }

    private func copyToPasteboard(_ value: String, field: String) {
        UIPasteboard.general.string = value
        copiedField = field
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedField == field {
                copiedField = nil
            }
        }
    }
}

// MARK: - One-time key sheet

private struct BotAPIRevealedKey: Identifiable {
    let id = UUID()
    let botName: String
    let endpointName: String
    let key: String
}

private struct BotAPIKeyRevealSheet: View {
    let revealed: BotAPIRevealedKey
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(revealed.botName)
                            .font(.headline)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Text(revealed.endpointName)
                            .font(.subheadline)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .settingsNovaListCardRow()

                    Text(verbatim: revealed.key)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .textSelection(.enabled)
                        .settingsNovaListCardRow()

                    Button {
                        UIPasteboard.general.string = revealed.key
                        copied = true
                    } label: {
                        HStack(spacing: 10) {
                            PsycheIconView(systemName: copied ? "checkmark" : "doc.on.doc", size: PsycheIconMetrics.compact)
                            Text(verbatim: copied ? AppLocalized("Copied") : AppLocalized("Copy Key"))
                            Spacer()
                        }
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .settingsNovaListCardRow()
                } footer: {
                    Text("This key is shown only once and is stored as a hash on this device. Use it as `Authorization: Bearer <key>` on every request.")
                        .settingsSectionFooter()
                }
                .listSectionSeparator(.hidden)
            }
            .settingsGroupedCanvas()
            .listStyle(.plain)
            .navigationTitle("API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
