import SwiftUI
import WebKit

// MARK: - View Model

private let storageLogger = AppLogger(category: "Storage")

class StorageManagementViewModel: ObservableObject {
    /// A top-level session with its hidden agent children folded in (their ids, for cascading "clear
    /// files").
    typealias SessionStorage = SessionStorageLedger.Row

    /// What a clear/delete on the Sessions list did.
    enum SessionAction { case clearFiles, delete }
    struct ActionResult: Equatable {
        var action: SessionAction
        var sessionCount: Int
        var freedBytes: Int64
    }

    @Published var shellContainerSize: Int64 = 0
    @Published var chatDatabaseSize: Int64 = 0
    @Published var logsAndCachesSize: Int64 = 0
    @Published var temporarySize: Int64 = 0
    @Published var orphanedSessionSize: Int64 = 0
    /// Everything under PsycheChat/psyche that is not a session's directory: skills, memory, shared files,
    /// loose files.
    @Published var sharedDataSize: Int64 = 0
    @Published var staleRootfsSize: Int64 = 0
    @Published var otherSize: Int64 = 0
    @Published var containerTotalSize: Int64 = 0
    /// Per-session sizes from the last full scan, kept current by re-measuring only what an action touched.
    @Published private(set) var ledger = SessionStorageLedger()
    @Published var isLoading = true
    /// Rows a clear/delete is working on; the list disables them meanwhile.
    @Published private(set) var processingIds: Set<String> = []
    /// Set once the first full scan starts.
    private(set) var hasLoaded = false

    var sessions: [SessionStorage] { ledger.rows }

