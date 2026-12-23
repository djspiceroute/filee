import Foundation

/// What a search tab shows: the text as typed, the folder it started from (relative `in:` paths, Up, drops on the
/// empty area) and whether it walks the folders instead of asking Spotlight.
public struct SearchSpec: Equatable, Sendable {
    public var text: String
    public var base: String
    public var walk = false

    /// Back and Forward keep folder paths as strings: a search goes in as "filee-search:<walk>:<base>\n<text>".
    /// A folder's name can hold a line break. Its path is then percent-encoded, which <walk> says: 2 for 0, 3 for 1.
    public static let prefix = "filee-search:"

    public var historyKey: String {
        let breaks = base.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
        let encoded = breaks ? base.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) : nil
        return Self.prefix + String((walk ? 1 : 0) + (encoded == nil ? 0 : 2)) + ":" + (encoded ?? base) + "\n" + text
    }

    public init(text: String, base: String, walk: Bool = false) {
        self.text = text
        self.base = base
        self.walk = walk
    }

    public init?(historyKey key: String) {
        guard key.hasPrefix(Self.prefix), let nl = key.firstIndex(of: "\n") else { return nil }
        let head = key[key.index(key.startIndex, offsetBy: Self.prefix.count)..<nl]
        guard head.count >= 2, let kind = head.first else { return nil }
        walk = kind == "1" || kind == "3"
        let folder = String(head.dropFirst(2))
        base = kind == "2" || kind == "3" ? folder.removingPercentEncoding ?? folder : folder
        text = String(key[key.index(after: nl)...])
    }
}
