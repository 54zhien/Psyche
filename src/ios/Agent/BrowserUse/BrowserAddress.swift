import Foundation

/// Address-bar input only. Agent navigation, retries and history already carry URLs.
enum BrowserAddress {
    static func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let explicit = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        let address = explicit ? text : "https://" + text
        let authority = text.prefix { !"/?#".contains($0) }
        let host = authority.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        let local = host.lowercased() == "localhost" || authority.hasPrefix("[")
        let domain = host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
        if explicit || ((domain || local) && !authority.contains(where: \.isWhitespace) && !authority.contains("@")) {
            guard let parts = URLComponents(string: address), let name = parts.host, !name.isEmpty,
                  parts.user == nil, parts.password == nil else { return nil }
            return parts.url
        }
        // Never turn a pasted private file URL or non-web scheme into a web search.
        if let scheme = URLComponents(string: text)?.scheme, !scheme.isEmpty { return nil }
        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.bing.com"
        search.path = "/search"
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        let encoded = search.percentEncodedQuery
        search.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }
}