    private let fm = FileManager.default
    private let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        f.countStyle = .file
        return f
    }()

    func format(_ bytes: Int64) -> String {
        formatter.string(fromByteCount: bytes)
    }

    var totalSessionSize: Int64 { ledger.totalBytes }

    // MARK: - Scanning

    /// One file's contribution, in the same units iOS Settings uses.
    private func allocatedSize(_ values: URLResourceValues?) -> Int64 {
        if let a = values?.totalFileAllocatedSize { return Int64(a) }
        if let a = values?.fileAllocatedSize { return Int64(a) }
        if let s = values?.fileSize { return Int64(s) }
        return 0
    }

    private static let sizeKeys: [URLResourceKey] = [
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]

    /// Every non-directory entry under `root`, as (path relative to `root`, allocated bytes).
    private func entries(under root: URL) -> [(rel: String, size: Int64)] {
        var out: [(rel: String, size: Int64)] = []
        var stack: [(dir: URL, prefix: String)] = [(root, "")]
        while let (dir, prefix) = stack.popLast() {
            let kids = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: Self.sizeKeys,
                options: []
            )) ?? []
            for kid in kids {
                let name = kid.lastPathComponent
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                let v = try? kid.resourceValues(forKeys: Set(Self.sizeKeys))
                if v?.isDirectory == true, v?.isSymbolicLink != true {
                    stack.append((kid, rel))
                } else {
                    out.append((rel, allocatedSize(v)))
                }
            }
        }
        return out
    }

    @Published var isClearingLogsAndCaches = false

    /// "Logs & Caches" used to be display-only: users could see it grow but had nothing on this screen to
    /// reclaim it.
    @MainActor
    func clearLogsAndCaches() async {
        guard !isClearingLogsAndCaches else { return }
        isClearingLogsAndCaches = true
        defer { isClearingLogsAndCaches = false }

        LoggingManager.shared.deleteAllLogs()
        URLCache.shared.removeAllCachedResponses()
        await WKWebsiteDataStore.default().removeData(
            ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeFetchCache],
            modifiedSince: .distantPast)
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let children = (try? fm.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? []
            for url in children where url.lastPathComponent.hasPrefix("com.psyche.app.") {
                try? fm.removeItem(at: url)
            }
        }.value
        load()
    }

    /// The page's `onAppear` entry: a full scan the first time only. `onAppear` also fires when a pushed
    /// session detail page is popped, and each of those used to rescan the whole container.
    func loadIfNeeded() {
        guard !hasLoaded else { return }
        load()
    }

    /// Full scan of the container.
    @discardableResult
    func load() -> Task<Void, Never> {
        hasLoaded = true
        isLoading = true
        return Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let started = Date()

            let libraryURL = self.fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
            let documentsURL = self.fm.urls(for: .documentDirectory, in: .userDomainMask).first!
            let tmpURL = self.fm.temporaryDirectory

            let chatSessions = await ChatStore.shared.listSessions()
            let sessionIds = Set(chatSessions.map(\.id))
            let parentOf: [String: String] = Dictionary(uniqueKeysWithValues:
                chatSessions.compactMap { s in s.parentSessionId.flatMap { p in p.isEmpty ? nil : (s.id, p) } })

            var shell: Int64 = 0
            var staleRootfs: Int64 = 0
            var db: Int64 = 0
            var logsCaches: Int64 = 0
            var tmpTotal: Int64 = 0
            var orphaned: Int64 = 0
            var sharedData: Int64 = 0
            var psycheSizes: [String: Int64] = [:]
            var total: Int64 = 0

            for (rel, size) in self.entries(under: documentsURL) {
                total += size
                if rel.hasPrefix("alpine-rootfs/") || rel == "alpine-rootfs" {
                    shell += size
                } else if rel.hasPrefix(".alpine-rootfs-broken-") {
                    staleRootfs += size
                }
            }

            for (rel, size) in self.entries(under: libraryURL) {
                total += size
                if rel.hasPrefix("PsycheChat/psyche/") {
                    let parts = rel.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
                    guard parts.count >= 3 else { continue }
                    let sid = String(parts[2])
                    if sessionIds.contains(sid) {
                        psycheSizes[sid, default: 0] += size
                    } else if SessionStorageCleanup.isOrphanDirectoryName(sid, knownSessionIds: sessionIds) {
                        orphaned += size
                    } else {
                        sharedData += size
                    }
                } else if rel.hasPrefix("PsycheChat/psyche.db") {
                    db += size
                } else if rel.hasPrefix("Logs/") || rel.hasPrefix("Caches/") {
                    logsCaches += size
                }
            }

            for (_, size) in self.entries(under: tmpURL) {
                total += size
                tmpTotal += size
            }

            let rolledUp = SessionTree.aggregateOntoRoots(psycheSizes, parentOf: parentOf)
            var childrenOf: [String: [String]] = [:]
            for (c, p) in parentOf { childrenOf[p, default: []].append(c) }
            let rows: [SessionStorage] = chatSessions
                .filter { !$0.isChild }
                .map { session in
                    SessionStorage(
                        id: session.id,
                        title: session.title,
                        psycheSize: rolledUp[session.id] ?? 0,
                        descendantIds: Array(SessionTree.withDescendants([session.id]) { childrenOf[$0] ?? [] }.dropFirst())
                    )
                }
            let ledger = SessionStorageLedger(rows: rows, directoryBytes: psycheSizes)

            let sessionsTotal = psycheSizes.values.reduce(0, +)
            let classified = shell + staleRootfs + db + logsCaches + tmpTotal + orphaned + sharedData + sessionsTotal
            let other = max(0, total - classified)

            let finalShell = shell, finalStale = staleRootfs, finalDB = db
            let finalLogs = logsCaches, finalTmp = tmpTotal, finalOrphaned = orphaned
            let finalShared = sharedData
            let finalTotal = total
            storageLogger.info("📦 [Storage] full scan: \(rows.count) sessions, \(finalTotal) bytes in \(Int(Date().timeIntervalSince(started) * 1000))ms")

            await MainActor.run {
                self.shellContainerSize = finalShell
                self.staleRootfsSize = finalStale
                self.chatDatabaseSize = finalDB
                self.logsAndCachesSize = finalLogs
                self.temporarySize = finalTmp
                self.orphanedSessionSize = finalOrphaned
                self.sharedDataSize = finalShared
                self.otherSize = other
                self.containerTotalSize = finalTotal
                self.ledger = ledger
                self.isLoading = false
            }
        }
    }

    // MARK: - Session actions ([T-storage-session-cache])

    private var psycheBaseURL: URL {
        fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat/psyche", isDirectory: true)
    }

    /// Allocated bytes under one session directory, counted exactly as the full scan counts them, so an
    /// incremental update and a rescan agree.
    private func directorySize(_ sessionId: String) -> Int64 {
        entries(under: SessionStorageCleanup.directory(for: sessionId, psycheBase: psycheBaseURL))
            .reduce(0) { $0 + $1.size }
    }

    /// psyche.db with its -wal / -shm siblings, as the full scan buckets it.
    private func databaseSize() -> Int64 {
        let dir = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PsycheChat", isDirectory: true)
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Self.sizeKeys)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("psyche.db") }
            .reduce(0) { $0 + allocatedSize(try? $1.resourceValues(forKeys: Set(Self.sizeKeys))) }
    }

    /// Clear the files of, or delete, the sessions behind `rowIds`, then re-measure only their directories
    /// (and the database after a delete).
    @MainActor
    @discardableResult
    func perform(_ action: SessionAction, on rowIds: [String]) async -> ActionResult? {
        let ids = rowIds.filter { ledger.row($0) != nil && !processingIds.contains($0) }
        guard !ids.isEmpty, !isLoading else { return nil }
        processingIds.formUnion(ids)
        defer { processingIds.subtract(ids) }

        let directories = ledger.directoryIds(of: ids)
        let psycheBase = psycheBaseURL
        switch action {
        case .clearFiles:
            await Task.detached(priority: .userInitiated) {
                for sid in directories {
                    SessionStorageCleanup.removeSessionDirectory(sid, psycheBase: psycheBase)
                }
            }.value
        case .delete:
            await ContentView.tearDownForDeletion(Set(ids))
            for id in ids { await ChatStore.shared.deleteSession(id) }
            NotificationCenter.default.post(name: .sessionsDeletedElsewhere, object: nil, userInfo: ["ids": directories])
        }

        let started = Date()
        let measured = await Task.detached(priority: .userInitiated) { [weak self] () -> (sizes: [String: Int64], db: Int64?) in
            guard let self else { return ([:], nil) }
            var sizes: [String: Int64] = [:]
            for sid in directories { sizes[sid] = self.directorySize(sid) }
            return (sizes, action == .delete ? self.databaseSize() : nil)
        }.value

        let change = ledger.apply(remeasured: measured.sizes, rowIds: ids, removeRows: action == .delete)
        var totalDelta = change.fileDelta
        if let db = measured.db {
            totalDelta += db - chatDatabaseSize
            chatDatabaseSize = db
        }
        orphanedSessionSize += change.stranded
        containerTotalSize = max(0, containerTotalSize + totalDelta)
        storageLogger.info("📦 [Storage] incremental \(action == .delete ? "delete" : "clear"): \(ids.count) sessions, re-measured \(directories.count) dirs in \(Int(Date().timeIntervalSince(started) * 1000))ms, freed \(change.freed) bytes, total Δ \(totalDelta)")
        return ActionResult(action: action, sessionCount: ids.count, freedBytes: change.freed)
    }

    // MARK: - Orphaned session files ([T-storage-orphan-cleanup])

    /// What `cleanOrphanedSessions` did.
    struct OrphanCleanupResult: Equatable {
        /// Orphaned session directories removed.
        var removedCount: Int
        var freedBytes: Int64
        /// Orphans left in place because they changed within the grace period.
        var keptCount: Int
        var keptBytes: Int64
    }

    @Published var isCleaningOrphans = false

    /// What a clean-up would do right now, for the confirmation: the amount it shows is what will really be
    /// deleted, not the whole orphan row (part of which may be waiting out the grace period).
    struct OrphanPreview: Equatable {
        var removableCount: Int
        var removableBytes: Int64
        var keptCount: Int
        var keptBytes: Int64
    }

    /// Ids the app is working with right now: never cleaned, row or no row.
    @MainActor
    private func sessionsInUse() -> Set<String> {
        var inUse = SessionActivityTracker.shared.activeSessions
        if let open = AIChatViewModel.activeSessionId { inUse.insert(open) }
        if let mounted = ISHExecutionCoordinator.mountedSessionIdSnapshot { inUse.insert(mounted) }
        return inUse
    }

    /// The orphan scan both the preview and the clean-up run.
    private func findOrphans(psycheBase: URL, inUse: Set<String>) async -> SessionStorageCleanup.OrphanScan {
        let names = SessionStorageCleanup.sessionDirectoryNames(psycheBase: psycheBase)
        let known = Set(await ChatStore.shared.allSessionIds())
            .union(await ChatStore.shared.listSessions().map(\.id))
        return SessionStorageCleanup.orphanedSessionDirectories(
            among: names, psycheBase: psycheBase, knownSessionIds: known, inUse: inUse)
    }

    /// Look, delete nothing. nil while a scan or a clean-up is running.
    @MainActor
    func previewOrphanCleanup() async -> OrphanPreview? {
        guard !isCleaningOrphans, !isLoading else { return nil }
        isCleaningOrphans = true
        defer { isCleaningOrphans = false }
        let psycheBase = psycheBaseURL
        let inUse = sessionsInUse()
        return await Task.detached(priority: .userInitiated) { [weak self] () -> OrphanPreview in
            var preview = OrphanPreview(removableCount: 0, removableBytes: 0, keptCount: 0, keptBytes: 0)
            guard let self else { return preview }
            let scan = await self.findOrphans(psycheBase: psycheBase, inUse: inUse)
            preview.removableCount = scan.removable.count
            preview.keptCount = scan.recentlyChanged.count
            for sid in scan.removable { preview.removableBytes += self.directorySize(sid) }
            for sid in scan.recentlyChanged { preview.keptBytes += self.directorySize(sid) }
            return preview
        }.value
    }

    /// Remove the session directories that no session owns - "Orphaned Session Files".
    @MainActor
    @discardableResult
    func cleanOrphanedSessions() async -> OrphanCleanupResult? {
        guard !isCleaningOrphans, !isLoading else { return nil }
        isCleaningOrphans = true
        defer { isCleaningOrphans = false }

        let psycheBase = psycheBaseURL
        let inUse = sessionsInUse()

        let started = Date()
        let outcome = await Task.detached(priority: .userInitiated) { [weak self] () -> OrphanCleanupResult in
            guard let self else { return OrphanCleanupResult(removedCount: 0, freedBytes: 0, keptCount: 0, keptBytes: 0) }
            let scan = await self.findOrphans(psycheBase: psycheBase, inUse: inUse)
            var result = OrphanCleanupResult(removedCount: 0, freedBytes: 0, keptCount: scan.recentlyChanged.count, keptBytes: 0)
            for sid in scan.removable {
                let before = self.directorySize(sid)
                guard SessionStorageCleanup.removeSessionDirectory(sid, psycheBase: psycheBase) else { continue }
                result.removedCount += 1
                result.freedBytes += max(0, before - self.directorySize(sid))
            }
            for sid in scan.recentlyChanged { result.keptBytes += self.directorySize(sid) }
            return result
        }.value

        orphanedSessionSize = max(0, orphanedSessionSize - outcome.freedBytes)
        containerTotalSize = max(0, containerTotalSize - outcome.freedBytes)
        storageLogger.info("📦 [Storage] orphan clean-up: removed \(outcome.removedCount) dirs, freed \(outcome.freedBytes) bytes, kept \(outcome.keptCount) recently changed (\(outcome.keptBytes) bytes), in \(Int(Date().timeIntervalSince(started) * 1000))ms")
        return outcome
    }
}

