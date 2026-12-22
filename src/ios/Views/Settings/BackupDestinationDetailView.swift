import SwiftUI

private let logger = AppLogger(category: "Backup")

/// Details of one backup destination.
struct BackupDestinationDetailView: View {

    enum Target {
        case remote(RcloneRemoteStore.Remote)
        case folder(MountedFolderEntry)
    }

    let target: Target
    var onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var isTesting = false
    @State private var testResult: String?
    @State private var testOK = false
    @State private var packages: [RcloneTransfer.RemotePackage] = []
    @State private var isLoadingPackages = false
    /// Live copy of the remote, so edits are reflected without leaving.
    @State private var edited: RcloneRemoteStore.Remote?
    @State private var showRename = false
    @State private var draftName = ""
    @State private var showFolderBrowser = false
    @State private var showDeleteConfirm = false
    @State private var showConnectionEditor = false
    @State private var errorText: String?
    /// Package awaiting delete confirmation.
    @State private var pendingDelete: RcloneTransfer.RemotePackage?
    @State private var isDeleting = false

    /// The folder equivalent of `pendingDelete`, and separate from it because the two lists hold different
    /// types - a server package is an `RcloneTransfer.RemotePackage` addressed through rclone.
    @State private var pendingFolderDelete: BackupDestinations.FoundPackage?
    /// Packages in the folder destination.
    @State private var folderPackages: [BackupDestinations.FoundPackage] = []

    var body: some View {
        Form {
            switch target {
            case .remote(let r): remoteSections(r)
            case .folder(let f): folderSections(f)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename Destination", isPresented: $showRename) {
            TextField("Name", text: $draftName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let r = activeRemote { rename(r) } }
        } message: {
            Text("Letters, numbers, - and _ only.")
        }
        .sheet(isPresented: $showConnectionEditor) {
            if let r = activeRemote {
                RcloneConnectionEditor(remote: r) { updated in
                    showConnectionEditor = false
                    edited = updated
                    onChanged()
                }
            }
        }
        .sheet(isPresented: $showFolderBrowser) {
            if let r = activeRemote {
                RcloneFolderBrowser(remote: r) { newPath in
                    showFolderBrowser = false
                    applyPath(r, newPath)
                }
            }
        }
        .confirmationDialog("Remove this destination?",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let r = activeRemote {
                    RcloneRemoteStore.remove(name: r.name)
                    onChanged()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Backups already on the server are not deleted.")
        }
        .alert(item: $pendingDelete) { pkg in
            Alert(
                title: Text(AppLocalized("Delete this backup file?")),
                message: Text(String(
                    format: AppLocalized("“%1$@” (%2$@) will be permanently deleted from this server. There is no trash to recover it from, and any data only in this backup will be lost. This cannot be undone."),
                    pkg.displayName,
                    ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file))),
                primaryButton: .destructive(Text(AppLocalized("Delete Backup"))) {
                    Task { await deletePackage(pkg) }
                },
                secondaryButton: .cancel(Text(AppLocalized("Cancel")))
            )
        }
        .alert(item: $pendingFolderDelete) { pkg in
            Alert(
                title: Text(AppLocalized("Delete this backup file?")),
                message: Text(String(
                    format: AppLocalized("“%1$@” (%2$@) will be permanently deleted from this folder. There is no trash to recover it from, and any data only in this backup will be lost. This cannot be undone."),
                    pkg.url.lastPathComponent,
                    ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file))),
                primaryButton: .destructive(Text(AppLocalized("Delete Backup"))) {
                    Task { await deleteFolderPackage(pkg) }
                },
                secondaryButton: .cancel(Text(AppLocalized("Cancel")))
            )
        }
    }

