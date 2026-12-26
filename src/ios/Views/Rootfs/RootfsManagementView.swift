//
//  RootfsManagementView.swift
//  PsycheApp
//
//  UI for managing rootfs (reset, backup, restore)
//

import SwiftUI

struct RootfsManagementView: View {
    @StateObject private var viewModel = RootfsManagementViewModel()
    @State private var showFileBrowser = false
    @Environment(\.isPsycheSettings) private var isSettings

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsCardGroup(title: Text("Status")) {
                HStack {
                    // The label used to be a hardcoded Text("Installed"), which
                    // read as a claim rather than a field name: with no rootfs
                    // present the row said "Installed ❌", contradicting both the
                    // icon and the "Install Rootfs" action right below it. Use a
                    // neutral field name and put the state in the value.
                    Text("Status")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer()
                    PsycheStatusPill(
                        viewModel.isInstalled ? "Installed" : "Not Installed",
                        tone: viewModel.isInstalled ? .success : .error,
                        dotColor: viewModel.isInstalled ? PsycheColors.connectionReady : nil
                    )
                }
                .settingsNovaCardRow()

                if viewModel.isInstalled {
                    if isSettings { PsycheSettingsNovaDivider() }
                    HStack {
                        Text("Size")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer()
                        if viewModel.rootfsSize > 0 {
                            Text(viewModel.formattedSize)
                                .font(PsycheTypography.bodyLarge)
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.textSecondary)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .settingsNovaCardRow()

                    if isSettings { PsycheSettingsNovaDivider() }
                    HStack {
                        Text("Path")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer()
                        Text(viewModel.rootfsPath)
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .settingsNovaCardRow()
                }
            }

            if viewModel.isInstalled {
                PsycheSettingsCardGroup(title: Text("Browse")) {
                    Button(action: { showFileBrowser = true }) {
                        HStack(spacing: PsycheSpacing.md) {
                            SettingsLeadingIcon(systemImage: "folder.fill")
                            Text("Browse Files")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .settingsNovaCardRow()
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                }

                MirrorsSectionView()
            }

            // [T-ios-aojit] AOT-compiled JIT images for the Shell Container.
            if viewModel.isInstalled {
                AOJITSettingsSection()
            }

            // [T-container-network-dns GH#396]
            ContainerNetworkSection()

            PsycheSettingsCardGroup(title: Text("Actions")) {
                if !viewModel.isInstalled {
                    Button(action: { viewModel.install() }) {
                        HStack(spacing: PsycheSpacing.md) {
                            SettingsLeadingIcon(systemImage: "arrow.down.circle.fill")
                            Text("Install Rootfs")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .settingsNovaCardRow()
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(viewModel.isProcessing)
                } else {
                    Button(action: { viewModel.showResetConfirmation = true }) {
                        HStack(spacing: PsycheSpacing.md) {
                            SettingsLeadingIcon(systemImage: "arrow.clockwise")
                            Text("Reset Rootfs")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .settingsNovaCardRow()
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(viewModel.isProcessing)

                    if isSettings { PsycheSettingsNovaDivider(leadingInset: PsycheMetrics.Settings.iconSize + PsycheSpacing.md) }
                    Button(action: { viewModel.showResetWithBackupConfirmation = true }) {
                        HStack(spacing: PsycheSpacing.md) {
                            SettingsLeadingIcon(systemImage: "archivebox.fill")
                            Text("Reset & Backup User Data")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .settingsNovaCardRow()
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(viewModel.isProcessing)
                }

                if viewModel.hasBackup {
                    if isSettings { PsycheSettingsNovaDivider(leadingInset: PsycheMetrics.Settings.iconSize + PsycheSpacing.md) }
                    Button(action: { viewModel.restoreBackup() }) {
                        HStack(spacing: PsycheSpacing.md) {
                            SettingsLeadingIcon(systemImage: "arrow.up.circle.fill")
                            Text("Restore User Data")
                                .font(PsycheTypography.bodyLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        .settingsNovaCardRow()
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(viewModel.isProcessing || !viewModel.isInstalled)
                }
                if viewModel.isProcessing {
                    HStack(spacing: PsycheSpacing.smPlus) {
                        ProgressView()
                        Text(viewModel.statusMessage)
                    }
                    .settingsNovaFooter()
                }
                if let message = viewModel.resultMessage {
                    Text(message)
                        .foregroundStyle(viewModel.lastOperationSuccess ? PsycheColors.statusSuccessText : PsycheColors.statusErrorText)
                        .settingsNovaFooter()
                }
            }
        }
        .navigationTitle("Rootfs Management")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.refresh()
        }
        .alert("Reset Rootfs?", isPresented: $viewModel.showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                viewModel.resetRootfs(keepUserData: false)
            }
        } message: {
            Text("This will delete the entire rootfs. All data will be lost. The app will need to restart to reinstall.")
        }
        .alert("Reset with Backup?", isPresented: $viewModel.showResetWithBackupConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset & Backup", role: .destructive) {
                viewModel.resetRootfs(keepUserData: true)
            }
        } message: {
            Text("This will backup your /root directory, then reset the rootfs. You can restore the backup later.")
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                FileBrowserView(rootPath: RootfsManager.shared.dataPath, rootLabel: "/")
            }
        }
    }
}

class RootfsManagementViewModel: ObservableObject {
    @Published var isInstalled = false
    @Published var isProcessing = false
    @Published var statusMessage = ""
    @Published var resultMessage: String?
    @Published var lastOperationSuccess = false
    @Published var rootfsSize: Int64 = 0
    @Published var hasBackup = false
    @Published var showResetConfirmation = false
    @Published var showResetWithBackupConfirmation = false

    private var backupURL: URL?

    var rootfsPath: String {
        RootfsManager.shared.rootfsPath.path
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: rootfsSize, countStyle: .file)
    }

    func refresh() {
        isInstalled = RootfsManager.shared.isInstalled

        if isInstalled {
            DispatchQueue.global(qos: .utility).async {
                do {
                    let size = try RootfsManager.shared.getRootfsSize()
                    DispatchQueue.main.async {
                        self.rootfsSize = size
                    }
                } catch {
                    print("Failed to get rootfs size: \(error)")
                }
            }
        }
    }

    func install() {
        isProcessing = true
        statusMessage = "Installing rootfs..."
        resultMessage = nil

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try RootfsManager.shared.installIfNeeded()

                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = "✅ Rootfs installed successfully"
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Installation failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func resetRootfs(keepUserData: Bool) {
        isProcessing = true
        statusMessage = keepUserData ? "Backing up and resetting..." : "Resetting rootfs..."
        resultMessage = nil

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let backup = try RootfsManager.shared.reset(keepUserData: keepUserData)

                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.backupURL = backup
                    self.hasBackup = backup != nil

                    if keepUserData {
                        self.resultMessage = "✅ Rootfs reset with backup created"
                    } else {
                        self.resultMessage = "✅ Rootfs reset complete. Restart app to reinstall."
                    }

                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Reset failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func restoreBackup() {
        guard let backupURL = backupURL else {
            resultMessage = "❌ No backup available"
            return
        }

        isProcessing = true
        statusMessage = "Restoring user data..."
        resultMessage = nil

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try RootfsManager.shared.restoreUserData(from: backupURL)

                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = "✅ User data restored successfully"
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Restore failed: \(error.localizedDescription)"
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        RootfsManagementView()
    }
}

// MARK: - Container Network [T-container-network-dns GH#396]

/// DNS for the Shell Container: follow the system (Auto, default) or use the
/// servers entered here (Custom). Parsing, validation and the resolv.conf
/// content live in `ContainerDnsSettings` (NetworkMonitor.swift); this view
/// only edits the two settings and applies them.
struct ContainerNetworkSection: View {
    @AppStorage(ContainerDnsSettings.modeKey) private var modeRaw = ContainerDnsSettings.Mode.auto.rawValue
    @AppStorage(ContainerDnsSettings.serversKey) private var savedServers = ""
    @Environment(\.isPsycheSettings) private var isSettings
    @State private var draft = ""
    @State private var inUse: [String] = []

    private var mode: ContainerDnsSettings.Mode { ContainerDnsSettings.Mode(rawValue: modeRaw) ?? .auto }
    private var parsed: ContainerDnsSettings.Parsed { ContainerDnsSettings.parse(draft) }
    private var draftChanged: Bool { parsed.servers != ContainerDnsSettings.parse(savedServers).servers }

    var body: some View {
        PsycheSettingsCardGroup(title: Text("Container Network")) {
            SettingsMenuPicker("DNS Mode", value: mode == .auto ? Text("Auto") : Text("Custom"),
                               selection: Binding(get: { mode }, set: { setMode($0) })) {
                Text("Auto").tag(ContainerDnsSettings.Mode.auto)
                Text("Custom").tag(ContainerDnsSettings.Mode.custom)
            }
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textPrimary)
            .settingsNovaCardRow()
            if mode == .custom {
                if isSettings { PsycheSettingsNovaDivider() }
                TextField("One IPv4 or IPv6 address per line", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                    .settingsNovaCardRow()
                    .accessibilityIdentifier("rootfs.dns.servers")
                if !parsed.invalid.isEmpty {
                    Text("Not a valid IPv4 or IPv6 address: \(parsed.invalid.joined(separator: ", "))")
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .settingsNovaFooter()
                } else if parsed.servers.isEmpty {
                    Text("Enter at least one DNS server. Until then the system DNS is used.")
                        .foregroundStyle(PsycheColors.statusWarningText)
                        .settingsNovaFooter()
                }
                if isSettings { PsycheSettingsNovaDivider() }
                Button(action: save) {
                    Text("Save DNS Servers")
                        .foregroundStyle(PsycheColors.textAccent)
                        .settingsNovaCardRow()
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(!parsed.invalid.isEmpty || parsed.servers.isEmpty || !draftChanged)
            }
            if !inUse.isEmpty {
                if isSettings { PsycheSettingsNovaDivider() }
                LabeledContent("In Use") {
                    Text(verbatim: inUse.joined(separator: "\n"))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(PsycheTypography.bodyLarge)
                .settingsNovaCardRow()
            }
            if mode == .custom {
                Text("Linux uses the first three DNS servers.")
                    .settingsNovaFooter()
            }
        }
        .onAppear {
            draft = ContainerDnsSettings.parse(savedServers).servers.joined(separator: "\n")
            refreshInUse()
        }
    }

    private func setMode(_ newMode: ContainerDnsSettings.Mode) {
        modeRaw = newMode.rawValue
        apply()
    }

    private func save() {
        let result = parsed
        guard result.invalid.isEmpty, !result.servers.isEmpty else { return }
        savedServers = result.servers.joined(separator: "\n")
        draft = savedServers
        apply()
    }

    /// Rewrite the container's resolv.conf now, the same way a network change does.
    private func apply() {
        ISHKernel.shared.refreshDns()
        refreshInUse()
    }

    /// The nameservers the container is using right now, read back from the
    /// host file bind-mounted as /etc/resolv.conf.
    private func refreshInUse() {
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat/dns/resolv.conf")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        inUse = text.split(separator: "\n")
            .filter { $0.hasPrefix("nameserver ") }
            .map { String($0.dropFirst("nameserver ".count)) }
    }
}
