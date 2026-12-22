import SwiftUI

private let logger = AppLogger(category: "Rclone")

/// Add a network drive as a backup destination.
struct RcloneAddServerView: View {

    var onAdded: () -> Void

    /// Whether a successful connection continues into the folder browser (backup destination: the folder is
    /// where files get WRITTEN) or ends the flow (restore source: the folder is only where browsing
    /// STARTS).
    var picksFolder: Bool = true

    @Environment(\.dismiss) private var dismiss

    @State private var backend: RcloneBackendCatalog.Backend?
    @State private var values: [String: String] = [:]
    @State private var displayName = ""

    @State private var isConnecting = false
    @State private var errorText: String?
    /// Set when a connection failed specifically because the server's TLS certificate could not be verified
    /// - the one case where offering to continue anyway is reasonable.
    @State private var certificateRejected = false
    /// New-folder prompt for the directory browser.
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    /// User's decision to trust this server's certificate anyway.
    @State private var allowInsecureTLS = false

    /// Non-nil once the connection works - this is what unlocks browsing.
    @State private var connectedRemote: RcloneRemoteStore.Remote?
    @State private var currentDir = ""
    /// Manual path entry, so a directory the browser cannot walk to is still reachable.
    @State private var showPathEditor = false
    @State private var pathInput = ""

    /// How the current location reads in the header.
    private var displayPath: String {
        let isSFTP = RcloneBackendCatalog.usesAbsolutePaths(backend?.type ?? "")
        if currentDir.isEmpty { return isSFTP ? "~" : "/" }
        if isSFTP { return currentDir.hasPrefix("/") ? currentDir : "~/\(currentDir)" }
        return "/\(currentDir)"
    }
    @State private var entries: [DirEntry] = []
    @State private var isListing = false

    private struct DirEntry: Identifiable {
        var id: String { path }
        let name: String
        let path: String
        let isDir: Bool
    }

