import Foundation
import OSLog

/// In-process log reader for the `psyche-debug logs` CLI subcommand.
@objc public final class PsycheDebugLogReader: NSObject {

    @objc(sharedInstance)
    public static let shared = PsycheDebugLogReader()

    private override init() { super.init() }

    /// Read recent log lines and return a JSON string: { "source": "oslog"|"file"|"none", "count": N,
    /// "lines": [String], "note": String?
    @objc public func readLogsJSON(lastN: Int, minutes: Int, grep: String?) -> String {
        let keyword = (grep?.isEmpty == false) ? grep : nil
        let sinceDate: Date? = minutes > 0 ? Date(timeIntervalSinceNow: -Double(minutes) * 60) : nil

        if let osResult = readFromOSLogStore(lastN: lastN, since: sinceDate, keyword: keyword),
           !osResult.isEmpty {
            return Self.encode(source: "oslog", lines: osResult, note: nil)
        }

        if let fileResult = readFromLogFile(lastN: lastN, since: sinceDate, keyword: keyword) {
            let note = LoggingManager.shared.isEnabled
                ? nil
                : "File logging is disabled; enable it in Settings for the on-disk fallback. (OSLogStore returned no matching entries.)"
            return Self.encode(source: "file", lines: fileResult, note: note)
        }

        return Self.encode(
            source: "none",
            lines: [],
            note: "No matching log entries. OSLogStore returned nothing and no daily log file was readable."
        )
    }

    // MARK: - OSLogStore

    private func readFromOSLogStore(lastN: Int, since: Date?, keyword: String?) -> [String]? {
        guard #available(iOS 15.0, *) else { return nil }
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position: OSLogPosition
            if let since {
                position = store.position(date: since)
            } else {
                position = store.position(date: Date(timeIntervalSinceNow: -3600)) // last hour
            }
            let entries = try store.getEntries(at: position)

            var lines: [String] = []
            for entry in entries {
                guard let logEntry = entry as? OSLogEntryLog else { continue }
                if let since, logEntry.date < since { continue }
                let msg = logEntry.composedMessage
                if let keyword, msg.range(of: keyword, options: .caseInsensitive) == nil { continue }
                let ts = Self.timeFormatter.string(from: logEntry.date)
                lines.append("[\(ts)] \(msg)")
            }
            if lastN > 0, lines.count > lastN {
                lines = Array(lines.suffix(lastN))
            }
            return lines
        } catch {
            return nil
        }
    }

    // MARK: - File fallback

    private func readFromLogFile(lastN: Int, since: Date?, keyword: String?) -> [String]? {
        let mgr = LoggingManager.shared
        guard let newest = mgr.logFiles().first else { return nil }
        let raw = mgr.readLog(at: newest.url, maxBytes: 1_048_576)
        guard !raw.isEmpty else { return nil }

        var lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        if let since {
            let cutoff = Self.timeFormatter.string(from: since)
            lines = lines.filter { line in
                guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return true }
                let stamp = String(line[line.index(after: line.startIndex)..<close])
                guard stamp.count == 8, stamp[stamp.index(stamp.startIndex, offsetBy: 2)] == ":" else { return true }
                return stamp >= cutoff
            }
        }

        if let keyword {
            lines = lines.filter { $0.range(of: keyword, options: .caseInsensitive) != nil }
        }
        lines = lines.filter { !$0.isEmpty }

        if lastN > 0, lines.count > lastN {
            lines = Array(lines.suffix(lastN))
        }
        return lines
    }

    // MARK: - Helpers

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static func encode(source: String, lines: [String], note: String?) -> String {
        var dict: [String: Any] = [
            "source": source,
            "count": lines.count,
            "lines": lines,
        ]
        if let note { dict["note"] = note }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"source\":\"none\",\"count\":0,\"lines\":[],\"note\":\"JSON encode failed\"}"
        }
        return str
    }
}
