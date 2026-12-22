import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let logger = AppLogger(category: "Backup")

/// Hands a finished `.psychebak` package to the user (docs/backup-restore-design.md §6.2 path 1).
enum BackupDelivery {

    /// The registered UTI for `.psychebak` (Info.plist `UTExportedTypeDeclarations`).
    static let contentTypeIdentifier = "com.psyche.app.psychebak"

    static var contentType: UTType {
        UTType(contentTypeIdentifier)
            ?? UTType(filenameExtension: BackupFormat.fileExtension)
            ?? .data
    }

    /// Directory name for delivered packages, a SIBLING of `shared` / `skills` / `memory` under the App
    /// Group's FileProvider root.
    static let backupsDirectoryName = "Backups"

    /// Where delivered packages live: `<AppGroup>/PsycheFileProvider/Backups/`.
    static var backupsDirectory: URL {
        AIChatViewModel.psycheAppGroupRoot
            .appendingPathComponent(backupsDirectoryName, isDirectory: true)
    }

    /// Move a freshly exported package out of `tmp/` into a stable location.
    @discardableResult
    static func moveToVisibleStorage(_ packageURL: URL) throws -> URL {
        let dir = backupsDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(packageURL.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: packageURL, to: dest)
        logger.info("[Backup] package delivered to \(backupsDirectoryName)/\(dest.lastPathComponent)")
        return dest
    }

    /// Remove any packages left under the OLD `shared/Backups/` location.
    static func migrateLegacySharedBackups() {
        let legacy = AIChatViewModel.psycheSharedPersistentDir
            .appendingPathComponent(backupsDirectoryName, isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path) else { return }
        let names = (try? fm.contentsOfDirectory(atPath: legacy.path)) ?? []
        var moved = 0
        for name in names where name.hasSuffix("." + BackupFormat.fileExtension) {
            let dest = backupsDirectory.appendingPathComponent(name)
            try? fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            try? fm.removeItem(at: dest)
            if (try? fm.moveItem(at: legacy.appendingPathComponent(name), to: dest)) != nil {
                moved += 1
            }
        }
        if ((try? fm.contentsOfDirectory(atPath: legacy.path))?.isEmpty ?? false) {
            try? fm.removeItem(at: legacy)
        }
        if moved > 0 {
            logger.info("[Backup] migrated \(moved) package(s) out of the agent-visible shared/ directory")
        }
    }

    /// Copy a package into a user-authorised mounted folder (§6.2 path 2).
    nonisolated static func copyToMountedFolder(_ packageURL: URL, into root: URL) throws -> URL {
        try MountedFolderCoordinator.requireWritable(root)
        let dest = root.appendingPathComponent(packageURL.lastPathComponent)
        let partial = root.appendingPathComponent(".\(packageURL.lastPathComponent).partial")

        try? FileManager.default.removeItem(at: partial)
        do {
            try MountedFolderCoordinator.copy(from: packageURL, to: partial)
            let want = (try? FileManager.default.attributesOfItem(
                atPath: packageURL.path)[.size] as? Int64) ?? -1
            let got = (try? FileManager.default.attributesOfItem(
                atPath: partial.path)[.size] as? Int64) ?? -2
            guard want == got else {
                throw NSError(domain: "Backup", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: AppLocalized("Copy verification failed: the folder has \(max(got, 0)) bytes but the backup is \(want) bytes."),
                ])
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: partial, to: dest)
        logger.info("[Backup] package copied to mounted folder at \(root.lastPathComponent)")
        return dest
    }
}

// MARK: - Share sheet

/// `UIActivityItemSource` for the package.
final class BackupActivityItemSource: NSObject, UIActivityItemSource {
    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        super.init()
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any {
        fileURL
    }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        fileURL
    }

    func activityViewController(_ controller: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        BackupDelivery.contentTypeIdentifier
    }

    func activityViewController(_ controller: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        fileURL.lastPathComponent
    }
}

/// Share sheet for a backup package.
struct BackupShareSheet: UIViewControllerRepresentable {
    let url: URL
    var onDismiss: (() -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: [BackupActivityItemSource(fileURL: url)],
            applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onDismiss?() }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// "Save to Files" - `UIDocumentPickerViewController` in export mode, the same component the session
/// export already uses.
struct BackupDocumentExportPicker: UIViewControllerRepresentable {
    let url: URL
    var onDismiss: (() -> Void)?

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url])
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onDismiss: (() -> Void)?
        init(onDismiss: (() -> Void)?) { self.onDismiss = onDismiss }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            onDismiss?()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss?()
        }
    }
}
