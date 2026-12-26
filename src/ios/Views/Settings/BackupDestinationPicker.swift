import SwiftUI

private let logger = AppLogger(category: "Backup")

/// Choose where backups go.
///
/// Replaces the earlier pair of buttons ("Add Folder…" / "Add Server…"), which
/// asked the user to pick a MECHANISM before they knew what was on offer — and
/// hid servers they had already configured behind the wrong one of the two.
///
/// This shows, in one place:
///   1. servers already set up — the common case is reusing one, not making
///      another
///   2. add a new server (SMB / WebDAV / SFTP / S3 / FTP)
///   3. add a local or Files-connected folder
///
/// Saved servers come first deliberately: someone who typed in a NAS address
/// once should not have to re-enter it to point a second backup at it.
struct BackupDestinationPicker: View {

    /// Called after anything is added or selected, so the caller can refresh.
    var onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var remotes: [RcloneRemoteStore.Remote] = []
    @State private var folders: [MountedFolderEntry] = []
    @State private var showAddServer = false
    @State private var showFolderPicker = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                if !remotes.isEmpty || !folders.isEmpty {
                    savedSection
                }
                addSection

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    .listSectionSeparator(.hidden)
                    .settingsOutlinedListRows()
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Backup Destination")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddServer) {
                RcloneAddServerView {
                    reload()
                    onChanged()
                }
                .psycheSettingsScope()
            }
            .sheet(isPresented: $showFolderPicker) {
                BackupFolderPicker { url in
                    do {
                        _ = try BackupDestinations.addDestination(pickedURL: url)
                        reload()
                        onChanged()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            }
            .onAppear(perform: reload)
        }
    }

    // MARK: - Already configured

    private var savedSection: some View {
        Section {
            ForEach(remotes) { r in
                Toggle(isOn: Binding(
                    get: { r.enabled },
                    set: { on in
                        RcloneRemoteStore.setEnabled(r.name, on)
                        reload()
                        onChanged()
                    }
                )) {
                    NavigationLink {
                        BackupDestinationDetailView(target: .remote(r)) {
                            reload()
                            onChanged()
                        }
                        .psycheSettingsScope()
                    } label: {
                        HStack(spacing: 12) {
                            icon(RcloneBackendCatalog.backend(for: r.backend)?.icon
                                 ?? "externaldrive.connected.to.line.below", .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name)
                                Text("\(r.backend.uppercased()) · /\(r.path)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        RcloneRemoteStore.remove(name: r.name)
                        reload()
                        onChanged()
                    } label: {
                        PsycheLabel("Remove", icon: .trash)
                    }
                }
            }

            ForEach(folders) { f in
                Toggle(isOn: Binding(
                    get: { BackupDestinations.isSelected(f.id) },
                    set: { on in
                        BackupDestinations.toggle(f.id, on: on)
                        reload()
                        onChanged()
                    }
                )) {
                    NavigationLink {
                        BackupDestinationDetailView(target: .folder(f)) {
                            reload()
                            onChanged()
                        }
                        .psycheSettingsScope()
                    } label: {
                        HStack(spacing: 12) {
                            icon("folder.fill", .indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name)
                                Text(f.sourceDisplayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    // Drops it from the destination list only — the mount
                    // itself may also be in use by the agent, and removing
                    // that from a backup screen would be a surprise.
                    Button(role: .destructive) {
                        BackupDestinations.forget(f.id)
                        reload()
                        onChanged()
                    } label: {
                        PsycheLabel("Remove", icon: .trash)
                    }
                }
            }
        } header: {
            Text("Saved Destinations")
                .settingsSectionHeading()
        } footer: {
            Text("Backups are copied to the enabled destinations. Tap for details, or swipe to remove.")
                .settingsSectionFooter()
        }
        .listSectionSeparator(.hidden)
        .settingsOutlinedListRows()
    }

    // MARK: - Adding

    private var addSection: some View {
        Section {
            Button {
                showAddServer = true
            } label: {
                HStack(spacing: 12) {
                    icon("network", .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add Server…").foregroundStyle(.primary)
                        Text("SMB, WebDAV, SFTP, S3, FTP")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Button {
                showFolderPicker = true
            } label: {
                HStack(spacing: 12) {
                    icon("folder.badge.plus", .indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add Folder…").foregroundStyle(.primary)
                        // Names both cases, because "folder" alone reads as
                        // on-device only and hides the more useful half.
                        Text("On this iPhone, iCloud Drive, or a server connected in Files")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Add New")
                .settingsSectionHeading()
        }
        .listSectionSeparator(.hidden)
        .settingsOutlinedListRows()
    }

    // MARK: - Helpers

    private func icon(_ name: String, _ colour: Color) -> some View {
        BackupActionIcon(systemName: name, tint: colour)
    }

    private func reload() {
        remotes = RcloneRemoteStore.remotes
        folders = BackupDestinations.eligibleFolders
        errorText = nil
    }
}
