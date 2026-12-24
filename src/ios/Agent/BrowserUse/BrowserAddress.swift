import Foundation

/// Address-bar input only. Search is always an explicit choice.
enum BrowserAddress {
    static func navigationURL(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let lower = text.lowercased()
        let explicit = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        let authority = text.prefix { !"/?#".contains($0) }
        if !explicit {
            guard !authority.contains("@"), !text.hasPrefix("/"),
                  !text.hasPrefix("."), !text.hasPrefix("\\") else { return nil }
            // A colon is a port only when the suffix is numeric. Reject other
            // schemes before adding https, including javascript: and file:.
            if authority.contains(":"), !authority.hasPrefix("[") {
                let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) else { return nil }
            }
        }
        guard let parts = URLComponents(string: explicit ? text : "https://" + text),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return parts.url
    }

    static func searchURL(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Pasted non-web schemes and local paths never leave the device.
        if text.hasPrefix("/") || text.hasPrefix("\\") || text.hasPrefix(".") { return nil }
        if let scheme = URLComponents(string: text)?.scheme?.lowercased(),
           !["http", "https"].contains(scheme), navigationURL(text) == nil { return nil }
        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.bing.com"
        search.path = "/search"
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }
}
