import Foundation

// MARK: - Memory write revocation

/// Shared undo for a `memory_write` tool call: locates the daily-log entry whose body matches what the
/// tool wrote and deletes the whole entry (its `<.-- timestamp -->` marker included).
enum MemoryWriteRevoker {

    /// Remove the daily-log entry whose body equals `writtenContent`.
    static func revoke(writtenContent: String) -> String {
        let written = writtenContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty else {
            return AppLocalized("No written content to revoke.")
        }

        let fm = FileManager.default
        let memDir = AIChatViewModel.psycheMemoryPersistentDir

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let candidates = [
            dateFmt.string(from: Date()),
            dateFmt.string(from: Date().addingTimeInterval(-86400))
        ]

        for dateStr in candidates {
            let fileURL = memDir.appendingPathComponent("\(dateStr).md")
            guard fm.fileExists(atPath: fileURL.path),
                  let fileContent = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }

            let pattern = "<!-- \\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2} -->\n"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }

            let nsContent = fileContent as NSString
            let matches = regex.matches(in: fileContent, range: NSRange(location: 0, length: nsContent.length))

            for (i, match) in matches.enumerated() {
                let entryStart = match.range.location
                let contentStart = match.range.location + match.range.length
                let entryEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : nsContent.length

                let bodyRange = NSRange(location: contentStart, length: entryEnd - contentStart)
                let body = nsContent.substring(with: bodyRange)

                guard body.trimmingCharacters(in: .whitespacesAndNewlines) == written else { continue }

                let removeRange = NSRange(location: entryStart, length: entryEnd - entryStart)
                let newFileContent = nsContent.replacingCharacters(in: removeRange, with: "")
                do {
                    try newFileContent.write(to: fileURL, atomically: true, encoding: .utf8)
                    return AppLocalized("Removed from \(dateStr).md")
                } catch {
                    return AppLocalized("Error writing file: \(error.localizedDescription)")
                }
            }
        }

        return AppLocalized("Entry not found in recent daily logs.")
    }

    /// Pull the `content` argument out of a `memory_write` tool call's input JSON - the text that landed in
    /// the daily log, and the key the revoke matches on.
    static func writtenContent(fromToolInputArgs argsJson: String?) -> String? {
        guard let argsJson, !argsJson.isEmpty,
              let data = argsJson.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = dict["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return content
    }
}