    /// Remove one package from the server, then refresh so the list reflects the server rather than our
    /// assumption.
    private func deletePackage(_ pkg: RcloneTransfer.RemotePackage) async {
        guard let r = activeRemote else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            await RcloneRemoteStore.syncToRcloneAndWait()
            try await Task.detached(priority: .utility) {
                try RcloneTransfer.deletePackage(pkg, from: r)
            }.value
            await loadPackages(r)
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// List the packages in a folder destination.
    private func loadFolderPackages(_ f: MountedFolderEntry) async {
        let id = f.id
        folderPackages = await Task.detached(priority: .userInitiated) {
            BackupDestinations.listPackages(folderId: id)
        }.value
    }

    /// Delete one package from a folder destination.
    private func deleteFolderPackage(_ pkg: BackupDestinations.FoundPackage) async {
        guard case .folder(let f) = target else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            let url = pkg.url
            try await Task.detached(priority: .utility) {
                try MountedFolderCoordinator.remove(at: url)
            }.value
            await loadFolderPackages(f)
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// The remote as it currently stands - the edited copy once something has been changed, otherwise the
    /// one this view was opened with.
    private var activeRemote: RcloneRemoteStore.Remote? {
        if let edited { return edited }
        if case .remote(let r) = target { return r }
        return nil
    }

    private var title: String {
        switch target {
        case .remote(let r): return r.name
        case .folder(let f): return f.name
        }
    }

    // MARK: - Server

    @ViewBuilder
    private func remoteSections(_ r: RcloneRemoteStore.Remote) -> some View {
        let current = edited ?? r
        Section {
            LabeledContent("Type",
                           value: RcloneBackendCatalog.backend(for: current.backend)?.title
                           ?? current.backend.uppercased())
            Button {
                draftName = current.name
                showRename = true
            } label: {
                LabeledContent("Name") {
                    HStack(spacing: 6) {
                        Text(current.name).foregroundStyle(.secondary)
                        PsycheIconView(systemName: "chevron.right")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                showFolderBrowser = true
            } label: {
                LabeledContent("Backup folder") {
                    HStack(spacing: 6) {
                        Text(current.path.isEmpty ? "/" : "/\(current.path)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        PsycheIconView(systemName: "chevron.right")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            ForEach(current.params.sorted(by: { $0.key < $1.key })
                        .filter { isShownField($0.key, backend: current.backend) },
                    id: \.key) { k, v in
                LabeledContent(fieldLabel(k, backend: current.backend), value: v)
            }
            LabeledContent("Added", value: current.createdAt.formatted(date: .abbreviated,
                                                                       time: .shortened))

            Button {
                showConnectionEditor = true
            } label: {
                Label {
                    Text("Edit Connection…")
                } icon: {
                    BackupActionIcon(systemName: "pencil", tint: .blue)
                }
            }
        } header: {
            Text("Configuration")
        } footer: {
            Text("Tap the name or folder to change them, or edit the connection to change the address and password.")
        }

        if let errorText {
            Section {
                Text(errorText).font(.footnote).foregroundStyle(.red)
            }
        }

        Section {
            Button {
                Task { await test(r) }
            } label: {
                HStack {
                    Label {
                        Text("Test Connection")
                    } icon: {
                        BackupActionIcon(systemName: "bolt.fill", tint: .green)
                    }
                    Spacer(minLength: 8)
                    if isTesting {
                        ProgressView()
                    } else if testOK, let testResult {
                        Text(testResult)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }
            }
            .disabled(isTesting)

            if !testOK, let testResult {
                PsycheLabel(testResult, icon: .warningFilled, iconSize: 14)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label {
                    Text("Remove Destination")
                } icon: {
                    BackupActionIcon(systemName: "trash.fill", tint: .red)
                }
            }
        } footer: {
            Text("Removing forgets this server and its password on this iPhone. Backups already stored on the server are left untouched.")
        }

        Section {
            if isLoadingPackages {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            } else if packages.isEmpty {
                Text("No backups found here yet.").foregroundStyle(.secondary)
            } else {
                ForEach(packages) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.displayName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(detail(for: p))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = p
                        } label: {
                            PsycheLabel(AppLocalized("Delete"), icon: .trash)
                        }
                    }
                }
            }
        } header: {
            Text("Backups Stored Here")
        } footer: {
            if !packages.isEmpty {
                Text("Swipe a backup left to delete it. Deleted backup files cannot be recovered.")
            }
        }

        .task { await loadPackages(r) }
    }

    private func rename(_ r: RcloneRemoteStore.Remote) {
        errorText = nil
        do {
            edited = try RcloneRemoteStore.update(name: r.name, newName: draftName)
            onChanged()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func applyPath(_ r: RcloneRemoteStore.Remote, _ path: String) {
        errorText = nil
        do {
            edited = try RcloneRemoteStore.update(name: r.name, newPath: path)
            onChanged()
            Task { await loadPackages(edited ?? r) }
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: - Folder

    @ViewBuilder
    private func folderSections(_ f: MountedFolderEntry) -> some View {
        Section {
            LabeledContent("Source", value: f.sourceDisplayName)
            LabeledContent("Can save backups",
                           value: f.effectiveWritable ? AppLocalized("Yes")
                                                      : AppLocalized("No"))
            LabeledContent("Added", value: f.createdAt.formatted(date: .abbreviated,
                                                                 time: .shortened))
        } header: {
            Text("Configuration")
        } footer: {
            Text("Folders come from the Files app — on this iPhone, iCloud Drive, or a connected server.")
        }

        Section {
            if folderPackages.isEmpty {
                Text("No backups found here yet.").foregroundStyle(.secondary)
            } else {
                ForEach(folderPackages) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(ByteCountFormatter.string(fromByteCount: p.size, countStyle: .file)) · \(p.modified.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingFolderDelete = p
                        } label: {
                            PsycheLabel(AppLocalized("Delete"), icon: .trash)
                        }
                    }
                }
            }
        } header: {
            Text("Backups Stored Here")
        } footer: {
            if !folderPackages.isEmpty {
                Text("Swipe a backup left to delete it. Deleted backup files cannot be recovered.")
            }
        }
        .task(id: f.id) { await loadFolderPackages(f) }
    }

    // MARK: - Actions

    private func test(_ r: RcloneRemoteStore.Remote) async {
        isTesting = true
        testResult = nil
        defer { isTesting = false }
        await RcloneRemoteStore.syncToRcloneAndWait()
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/list",
                                     ["fs": RcloneRemoteStore.fsSpec(for: r),
                                      "remote": r.path])
            }.value
            testOK = true
            testResult = AppLocalized("Connected.")
        } catch {
            testOK = false
            testResult = error.localizedDescription
        }
    }

    private func loadPackages(_ r: RcloneRemoteStore.Remote) async {
        isLoadingPackages = true
        defer { isLoadingPackages = false }
        await RcloneRemoteStore.syncToRcloneAndWait()
        packages = (try? await Task.detached(priority: .utility) {
            try RcloneTransfer.listPackages(remote: r)
        }.value) ?? []
    }

    private func detail(for p: RcloneTransfer.RemotePackage) -> String {
        let size = ByteCountFormatter.string(fromByteCount: p.size, countStyle: .file)
        var parts = [size]
        if let m = p.modified {
            parts.append(m.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }

    /// rclone's parameter names are terse; show the label the user actually saw when adding the server.
    private func fieldLabel(_ key: String, backend: String) -> String {
        RcloneBackendCatalog.backend(for: backend)?
            .fields.first { $0.key == key }?.label ?? key
    }

    /// Whether a stored param still corresponds to a field of this backend.
    private func isShownField(_ key: String, backend: String) -> Bool {
        RcloneBackendCatalog.backend(for: backend)?
            .fields.contains { $0.key == key } ?? true
    }
}

// MARK: - Folder browser (re-pointing an existing destination)

/// Browse a configured remote and pick a different backup folder.
struct RcloneFolderBrowser: View {
    let remote: RcloneRemoteStore.Remote
    /// Show files alongside folders.
    var showsFiles: Bool = false
    var onPicked: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var currentDir = ""
    @State private var entries: [Entry] = []
    @State private var isListing = false
    @State private var errorText: String?
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    struct Entry: Identifiable {
        var id: String { path }
        let name: String
        let path: String
        let isDir: Bool
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !currentDir.isEmpty {
                        Button {
                            let parent = (currentDir as NSString).deletingLastPathComponent
                            Task { await list(parent == "." ? "" : parent) }
                        } label: {
                            PsycheLabel("Up one level", icon: .arrowUpLeft, iconSize: 16)
                        }
                    }
                    if isListing {
                        HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                    } else if visibleEntries.isEmpty {
                        Text(showsFiles ? "This folder is empty."
                                        : "No folders here.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(visibleEntries) { e in
                            if e.isDir {
                                Button {
                                    Task { await list(e.path) }
                                } label: {
                                    HStack {
                                        PsycheLabel(e.name, icon: .navFiles, iconSize: 16)
                                        Spacer()
                                        PsycheIconView(.chevronRight, size: 11)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            } else {
                                Label(e.name, image: PsycheFileTypeIcon.doc.rawValue)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(currentDir.isEmpty ? "/" : "/\(currentDir)")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(.secondarySystemFill), in: Capsule())
                        }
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
                }

            }
            .backupHUD($errorText)
            .navigationTitle("Backup Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Here") { onPicked(currentDir) }
                        .disabled(isListing)
                }
            }
            .alert("New Folder", isPresented: $showNewFolder) {
                TextField("Folder name", text: $newFolderName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { newFolderName = "" }
                Button("Create") { Task { await createFolder() } }
            } message: {
                Text("Created inside \(currentDir.isEmpty ? "/" : "/" + currentDir).")
            }
            .task { await list(remote.path) }
        }
    }

    /// Folders first; files only when the caller asked for them.
    private var visibleEntries: [Entry] {
        showsFiles ? entries : entries.filter(\.isDir)
    }

    private func list(_ dir: String) async {
        isListing = true
        errorText = nil
        defer { isListing = false }
        let r = remote
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/list",
                                     ["fs": RcloneRemoteStore.fsSpec(for: r), "remote": dir])
            }.value
            entries = ((out["list"] as? [[String: Any]]) ?? []).compactMap { e in
                guard let name = e["Name"] as? String else { return nil }
                return Entry(name: name,
                             path: dir.isEmpty ? name : "\(dir)/\(name)",
                             isDir: (e["IsDir"] as? Bool) ?? false)
            }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
            currentDir = dir
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        newFolderName = ""
        guard !name.isEmpty else { return }
        guard !name.contains("/") else {
            errorText = AppLocalized("A folder name can't contain “/”.")
            return
        }
        guard !(remote.backend == "smb" && currentDir.isEmpty) else {
            errorText = AppLocalized("New folders go inside a shared folder. Open one first, then add a folder in it.")
            return
        }
        let path = currentDir.isEmpty ? name : "\(currentDir)/\(name)"
        let r = remote
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/mkdir", [
                    "fs": RcloneRemoteStore.fsSpec(for: r), "remote": path,
                ])
            }.value
            await list(path)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Connection editor

/// Edit an existing server's address and password.
struct RcloneConnectionEditor: View {
    let remote: RcloneRemoteStore.Remote
    var onSaved: (RcloneRemoteStore.Remote?) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var values: [String: String] = [:]
    @State private var secret = ""
    @State private var clearSecret = false
    @State private var isTesting = false
    @State private var errorText: String?

    private var backend: RcloneBackendCatalog.Backend? {
        RcloneBackendCatalog.backend(for: remote.backend)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let b = backend {
                    Section {
                        ForEach(b.fields.filter { !$0.isSecret }) { f in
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
                                TextField(f.placeholder.isEmpty ? f.label : f.placeholder,
                                          text: binding(for: f.key))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .keyboardType(keyboardType(f.keyboard))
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
                    }

                    if b.fields.contains(where: \.isSecret) {
                        Section {
                            SecureField("New password", text: $secret)
                                .textContentType(.password)
                                .disabled(clearSecret)
                            Toggle("No password (anonymous)", isOn: $clearSecret.animation())
                        } header: {
                            Text("Password")
                        } footer: {
                            Text(clearSecret
                                 ? "The stored password will be removed."
                                 : "Leave blank to keep the current password.")
                        }
                    }
                }

                if let errorText {
                    Section {
                        Text(errorText).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Edit Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isTesting {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                    }
                }
            }
            .onAppear { values = remote.params }
        }
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    /// Apply, then verify.
    private func save() async {
        isTesting = true
        errorText = nil
        defer { isTesting = false }

        let previousParams = remote.params
        do {
            let updated = try RcloneRemoteStore.update(
                name: remote.name,
                newParams: values,
                newSecret: clearSecret ? "" : (secret.isEmpty ? nil : secret))
            guard let updated else { dismiss(); return }

            _ = try await Task.detached(priority: .userInitiated) {
                try RcloneBridge.rpc("operations/list", [
                    "fs": RcloneRemoteStore.fsSpec(for: updated),
                    "remote": updated.path,
                ])
            }.value
            onSaved(updated)
            dismiss()
        } catch {
            _ = try? RcloneRemoteStore.update(name: remote.name, newParams: previousParams)
            errorText = AppLocalized("Couldn't connect with these settings, so they weren't saved. \(error.localizedDescription)")
        }
    }

    private func keyboardType(_ k: RcloneBackendCatalog.Field.KeyboardKind) -> UIKeyboardType {
        switch k {
        case .default: return .default
        case .url: return .URL
        case .numeric: return .numberPad
        case .email: return .emailAddress
        }
    }
}
