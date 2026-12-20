import Foundation

/// Connect to Server (Go menu, ⇧⌘K): what the address field accepts, and the list of recent servers.
/// macOS mounts SMB, AFP, NFS and FTP (read-only) itself; SFTP has no system support yet (SPEC 5.5).
public enum ServerAddress {
    /// Schemes macOS can mount, as Finder's Connect to Server does. `cifs` is an old name for SMB.
    public static let mountable: Set<String> = ["smb", "cifs", "afp", "nfs", "ftp", "http", "https"]
    /// Schemes the field takes. `sftp` is recognised and answered with a message for now (not mounted, not remembered).
    public static let accepted: Set<String> = mountable.union(["sftp"])
    /// The recent list's length, as in Finder.
    public static let recentLimit = 10

    public enum Problem: Error, Equatable, LocalizedError {
        case empty
        case unsupported(String)
        case noHost

        public var errorDescription: String? {
            switch self {
            case .empty: return "Type a server address, such as smb://nas.local/Projects"
            case .unsupported(let s): return "Filee can't connect with \(s)://. Use smb://, afp://, nfs:// or ftp://"
            case .noHost: return "The address has no server name"
            }
        }
    }

    /// The address as typed, made into a URL. No scheme means SMB ("nas.local/Projects" -> smb://nas.local/Projects),
    /// as in Finder. Spaces in a share name are encoded.
    public static func parse(_ text: String) -> Result<URL, Problem> {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .failure(.empty) }
        if s.hasPrefix("\\\\") {
            // A Windows UNC path: \\server\share\folder.
            s = "smb://" + s.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
        }
        if !s.contains("://") { s = "smb://" + s }
        guard let sep = s.range(of: "://") else { return .failure(.empty) }
        let scheme = s[..<sep.lowerBound].lowercased()
        guard accepted.contains(scheme) else { return .failure(.unsupported(scheme)) }
        // Characters a URL can't hold are encoded; escapes already there stay as typed (%3F is not a "?").
        let encoded = encode(String(s[sep.upperBound...]))
        guard let url = URL(string: scheme + "://" + encoded), let host = url.host, !host.isEmpty else { return .failure(.noHost) }
        return .success(url)
    }

    /// Whether macOS mounts this URL itself (NetFS). False for SFTP.
    public static func isMountable(_ url: URL) -> Bool { mountable.contains(url.scheme?.lowercased() ?? "") }

    /// The URL as kept in the recent list and shown: never with a password ("smb://ann:secret@nas" -> "smb://ann@nas").
    public static func display(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.password = nil
        // Only spaces are shown decoded: parse() encodes them back the same, where %3F or %2F would change meaning.
        return (c.string ?? url.absoluteString).replacingOccurrences(of: "%20", with: " ")
    }

    /// Percent-encodes what isn't allowed in a URL (spaces, non-ASCII, "#"), keeping valid %XX escapes.
    static func encode(_ text: String) -> String {
        let allowed = CharacterSet.urlFragmentAllowed.subtracting(CharacterSet(charactersIn: "#%"))
        let hex = Set("0123456789abcdefABCDEF")
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "%", i + 2 < chars.count, hex.contains(chars[i + 1]), hex.contains(chars[i + 2]) {
                out += String(chars[i...i + 2])
                i += 3
                continue
            }
            let s = String(ch)
            out += s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
            i += 1
        }
        return out
    }

    /// The recent list with `url` first: once, without a password, at most `recentLimit` entries.
    public static func remember(_ url: URL, in recent: [String]) -> [String] {
        let shown = display(url)
        let rest = recent.filter { $0.caseInsensitiveCompare(shown) != .orderedSame }
        return Array(([shown] + rest).prefix(recentLimit))
    }
}