// MARK: - Storage Management View

struct StorageManagementView: View {
    @StateObject private var vm = StorageManagementViewModel()
    @State private var showClearLogsConfirmation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var pendingAction: PendingSessionAction?
    @State private var actionResult: StorageManagementViewModel.ActionResult?
    @State private var showCleanOrphansConfirmation = false
    @State private var orphanPreview: StorageManagementViewModel.OrphanPreview?
    @State private var orphanCleanupResult: StorageManagementViewModel.OrphanCleanupResult?

    /// A clear/delete waiting for its confirmation.
    struct PendingSessionAction: Identifiable {
        let id = UUID()
        let action: StorageManagementViewModel.SessionAction
        let sessionIds: [String]
        let bytes: Int64
    }

    /// The page plus the two alerts of the orphan clean-up.
    var body: some View {
        storageContent
            .alert("Clean Up Orphaned Session Files?", isPresented: $showCleanOrphansConfirmation) {
                Button("Clean Up", role: .destructive) {
                    Task { orphanCleanupResult = await vm.cleanOrphanedSessions() }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text(orphanConfirmationMessage)
            }
            .alert(orphanCleanupResult.map(orphanResultTitle) ?? "", isPresented: Binding(
                get: { orphanCleanupResult != nil },
                set: { if !$0 { orphanCleanupResult = nil } }
            ), presenting: orphanCleanupResult) { _ in
                Button("OK", role: .cancel) { }
            } message: { result in
                Text(orphanResultMessage(result))
            }
    }

    private var storageContent: some View {
        List {
            PsycheSettingsNovaSection(
                "Overview",
                footer: "Total is the app's full container size and should match the figure iOS Settings shows for Psyche. \"Other\" covers everything not itemized above, so the categories always add up to the total."
            ) {
                storageRow(label: "Shell Container", value: vm.format(vm.shellContainerSize))
                PsycheSettingsNovaDivider()
                storageRow(label: "Chat Database", value: vm.format(vm.chatDatabaseSize))
                PsycheSettingsNovaDivider()
                storageRow(label: "Session Files", value: vm.format(vm.totalSessionSize))
                PsycheSettingsNovaDivider()
                storageRow(label: "Logs & Caches", value: vm.format(vm.logsAndCachesSize))
                PsycheSettingsNovaDivider()
                storageRow(label: "Temporary Files", value: vm.format(vm.temporarySize))
                conditionalOverviewRows
                PsycheSettingsNovaDivider()
                storageRow(label: "Other", value: vm.format(vm.otherSize))
                PsycheSettingsNovaDivider()
                LabeledContent {
                    Text(vm.format(vm.containerTotalSize))
                        .font(PsycheTypography.titleMedium.monospacedDigit())
                        .foregroundStyle(PsycheColors.textPrimary)
                } label: {
                    Text("Total")
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                }
                .settingsNovaControlRow()
            }
            .listRowInsets(EdgeInsets(top: PsycheSpacing.xs, leading: PsycheSpacing.lg,
                                     bottom: PsycheSpacing.xs, trailing: PsycheSpacing.lg))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                Button(role: .destructive) {
                    showClearLogsConfirmation = true
                } label: {
                    HStack {
                        if vm.isClearingLogsAndCaches {
                            ProgressView()
                                .controlSize(.small)
                            Text("Clearing…")
                        } else {
                            Text("Clear Logs & Caches")
                                .foregroundStyle(PsycheColors.statusErrorText)
                        }
                    }
                }
                .disabled(vm.isClearingLogsAndCaches)
                    .settingsNovaListCardRow()
            } footer: {
                Text("Deletes all logs, including crash reports, and cached data such as model lists and web page caches. Logs older than 15 days are also deleted automatically. Chats, files and settings are not affected.")
                    .settingsSectionFooter()
            }

            orphanCleanupSection

            Section {
                if vm.isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                        .settingsNovaListCardRow()
                } else if vm.sessions.isEmpty {
                    Text("No sessions")
                        .foregroundStyle(.secondary)
                        .settingsNovaListCardRow()
                } else {
                    ForEach(vm.sessions) { session in
                        sessionRow(session)
                    }
                }
            } header: {
                Text("Sessions")
                    .settingsSectionHeading()
            }
        }
        .listStyle(.plain)
        .settingsGroupedCanvas()
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vm.loadIfNeeded() }
        .refreshable {
            guard !isSelecting, vm.processingIds.isEmpty, !vm.isCleaningOrphans else { return }
            await vm.load().value
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isSelecting || (!vm.isLoading && !vm.sessions.isEmpty) {
                    Button(isSelecting ? AppLocalized("Done") : AppLocalized("Select")) {
                        withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
                            isSelecting.toggle()
                            selection = []
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar }
        }
        .onChange(of: vm.sessions.map(\.id)) { ids in
            selection.formIntersection(ids)
        }
        .alert(pendingAction.map(confirmationTitle) ?? "", isPresented: Binding(
            get: { pendingAction != nil },
            set: { if !$0 { pendingAction = nil } }
        ), presenting: pendingAction) { pending in
            Button(pending.action == .delete ? AppLocalized("Delete") : AppLocalized("Clear \(vm.format(pending.bytes))"), role: .destructive) {
                run(pending)
            }
            Button("Cancel", role: .cancel) { }
        } message: { pending in
            Text(confirmationMessage(pending))
        }
        .alert(actionResult.map(resultTitle) ?? "", isPresented: Binding(
            get: { actionResult != nil },
            set: { if !$0 { actionResult = nil } }
        ), presenting: actionResult) { _ in
            Button("OK", role: .cancel) { }
        } message: { result in
            Text(resultMessage(result))
        }
        .alert("Clear Logs & Caches?", isPresented: $showClearLogsConfirmation) {
            Button("Clear", role: .destructive) {
                Task { await vm.clearLogsAndCaches() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Crash reports are deleted too, so send any you need first. Chats, files and settings are not affected.")
        }
    }

    /// The overview rows that only exist when non-zero.
    @ViewBuilder
    private var conditionalOverviewRows: some View {
        if vm.orphanedSessionSize > 0 {
            PsycheSettingsNovaDivider()
            storageRow(label: "Orphaned Session Files", value: vm.format(vm.orphanedSessionSize))
        }
        if vm.staleRootfsSize > 0 {
            PsycheSettingsNovaDivider()
            storageRow(label: "Stale Shell Leftovers", value: vm.format(vm.staleRootfsSize))
        }
        if vm.sharedDataSize > 0 {
            PsycheSettingsNovaDivider()
            storageRow(label: "Skills, Memory & Shared Files", value: vm.format(vm.sharedDataSize))
        }
    }

    // MARK: Orphaned session files ([T-storage-orphan-cleanup])

    /// Only while there is something to clean (or a clean-up is running): like the overview row, a
    /// permanent button would read as a normal part of the app.
    @ViewBuilder
    private var orphanCleanupSection: some View {
        if vm.orphanedSessionSize > 0 || vm.isCleaningOrphans {
            Section {
                Button(role: .destructive) {
                    beginOrphanCleanup()
                } label: {
                    orphanCleanupLabel
                }
                .disabled(vm.isCleaningOrphans || vm.isLoading)
                    .settingsNovaListCardRow()
            } footer: {
                Text("Orphaned session files were left behind by conversations that no longer exist, for example ones deleted by an older version of the app or on another device. They are not in the list below. Cleaning them up does not touch your chats, skills, memory or shared files.")
                    .settingsSectionFooter()
            }
        }
    }

    /// Look first, then ask: the confirmation names what will really be deleted.
    private func beginOrphanCleanup() {
        Task {
            guard let preview = await vm.previewOrphanCleanup() else { return }
            if preview.removableCount > 0 {
                orphanPreview = preview
                showCleanOrphansConfirmation = true
            } else {
                orphanCleanupResult = .init(removedCount: 0, freedBytes: 0,
                                            keptCount: preview.keptCount, keptBytes: preview.keptBytes)
            }
        }
    }

    @ViewBuilder
    private var orphanCleanupLabel: some View {
        if vm.isCleaningOrphans {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Cleaning…")
            }
        } else {
            HStack {
                PsycheLabel("Clean Up Orphaned Session Files", icon: .trash)
                    .labelStyle(.titleOnly)
                Spacer()
                Text(vm.format(vm.orphanedSessionSize))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Sessions list ([T-storage-session-cache])

    @ViewBuilder
    private func sessionRow(_ session: StorageManagementViewModel.SessionStorage) -> some View {
        let busy = vm.processingIds.contains(session.id)
        if isSelecting {
            let selected = selection.contains(session.id)
            Button {
                if selected { selection.remove(session.id) } else { selection.insert(session.id) }
            } label: {
                HStack {
                    PsycheInlineIcon(selected ? "checkmark.circle.fill" : "circle", size: 20, relativeTo: .title3)
                        .foregroundStyle(selected ? PsycheColors.iconAccent : PsycheColors.iconSecondary)
                        .font(PsycheTypography.titleLarge)
                        .accessibilityHidden(true)
                    sessionLabel(session, busy: busy, showsDisclosure: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(busy)
            .settingsNovaListCardRow()
        } else {
            NavigationLink {
                SessionStorageDetailView(sessionId: session.id, fallback: session, vm: vm)
            } label: {
                sessionLabel(session, busy: busy, showsDisclosure: true)
            }
            .disabled(busy)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    confirm(.delete, [session.id])
                } label: {
                    PsycheLabel("Delete", icon: .trash)
                }
                .tint(.red)
                Button {
                    confirm(.clearFiles, [session.id])
                } label: {
                    PsycheLabel("Clear Files", icon: .xmarkBin)
                }
                .tint(.orange)
                .disabled(session.totalSize == 0)
            }
            .settingsNovaListCardRow()
        }
    }

    private func sessionLabel(_ session: StorageManagementViewModel.SessionStorage, busy: Bool, showsDisclosure: Bool = false) -> some View {
        HStack {
            Text(session.title ?? "Untitled")
                .font(PsycheTypography.bodyLarge)
                .lineLimit(1)
                .foregroundStyle(PsycheColors.textPrimary)
            Spacer()
            if busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text(vm.format(session.totalSize))
                    .font(PsycheTypography.bodyMedium.monospacedDigit())
                    .foregroundStyle(PsycheColors.textSecondary)
                if showsDisclosure {
                    SettingsNovaDisclosure()
                }
            }
        }
    }

    private var selectionBar: some View {
        let allIds = vm.sessions.map(\.id)
        let allSelected = !allIds.isEmpty && selection.count == allIds.count
        let selectedBytes = vm.sessions.filter { selection.contains($0.id) }.reduce(Int64(0)) { $0 + $1.totalSize }
        return VStack(spacing: 0) {
            HStack {
                Button(allSelected ? AppLocalized("Deselect All") : AppLocalized("Select All")) {
                    selection = allSelected ? [] : Set(allIds)
                }
                .buttonStyle(PsychePressableButtonStyle())
                Spacer()
                Button {
                    confirm(.clearFiles, Array(selection))
                } label: {
                    Text("Clear Files")
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(selection.isEmpty || selectedBytes == 0 || !vm.processingIds.isEmpty)
                Spacer()
                Button(role: .destructive) {
                    confirm(.delete, Array(selection))
                } label: {
                    Text("Delete")
                        .foregroundStyle(PsycheColors.statusErrorText)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(selection.isEmpty || !vm.processingIds.isEmpty)
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.md)
            if !selection.isEmpty {
                Text("\(selection.count) selected · \(vm.format(selectedBytes))")
                    .font(PsycheTypography.bodySmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.bottom, PsycheSpacing.sm)
            }
        }
        .padding(.vertical, PsycheSpacing.xs)
        .background(PsycheColors.bgCanvas)
    }

    private func confirm(_ action: StorageManagementViewModel.SessionAction, _ ids: [String]) {
        let rows = vm.sessions.filter { ids.contains($0.id) }
        guard !rows.isEmpty else { return }
        pendingAction = PendingSessionAction(action: action, sessionIds: rows.map(\.id),
                                             bytes: rows.reduce(0) { $0 + $1.totalSize })
    }

    private func run(_ pending: PendingSessionAction) {
        Task { @MainActor in
            guard let result = await vm.perform(pending.action, on: pending.sessionIds) else { return }
            if isSelecting {
                selection.subtract(pending.sessionIds)
                if vm.sessions.isEmpty { isSelecting = false }
            }
            actionResult = result
        }
    }

    private func confirmationTitle(_ pending: PendingSessionAction) -> String {
        let n = pending.sessionIds.count
        switch pending.action {
        case .clearFiles: return n == 1 ? AppLocalized("Clear Session Files?") : AppLocalized("Clear Files of \(n) Sessions?")
        case .delete: return n == 1 ? AppLocalized("Delete Session?") : AppLocalized("Delete \(n) Sessions?")
        }
    }

    private func confirmationMessage(_ pending: PendingSessionAction) -> String {
        let size = vm.format(pending.bytes)
        switch pending.action {
        case .clearFiles: return AppLocalized("This will delete \(size) of files. This action cannot be undone.")
        case .delete: return AppLocalized("The conversations and \(size) of their files will be deleted. This action cannot be undone.")
        }
    }

    private var orphanConfirmationMessage: String {
        AppLocalized("This permanently deletes \(vm.format(orphanPreview?.removableBytes ?? 0)) of files left behind by conversations that no longer exist. Your chats, skills, memory and settings are not affected.")
    }

    private func orphanResultTitle(_ result: StorageManagementViewModel.OrphanCleanupResult) -> String {
        result.removedCount > 0 ? AppLocalized("Orphaned Session Files Cleaned") : AppLocalized("Nothing Was Cleaned")
    }

    private func orphanResultMessage(_ result: StorageManagementViewModel.OrphanCleanupResult) -> String {
        var parts: [String] = []
        if result.removedCount > 0 {
            parts.append(AppLocalized("Freed \(vm.format(result.freedBytes))."))
        }
        if result.keptCount > 0 {
            parts.append(AppLocalized("\(vm.format(result.keptBytes)) changed within the last hour and was left in place in case it belongs to a conversation that is still syncing. Try again later."))
        }
        if parts.isEmpty {
            parts.append(AppLocalized("No orphaned session files were found."))
        }
        return parts.joined(separator: " ")
    }

    private func resultTitle(_ result: StorageManagementViewModel.ActionResult) -> String {
        result.action == .delete ? AppLocalized("Sessions Deleted") : AppLocalized("Files Cleared")
    }

    private func resultMessage(_ result: StorageManagementViewModel.ActionResult) -> String {
        let size = vm.format(result.freedBytes)
        let n = result.sessionCount
        switch result.action {
        case .clearFiles:
            return n == 1 ? AppLocalized("Cleared the session's files, freeing \(size).")
                : AppLocalized("Cleared the files of \(n) sessions, freeing \(size).")
        case .delete:
            return n == 1 ? AppLocalized("Deleted the session, freeing \(size).")
                : AppLocalized("Deleted \(n) sessions, freeing \(size).")
        }
    }

    private func storageRow(label: String, value: String) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            Text(AppLocalized(String.LocalizationValue(label)))
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textPrimary)
            Spacer()
            Text(value)
                .font(PsycheTypography.bodyMedium.monospacedDigit())
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .settingsNovaControlRow()
    }
}


// MARK: - Session Storage Detail View

struct SessionStorageDetailView: View {
    let sessionId: String
    /// The row as it was when the page was pushed; shown if the row leaves the list while this page is
    /// open.
    let fallback: StorageManagementViewModel.SessionStorage
    /// The list's model: this page reads the cached row and clears through it, so the list is updated in
    /// place (size, order, totals) and popping back needs no rescan.
    @ObservedObject var vm: StorageManagementViewModel

    @State private var showClearConfirmation = false

    private var session: StorageManagementViewModel.SessionStorage { vm.ledger.row(sessionId) ?? fallback }
    private var currentPsycheSize: Int64 { session.psycheSize }
    private var isClearing: Bool { vm.processingIds.contains(sessionId) }

    private let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        f.countStyle = .file
        return f
    }()

    private var psycheURL: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return lib.appendingPathComponent("PsycheChat/psyche/\(session.id)", isDirectory: true)
    }

    private var totalFileSize: Int64 { currentPsycheSize }
    private var hasFiles: Bool { totalFileSize > 0 }

    var body: some View {
        List {
            Section {
                if currentPsycheSize > 0 {
                    NavigationLink {
                        FileBrowserView(rootPath: psycheURL)
                    } label: {
                        HStack {
                            Text("Browse Files")
                                .foregroundStyle(PsycheColors.textPrimary)
                            Spacer()
                            Text(formatter.string(fromByteCount: currentPsycheSize))
                                .foregroundStyle(.secondary)
                            SettingsNovaDisclosure()
                        }
                    }
                        .settingsNovaListCardRow()
                } else {
                    Text("No psyche files")
                        .foregroundStyle(.secondary)
                        .settingsNovaListCardRow()
                }
            } header: {
                Text("Psyche Files")
                    .settingsSectionHeading()
            }

            Section {
                Button(role: .destructive) {
                    showClearConfirmation = true
                } label: {
                    HStack {
                        if isClearing {
                            ProgressView()
                                .controlSize(.small)
                            Text("Clearing…")
                        } else {
                            Text("Clear Session Files")
                                .foregroundStyle(PsycheColors.statusErrorText)
                        }
                        Spacer()
                        if !isClearing {
                            Text(formatter.string(fromByteCount: totalFileSize))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!hasFiles || isClearing)
                    .settingsNovaListCardRow()
            } footer: {
                Text("Removes all files generated by this session. The conversation itself will be preserved.")
                    .settingsSectionFooter()
            }
        }
        .listStyle(.plain)
        .settingsGroupedCanvas()
        .navigationTitle(session.title ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Clear Session Files?", isPresented: $showClearConfirmation) {
            Button("Clear \(formatter.string(fromByteCount: totalFileSize))", role: .destructive) {
                clearFiles()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will delete \(formatter.string(fromByteCount: totalFileSize)) of files. This action cannot be undone.")
        }
    }

    private func clearFiles() {
        Task { @MainActor in
            await vm.perform(.clearFiles, on: [sessionId])
        }
    }
}
