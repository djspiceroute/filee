import Foundation

/// Connect to Server (Go menu, ⇧⌘K): what the address field accepts, and the list of recent servers.
/// macOS mounts SMB, AFP, NFS and FTP (read-only) itself; SFTP has no system support yet (SPEC 5.5).
public enum ServerAddress {
    /// Schemes macOS can mount, as Finder's Connect to Server does. `cifs` is an old name for SMB.
    public static let mountable: Set<String> = ["smb", "cifs", "afp", "nfs", "ftp", "http", "https"]
    /// Schemes the field takes. `sftp` is accepted, kept in the recent list, and answered with a message for now.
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
        // Decoded first, so an address typed with %20 isn't encoded twice.
        let raw = String(s[sep.upperBound...])
        let rest = raw.removingPercentEncoding ?? raw
        let encoded = rest.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.subtracting(CharacterSet(charactersIn: "#"))) ?? rest
        guard let url = URL(string: scheme + "://" + encoded), let host = url.host, !host.isEmpty else { return .failure(.noHost) }
        return .success(url)
    }

    /// Whether macOS mounts this URL itself (NetFS). False for SFTP.
    public static func isMountable(_ url: URL) -> Bool { mountable.contains(url.scheme?.lowercased() ?? "") }

    /// The URL as kept in the recent list and shown: never with a password ("smb://ann:secret@nas" -> "smb://ann@nas").
    public static func display(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.password = nil
        let s = c.string ?? url.absoluteString
        return s.removingPercentEncoding ?? s
    }

    /// The recent list with `url` first: once, without a password, at most `recentLimit` entries.
    public static func remember(_ url: URL, in recent: [String]) -> [String] {
        let shown = display(url)
        let rest = recent.filter { $0.caseInsensitiveCompare(shown) != .orderedSame }
        return Array(([shown] + rest).prefix(recentLimit))
    }
}
