import Foundation

private let logger = AppLogger(category: "Backup")

/// Live state of the upload that follows a finished export.
@MainActor
final class BackupTransferStatus: ObservableObject {
    static let shared = BackupTransferStatus()

    struct Destination: Identifiable {
        let id = UUID()
        let name: String
        var bytesSent: Int64 = 0
        var totalBytes: Int64 = 0
        var startedAt = Date()
        var finishedAt: Date?
        var error: String?

        var fraction: Double {
            totalBytes > 0 ? min(1, Double(bytesSent) / Double(totalBytes)) : 0
        }
        var elapsed: TimeInterval {
            (finishedAt ?? Date()).timeIntervalSince(startedAt)
        }
        /// Bytes per second, averaged over the whole transfer.
        var bytesPerSecond: Double {
            elapsed > 0.5 ? Double(bytesSent) / elapsed : 0
        }
        var remaining: TimeInterval? {
            guard finishedAt == nil, totalBytes > 0, bytesPerSecond > 0 else { return nil }
            return Double(totalBytes - bytesSent) / bytesPerSecond
        }
    }

    /// One entry per destination, in the order they are attempted.
    @Published private(set) var destinations: [Destination] = []
    /// Set once every destination is done and the local package has been removed, so the UI can say the
    /// phone is clean rather than leaving the user to wonder whether a copy is still sitting there.
    @Published private(set) var cleanupNote: String?
    @Published private(set) var isTransferring = false
    /// Bumped once a second while a transfer runs, purely to redraw.
    @Published private(set) var tick = 0

    private var ticker: Timer?

    /// Where transfer events go in addition to the live rows.
    var logSink: ((String, Bool) -> Void)?

    /// Progress lines are emitted at most this often.
    private static let logInterval: TimeInterval = 5

    private var lastLogged: [String: Date] = [:]

    private init() {}

    func begin(names: [String], totalBytes: Int64) {
        destinations = names.map { .init(name: $0, totalBytes: totalBytes) }
        cleanupNote = nil
        isTransferring = !names.isEmpty
        ticker?.invalidate()
        guard isTransferring else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick &+= 1 }
        }
    }

    func update(name: String, bytesSent: Int64) {
        guard let i = destinations.firstIndex(where: { $0.name == name }) else { return }
        destinations[i].bytesSent = bytesSent

        let now = Date()
        if let last = lastLogged[name], now.timeIntervalSince(last) < Self.logInterval {
            return
        }
        lastLogged[name] = now
        let d = destinations[i]
        let sent = ByteCountFormatter.string(fromByteCount: d.bytesSent, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: d.totalBytes, countStyle: .file)
        if let remaining = d.remaining {
            logSink?(AppLocalized("Uploading to \(name) — \(sent) of \(total) · \(Self.rateText(d.bytesPerSecond)) · about \(Self.durationText(remaining)) left"), true)
        } else {
            logSink?(AppLocalized("Uploading to \(name) — \(sent) of \(total)"), true)
        }
    }

    /// Mark a destination finished. `startedAt` is reset for the NEXT one so its rate is not skewed by time
    /// spent on this one - uploads run in sequence, not in parallel.
    func finish(name: String, error: String?) {
        guard let i = destinations.firstIndex(where: { $0.name == name }) else { return }
        destinations[i].finishedAt = Date()
        destinations[i].error = error
        if error == nil { destinations[i].bytesSent = destinations[i].totalBytes }
        if i + 1 < destinations.count { destinations[i + 1].startedAt = Date() }

        let d = destinations[i]
        if let error {
            logSink?(AppLocalized("Upload to \(name) failed — \(error)"), false)
        } else {
            let total = ByteCountFormatter.string(fromByteCount: d.totalBytes, countStyle: .file)
            logSink?(AppLocalized("Uploaded to \(name) — \(total) in \(Self.durationText(d.elapsed)) · \(Self.rateText(d.bytesPerSecond))"), false)
        }
    }

    func noteCleanup(_ text: String) {
        cleanupNote = text
        logger.info("[Backup] \(text)")
        logSink?(text, false)
    }

    func end() {
        isTransferring = false
        ticker?.invalidate()
        ticker = nil
    }

    func reset() {
        destinations = []
        cleanupNote = nil
        isTransferring = false
        ticker?.invalidate()
        ticker = nil
    }

    /// True when the last run left something the user still needs to see.
    var hasFailure: Bool { destinations.contains { $0.error != nil } }

    /// Drop the finished transfer rows so a completed backup does not leave a permanent result card on the
    /// Backup screen.
    @discardableResult
    func clearIfSettledAndSuccessful() -> Bool {
        guard !isTransferring, !destinations.isEmpty, !hasFailure else { return false }
        guard destinations.allSatisfy({ $0.finishedAt != nil }) else { return false }
        reset()
        return true
    }

    // MARK: - Formatting

    static func rateText(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond),
                                         countStyle: .file) + "/s"
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return AppLocalized("less than a second") }
        if seconds < 60 { return AppLocalized("\(Int(seconds.rounded()))s") }
        let m = Int(seconds) / 60, s = Int(seconds) % 60
        return s == 0 ? AppLocalized("\(m)m") : AppLocalized("\(m)m \(s)s")
    }
}
