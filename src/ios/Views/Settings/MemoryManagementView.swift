//
//  MemoryManagementView.swift
//  Psyche
//

import SwiftUI

struct MemoryManagementView: View {
    @State private var memoryFiles: [MemoryFileItem] = []
    @State private var forceSyncToast: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("cloudSync.v2.enabled") private var iCloudSyncEnabled: Bool = false
    /// Global default for whether a NEW session starts with memory enabled.
    @AppStorage("memory.global.enabled") private var memoryGlobalEnabled: Bool = true

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection(footer: "settings_memory_global_enabled_footer") {
                Toggle(AppLocalized("settings_memory_global_enabled"), isOn: $memoryGlobalEnabled)
                    .tint(.green)
                    .settingsNovaControlRow()
            }

            if !memoryFiles.isEmpty {
                PsycheSettingsNovaSection {
                    ForEach(memoryFiles) { file in
                        if file.id != memoryFiles.first?.id {
                            PsycheSettingsNovaDivider()
                        }
                        HStack(spacing: 0) {
                            NavigationLink {
                                MemoryFileEditView(fileName: file.name, isGlobal: file.isGlobal)
                            } label: {
                                memoryRow(file)
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                            if !file.isGlobal {
                                SettingsNovaRowMenu(title: "Actions for \(file.name)") {
                                    Button("Delete", role: .destructive) {
                                        deleteFile(file)
                                    }
                                }
                                .padding(.trailing, PsycheSpacing.sm)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Global Shared Memory")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsForceSync {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            if #available(iOS 17.0, *) {
                                Task { await forceSyncMemory() }
                            }
                        } label: {
                            PsycheLabel(AppLocalized("Force iCloud Sync"), icon: .cloudSync)
                        }
                    } label: {
                        PsycheIconView(.ellipsisCircle, size: 22)
                            .foregroundStyle(PsycheColors.iconPrimary)
                            .accessibilityLabel(Text("More options"))
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if let msg = forceSyncToast {
                Text(msg)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .padding(.top, PsycheSpacing.sm)
                    .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: forceSyncToast)
        .onAppear { loadFiles() }
        .onReceive(NotificationCenter.default.publisher(for: .memoryFilesDidChange)) { _ in
            loadFiles()
        }
    }

    /// Force sync needs iOS 17 (`forceSyncMemory`); on iOS 16 the menu stays hidden.
    private var showsForceSync: Bool {
        guard #available(iOS 17.0, *) else { return false }
        return iCloudSyncEnabled
    }

    @available(iOS 17.0, *)
    private func forceSyncMemory() async {
        let count = await ForceSyncHelper.markMemoryDirty()
        await ForceSyncHelper.bidirectionalSync(
            recordTypes: ["MemoryGlobalV2", "MemoryDailyV2"])
        forceSyncToast = AppLocalized("Synced \(count) memory files")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            forceSyncToast = nil
        }
    }

    private func loadFiles() {
        let fm = FileManager.default
        let memDir = AIChatViewModel.psycheMemoryPersistentDir
        try? fm.createDirectory(at: memDir, withIntermediateDirectories: true)

        let globalURL = memDir.appendingPathComponent("GLOBAL.md")
        var items: [MemoryFileItem] = []

        let globalModDate = (try? fm.attributesOfItem(atPath: globalURL.path)[.modificationDate] as? Date) ?? Date()
        let globalContent = (try? String(contentsOf: globalURL, encoding: .utf8)) ?? ""
        let globalPreview = firstMemoryLine(from: globalContent)
        let globalSize = (try? fm.attributesOfItem(atPath: globalURL.path)[.size] as? Int) ?? 0
        items.append(MemoryFileItem(name: "GLOBAL.md", isGlobal: true, modifiedDate: formatDate(globalModDate), fileSize: formatFileSize(globalSize), preview: globalPreview))

        if let files = try? fm.contentsOfDirectory(at: memDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            let dailyFiles = files
                .filter { $0.pathExtension == "md" && $0.lastPathComponent != "GLOBAL.md" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }

            for url in dailyFiles {
                let name = url.lastPathComponent
                let modDate = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let preview = firstMemoryLine(from: content)
                items.append(MemoryFileItem(name: name, isGlobal: false, modifiedDate: formatDate(modDate), fileSize: formatFileSize(size), preview: preview))
            }
        }

        memoryFiles = items
    }

    private func memoryRow(_ file: MemoryFileItem) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(file.name)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text([file.modifiedDate, file.fileSize].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                if !file.preview.isEmpty {
                    Text(file.preview)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            SettingsNovaDisclosure()
        }
        .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
    }

    private func deleteFile(_ file: MemoryFileItem) {
        guard !file.isGlobal else { return }
        let url = AIChatViewModel.psycheMemoryPersistentDir.appendingPathComponent(file.name)
        try? FileManager.default.removeItem(at: url)
        loadFiles()
    }

    private func firstMemoryLine(from content: String) -> String {
        let line = content
            .components(separatedBy: "\n")
            .first { !$0.hasPrefix("<!--") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return String((line ?? "").prefix(100))
    }

    private func formatFileSize(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    private func formatDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: date)
    }
}

// MARK: - Data Model

private struct MemoryFileItem: Identifiable {
    let name: String
    let isGlobal: Bool
    let modifiedDate: String
    let fileSize: String
    let preview: String
    var id: String { name }
}

// MARK: - Memory File Edit View

private struct MemoryFileEditView: View {
    let fileName: String
    let isGlobal: Bool
    @State private var content: String = ""
    @State private var hasChanges = false
    @State private var saveError: String?
    /// One-shot suppression flag so `content = …` driven by external refreshes (onAppear / inbound sync)
    /// does not trip the `onChange { hasChanges = true }` and leave the Save button stuck.
    @State private var suppressNextChange = false

    private var fileURL: URL {
        AIChatViewModel.psycheMemoryPersistentDir.appendingPathComponent(fileName)
    }

    var body: some View {
        VStack(spacing: 0) {
            if isGlobal {
                Text("Persistent instructions and preferences visible to the agent in every session. You can edit it here, or just ask the agent to help organize and update this memory.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            if let saveError {
                Text(saveError)
                    .foregroundStyle(.red)
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }

            TextEditor(text: $content)
                .font(PsycheTypography.code)
                .foregroundStyle(PsycheColors.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: content) { _ in
                    if suppressNextChange {
                        suppressNextChange = false
                    } else {
                        hasChanges = true
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { save() }
            }
        }
        .onAppear {
            let fm = FileManager.default
            let exists = fm.fileExists(atPath: fileURL.path)
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let sz = (attrs?[.size] as? Int) ?? -1
            let raw = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            AppLogger(category: "MemoryEdit").info("[MemoryEdit] onAppear file=\(fileName) isGlobal=\(isGlobal) exists=\(exists) bytes=\(sz) contentChars=\(raw.count) path=\(fileURL.path)")
            suppressNextChange = true
            content = raw
            hasChanges = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .memoryFilesDidChange)) { _ in
            guard !hasChanges else { return }
            let fresh = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            if fresh != content {
                suppressNextChange = true
                content = fresh
            }
        }
    }

    private func save() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AIChatViewModel.psycheMemoryPersistentDir, withIntermediateDirectories: true)
        do {
            try content.data(using: .utf8)?.write(to: fileURL)
            hasChanges = false
            saveError = nil
            PsycheToast.show(AppLocalized("Saved"))
            if isGlobal {
                Task {
                    await ChatStore.shared.markDirty(recordType: "MemoryGlobalV2",
                                                     recordId: "memory-global")
                }
            } else {
                let stem = (fileName as NSString).deletingPathExtension
                Task {
                    await ChatStore.shared.markDirty(recordType: "MemoryDailyV2",
                                                     recordId: stem)
                }
            }
            NotificationCenter.default.post(name: .memoryFilesDidChange, object: nil)
        } catch {
            saveError = error.localizedDescription
        }
    }
}

extension Notification.Name {
    /// Posted after a memory file (GLOBAL.md or daily log) is written locally - either by the user editing
    /// in MemoryManagementView, by memory_write tool, or by an inbound iCloud sync merge.
    static let memoryFilesDidChange = Notification.Name("com.psyche.app.memoryFilesDidChange")
}
