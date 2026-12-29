import Foundation

/// The web search engine Search uses, chosen in Settings.
public enum SearchEngine: String, CaseIterable, Sendable {
    case google, duckDuckGo, bing, kagi

    public var name: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .kagi: "Kagi"
        }
    }

    /// The page of results for `text`.
    public func url(for text: String) -> URL {
        let page = switch self {
        case .google: "https://www.google.com/search"
        case .duckDuckGo: "https://duckduckgo.com/"
        case .bing: "https://www.bing.com/search"
        case .kagi: "https://kagi.com/search"
        }
        // Not URLQueryItem, which leaves a + as it is, and servers read that as a space.
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let query = text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return URL(string: "\(page)?q=\(query)")!
    }
}

/// Tells a typed web address from other text.
enum WebAddress {
    /// The address `typed` is, or nil. Without http:// in front, it needs a common ending, so a
    /// file name such as "notes.md" isn't taken for one.
    static func url(from typed: String) -> URL? {
        guard !typed.contains(where: \.isWhitespace) else { return nil }
        if typed.wholeMatch(of: /(?i)https?:\/\/[^\/]+.*/) != nil {
            return URL(string: typed)
        }
        guard let match = typed.wholeMatch(of: /(?i)((?:[a-z0-9-]+\.)+)([a-z]{2,})(?::\d+)?(?:[\/?#].*)?/),
              endings.contains(match.2.lowercased())
        else { return nil }
        return URL(string: "https://" + typed)
    }

    private static let endings: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "dev", "app", "ai", "co", "me", "tv", "xyz", "info", "chat",
        "au", "nz", "uk", "us", "ca", "de", "fr", "jp", "eu", "nl", "se", "ch", "it", "es", "in",
    ]
}
