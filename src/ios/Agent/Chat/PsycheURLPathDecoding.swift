import Foundation

/// Shared percent-decoding helpers for resolving `psyche://` URLs to on-disk subpaths.
enum PsycheURLPathDecoding {
    /// Candidate subpaths for a `psyche://` URL, in priority order. `url.path` already strips the
    /// scheme/host and percent-decodes once.
    static func subPathCandidates(for url: URL) -> [String] {
        let p = url.path
        let base = p.hasPrefix("/") ? String(p.dropFirst()) : p
        var candidates = [base]
        if let twice = base.removingPercentEncoding, twice != base {
            candidates.append(twice)
        }
        return candidates
    }
}