    var body: some View {
        NavigationStack {
            Form {
                if connectedRemote == nil {
                    typeSection
                    if backend != nil {
                        detailsSection
                        connectSection
                    }
                } else {
                    browseSection
                }

                if let errorText, connectedRemote == nil {
                    Section {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .backupHUD(Binding(
                get: { connectedRemote == nil ? nil : errorText },
                set: { if $0 == nil { errorText = nil } }))
            .navigationTitle(connectedRemote == nil ? "Add Server" : "Choose Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancelAndDismiss() }
                }
                if connectedRemote != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save Here") { saveHere() }
                            .disabled(isListing)
                    }
                }
            }
            .alert("New Folder", isPresented: $showNewFolder) {
                TextField("Folder name", text: $newFolderName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { newFolderName = "" }
                Button("Create") { Task { await createFolder() } }
            } message: {
                Text("Created inside \(displayPath).")
            }
            .alert("Go to Path", isPresented: $showPathEditor) {
                TextField("Path", text: $pathInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { }
                Button("Go") {
                    let target = Self.normalizedInputPath(pathInput,
                                                          isSFTP: RcloneBackendCatalog.usesAbsolutePaths(backend?.type ?? ""))
                    Task { await list(dir: target) }
                }
            } message: {
                Text("Type a folder path to jump straight to it, including one outside the starting directory.")
            }
        }
    }

    // MARK: - Step 1

    private var typeSection: some View {
        Section {
            ForEach(RcloneBackendCatalog.all) { b in
                Button {
                    backend = b
                    values = [:]
                    if displayName.isEmpty { displayName = defaultName(for: b) }
                } label: {
                    HStack(spacing: 12) {
                        PsycheIconView(systemName: b.icon, size: 14)
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(backend?.type == b.type ? Color.blue : Color.gray,
                                        in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.title).foregroundStyle(.primary)
                            Text(b.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if backend?.type == b.type {
                            PsycheIconView(systemName: "checkmark").foregroundStyle(.blue)
                        }
                    }
                }
            }
        } header: {
            Text("Type")
        }
    }

    // MARK: - Step 2

    @ViewBuilder
    private var detailsSection: some View {
        if let b = backend {
            Section {
                TextField("Name", text: $displayName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Name")
            } footer: {
                Text("Shown in the destination list.")
            }

            Section {
                ForEach(b.fields) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(f.label)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                            if f.isOptional {
                                Text("Optional")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if f.isSecret {
                            SecureField(f.placeholder.isEmpty ? f.label : f.placeholder,
                                        text: binding(for: f.key))
                                .textContentType(.password)
                        } else {
                            TextField(f.placeholder.isEmpty ? f.label : f.placeholder,
                                      text: binding(for: f.key))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .keyboardType(keyboardType(f.keyboard))
                        }
                        if !f.hint.isEmpty {
                            Text(f.hint)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Passwords are stored in the iOS Keychain on this device only — never in the backup file.")
            }
        }
    }

    private var connectSection: some View {
        Section {
            Button {
                Task { await connect() }
            } label: {
                Label {
                    Text(isConnecting ? String(localized: "Connecting…")
                         : picksFolder ? String(localized: "Connect")
                                       : String(localized: "Connect & Save"))
                        .foregroundStyle(isConnecting ? AnyShapeStyle(.secondary)
                                                      : AnyShapeStyle(.tint))
                } icon: {
                    if isConnecting {
                        ProgressView().frame(width: 21, height: 21)
                    } else {
                        BackupActionIcon(systemName: "bolt.horizontal.fill", tint: .blue)
                    }
                }
            }
            .disabled(isConnecting || !requiredFieldsFilled)

            if !requiredFieldsFilled && !isConnecting {
                Text("Fill in the required fields to continue.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if certificateRejected {
                Toggle(isOn: $allowInsecureTLS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trust this certificate")
                        Text("The server's certificate isn't signed by a known authority — usual for a NAS using its own certificate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if allowInsecureTLS {
                    Text("The connection stays encrypted, but its identity isn't verified. Only do this on a network and server you trust.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: - Step 3

    @ViewBuilder
    private var browseSection: some View {
        Section {
            if !currentDir.isEmpty {
                Button {
                    let parent = (currentDir as NSString).deletingLastPathComponent
                    Task { await list(dir: parent == "." ? "" : parent) }
                } label: {
                    PsycheLabel("Up one level", icon: .arrowUpLeft, iconSize: 16)
                }
            }
            if isListing {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            } else if folderEntries.isEmpty {
                Text("No folders here.").foregroundStyle(.secondary)
            } else {
                ForEach(folderEntries) { e in
                    Button {
                        Task { await list(dir: e.path) }
                    } label: {
                        HStack {
                            PsycheLabel(e.name, icon: .navFiles, iconSize: 16)
                            Spacer()
                            PsycheIconView(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Button {
                    pathInput = displayPath
                    showPathEditor = true
                } label: {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(displayPath)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(.secondarySystemFill), in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                Button {
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    PsycheLabel("New Folder", icon: .folderPlus, iconSize: 17)
                        .labelStyle(.iconOnly)
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .disabled(isListing)
            }
            .textCase(nil)
        } footer: {
            Text("Browse to the folder where backups should be saved, then tap Save Here.")
        }
    }

    // MARK: - Actions

    /// Only directories are navigable when choosing where backups go.
    private var folderEntries: [DirEntry] { entries.filter(\.isDir) }

    private func binding(for key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private var requiredFieldsFilled: Bool {
        guard let b = backend, !displayName.trimmingCharacters(in: .whitespaces).isEmpty
        else { return false }
        return b.fields.allSatisfy { f in
            f.isOptional || !(values[f.key] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func defaultName(for b: RcloneBackendCatalog.Backend) -> String {
        var base = b.type
        var n = 1
        while RcloneRemoteStore.remote(named: base) != nil {
            n += 1
            base = "\(b.type)\(n)"
        }
        return base
    }

    /// Register the remote and prove it actually connects.
    private func connect() async {
        guard let b = backend else { return }
        isConnecting = true
        errorText = nil
        defer { isConnecting = false }

        let name = displayName.trimmingCharacters(in: .whitespaces)
        let secretKey = RcloneBackendCatalog.secretField(for: b.type)
        var params: [String: String] = [:]
        for f in b.fields where !f.isSecret {
            let v = (values[f.key] ?? "").trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { params[f.key] = v }
        }

        do {
            try RcloneRemoteStore.add(
                name: name, backend: b.type, params: params,
                secret: secretKey.flatMap { values[$0] }, path: "",
                allowInsecureTLS: allowInsecureTLS)
            await RcloneRemoteStore.syncToRcloneAndWait()

            guard let r = RcloneRemoteStore.remote(named: name) else { return }
            _ = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/list",
                                     ["fs": RcloneRemoteStore.fsSpec(for: r), "remote": ""])
            }.value

            guard picksFolder else {
                onAdded()
                dismiss()
                return
            }

            connectedRemote = r
            await list(dir: "")
        } catch {
            RcloneRemoteStore.remove(name: name)
            certificateRejected = isCertificateError(error) && !allowInsecureTLS
            errorText = friendlyError(error)
            logger.error("[Rclone] connect failed: \(error.localizedDescription)")
        }
    }

    private func list(dir: String) async {
        guard let r = connectedRemote else { return }
        isListing = true
        errorText = nil
        defer { isListing = false }
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/list",
                                     ["fs": RcloneRemoteStore.fsSpec(for: r), "remote": dir])
            }.value
            let list = (out["list"] as? [[String: Any]]) ?? []
            entries = list.compactMap { e in
                guard let name = e["Name"] as? String else { return nil }
                let child: String = {
                    if dir.isEmpty { return name }
                    if dir == "/" { return "/\(name)" }
                    return "\(dir)/\(name)"
                }()
                return DirEntry(name: name, path: child,
                                isDir: (e["IsDir"] as? Bool) ?? false)
            }
            .sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
            currentDir = dir
        } catch {
            errorText = friendlyError(error)
        }
    }

    /// Create a subdirectory in the folder currently being browsed.
    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        newFolderName = ""
        guard !name.isEmpty, let r = connectedRemote else { return }
        guard !name.contains("/") else {
            errorText = AppLocalized("A folder name can't contain “/”.")
            return
        }
        let path: String = {
            if currentDir.isEmpty { return name }
            if currentDir == "/" { return "/\(name)" }
            return "\(currentDir)/\(name)"
        }()
        errorText = nil
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/mkdir", [
                    "fs": RcloneRemoteStore.fsSpec(for: r), "remote": path,
                ])
            }.value
            await list(dir: path)
        } catch {
            errorText = friendlyError(error)
        }
    }

    private func saveHere() {
        guard var r = connectedRemote else { return }
        r.path = currentDir
        var all = RcloneRemoteStore.remotes
        if let i = all.firstIndex(where: { $0.name == r.name }) {
            all[i] = r
            RcloneRemoteStore.remotes = all
        }
        logger.info("[Rclone] destination saved: \(r.name):/\(currentDir)")
        onAdded()
        dismiss()
    }

    /// Leaving mid-flow must not strand a half-configured remote in the list.
    private func cancelAndDismiss() {
        if let r = connectedRemote, r.path.isEmpty {
            RcloneRemoteStore.remove(name: r.name)
        }
        dismiss()
    }

    /// Whether this failure was a TLS trust problem rather than a wrong address or password - those need
    /// different remedies.
    private func isCertificateError(_ error: Error) -> Bool {
        let raw = error.localizedDescription.lowercased()
        return raw.contains("certificate")
            || raw.contains("x509")
            || raw.contains("unknown authority")
            || raw.contains("tls")
    }

    /// rclone's errors are written for a terminal.
    static func normalizedInputPath(_ raw: String, isSFTP: Bool) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s == "~" { return "" }
        if s.hasPrefix("~/") { s = String(s.dropFirst(2)) }
        while s.count > 1 && s.hasSuffix("/") { s = String(s.dropLast()) }
        if isSFTP {
            return s == "/" ? "/" : s
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func friendlyError(_ error: Error) -> String {
        let raw = error.localizedDescription
        if raw.localizedCaseInsensitiveContains("x509")
            || raw.localizedCaseInsensitiveContains("unknown authority")
            || raw.localizedCaseInsensitiveContains("certificate") {
            return AppLocalized("Couldn't verify the server's security certificate.")
        }
        if raw.localizedCaseInsensitiveContains("authentication")
            || raw.localizedCaseInsensitiveContains("permission denied")
            || raw.localizedCaseInsensitiveContains("401") {
            return AppLocalized("Wrong username or password.")
        }
        if raw.localizedCaseInsensitiveContains("no such host")
            || raw.localizedCaseInsensitiveContains("connection refused")
            || raw.localizedCaseInsensitiveContains("timeout") {
            return AppLocalized("Couldn't reach the server. Check the address and that you're on the same network.")
        }
        return raw
    }

    private func keyboardType(_ k: RcloneBackendCatalog.Field.KeyboardKind) -> UIKeyboardType {
        switch k {
        case .url: return .URL
        case .numeric: return .numberPad
        case .email: return .emailAddress
        case .default: return .default
        }
    }
}
