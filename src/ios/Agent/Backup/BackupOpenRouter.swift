import Foundation
import SwiftUI

private let logger = AppLogger(category: "Backup")

/// Routes a `.psychebak` file opened from outside the app (Files, AirDrop, a share sheet) into the
/// restore flow.
@MainActor
final class BackupOpenRouter: ObservableObject {
    static let shared = BackupOpenRouter()

    /// A package waiting to be restored.
    struct PendingPackage: Identifiable {
        let id = UUID()
        let url: URL
    }

    /// Set when a package is waiting to be restored; the Settings UI observes this and presents
    /// `BackupRestoreView` for it.
    @Published var pendingPackage: PendingPackage?

    private init() {}

    /// True when this URL is a backup package and should bypass the normal attachment ingest path.
    nonisolated static func isBackupPackage(_ url: URL) -> Bool {
        url.isFileURL
            && url.pathExtension.lowercased() == BackupFormat.fileExtension
    }

    /// Stage the package and flag it for the restore UI.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard isBackupPackage(url) else { return false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("opened-\(UUID().uuidString).\(BackupFormat.fileExtension)")
        let fm = FileManager.default
        do {
            var coordErr: NSError?
            var copyErr: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordErr) { readURL in
                do {
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: readURL, to: dest)
                } catch { copyErr = error }
            }
            if let coordErr { throw coordErr }
            if let copyErr { throw copyErr }
        } catch {
            logger.error("[Restore] couldn't stage opened package \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }

        logger.info("[Restore] package opened from outside the app: \(url.lastPathComponent)")
        Task { @MainActor in
            NotificationCenter.default.post(name: .dismissAllImmersivePresentations,
                                            object: nil)
            try? await Task.sleep(nanoseconds: 350_000_000)
            BackupOpenRouter.shared.pendingPackage = .init(url: dest)
        }
        return true
    }
}
