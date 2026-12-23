import Foundation

/// 1 custom action from actions.json (SPEC 5.4).
public struct CustomAction: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case background, terminal }

    public var name: String
    /// Program and arguments. Placeholders: {path} {paths} {dir} {name} {stem}. `~` is expanded.
    public var command: [String]
    /// Lower-case extensions the action applies to. Empty: any file. "/" alone: folders.
    public var extensions: [String]
    public var mode: Mode
    /// Run once per selected item (2 at a time) instead of once for the whole selection.
    public var each: Bool
    public var key: String?
    /// Run through /bin/zsh -lc. Off by default: the command runs directly.
    public var shell: Bool
    /// Refresh the folder when the action ends.
    public var refresh: Bool

    public init(name: String, command: [String], extensions: [String] = [], mode: Mode = .background,
                each: Bool = true, key: String? = nil, shell: Bool = false, refresh: Bool = true) {
        self.name = name
        self.command = command
        self.extensions = extensions
        self.mode = mode
        self.each = each
        self.key = key
        self.shell = shell
        self.refresh = refresh
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        if let arr = try? c.decode([String].self, forKey: .command) {
            command = arr
        } else {
            command = [try c.decode(String.self, forKey: .command)]
        }
        extensions = (try c.decodeIfPresent([String].self, forKey: .extensions) ?? []).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .background
        each = try c.decodeIfPresent(Bool.self, forKey: .each) ?? true
        key = try c.decodeIfPresent(String.self, forKey: .key)
        shell = try c.decodeIfPresent(Bool.self, forKey: .shell) ?? false
        refresh = try c.decodeIfPresent(Bool.self, forKey: .refresh) ?? true
    }

    /// The key's presses, or nil without a key or when a part of it can't be read: a key never works by half.
    public var keyPresses: [KeyChord]? { key.flatMap(Self.keyPresses) }

    public static func keyPresses(_ key: String) -> [KeyChord]? {
        guard let chords = KeybindingParser.chords(key), chords.allSatisfy(\.isRealKey) else { return nil }
        return chords
    }

    /// True when the action fits every selected item.
    public func applies(to items: [FileItem]) -> Bool {
        guard !items.isEmpty else { return extensions == ["/"] }
        if extensions.isEmpty { return true }
        return items.allSatisfy { item in
            item.isFolder ? extensions.contains("/") : extensions.contains(item.ext)
        }
    }

    /// The argument lists to run: 1 per item when `each`, else 1 for all. `dir` is the current folder.
    public func invocations(paths: [String], dir: String) -> [[String]] {
        let groups: [[String]] = each ? paths.map { [$0] } : [paths]
        if shell { return (groups.isEmpty ? [[]] : groups).map { shellInvocation(group: $0, dir: dir) } }
        return (groups.isEmpty ? [[]] : groups).map { group in
            var out: [String] = []
            for arg in command {
                if arg == "{paths}" {
                    out.append(contentsOf: group)
                    continue
                }
                let first = group.first ?? dir
                let name = (first as NSString).lastPathComponent
                var a = arg
                a = a.replacingOccurrences(of: "{path}", with: first)
                a = a.replacingOccurrences(of: "{dir}", with: dir)
                a = a.replacingOccurrences(of: "{name}", with: name)
                a = a.replacingOccurrences(of: "{stem}", with: (name as NSString).deletingPathExtension)
                if a.hasPrefix("~/") { a = a.expandingHome }
                out.append(a)
            }
            return out
        }
    }

    /// `shell: true`: the paths never become shell text, so a file named `x; rm -rf ~` or `$(cmd)` stays a name.
    /// The placeholders turn into references to zsh's positional parameters, and the values follow the
    /// script as plain arguments: $1 path, $2 dir, $3 name, $4 stem, $5... paths.
    /// Each reference fits its place in the script: bare, inside "double quotes", or inside 'single quotes'
    /// (closed and reopened around it), so `'{dir}/out.txt'` and `"--in={path}"` still expand.
    func shellInvocation(group: [String], dir: String) -> [String] {
        let first = group.first ?? dir
        let name = (first as NSString).lastPathComponent
        let script = Self.shellScript(command.map { $0.hasPrefix("~/") ? $0.expandingHome : $0 }.joined(separator: " "))
        return ["/bin/zsh", "-lc", script, "zsh", first, dir, name, (name as NSString).deletingPathExtension] + group
    }
}

extension CustomAction {
    static let shellRefs: [(String, String)] = [
        ("{paths}", "${@:5}"), ("{path}", "$1"), ("{dir}", "$2"), ("{name}", "$3"), ("{stem}", "$4"),
    ]

    /// Replaces the placeholders in a shell template with positional parameter references, quoted for
    /// where each one stands.
    static func shellScript(_ template: String) -> String {
        enum Quote { case none, single, double }
        var out = ""
        var quote = Quote.none
        var rest = Substring(template)
        while let c = rest.first {
            if c == "{", let match = shellRefs.first(where: { rest.hasPrefix($0.0) }) {
                let (placeholder, ref) = match
                switch quote {
                case .none: out += "\"\(ref)\""
                case .double: out += ref
                case .single: out += "'\"\(ref)\"'"
                }
                rest = rest.dropFirst(placeholder.count)
                continue
            }
            out.append(c)
            rest = rest.dropFirst()
            switch (quote, c) {
            case (.none, "'"): quote = .single
            case (.single, "'"): quote = .none
            case (.none, "\""): quote = .double
            case (.double, "\""): quote = .none
            case (.none, "\\"), (.double, "\\"):
                // An escaped character never opens or closes a quote.
                if let next = rest.first { out.append(next); rest = rest.dropFirst() }
            default: break
            }
        }
        return out
    }
}

public enum DefaultActions {
    /// Examples for a new ~/.filee/actions.json. Add your own scripts there.
    public static let all: [CustomAction] = [
        CustomAction(name: "Open in TextEdit", command: ["/usr/bin/open", "-a", "TextEdit", "{paths}"],
                     extensions: ["txt", "md", "json", "csv", "log"], each: false, refresh: false),
        CustomAction(name: "Compare 2 files (FileMerge)", command: ["/usr/bin/opendiff", "{paths}"], each: false, refresh: false),
        CustomAction(name: "SHA-256 checksum", command: ["/usr/bin/shasum", "-a", "256", "{path}"], refresh: false),
        CustomAction(name: "Make executable", command: ["/bin/chmod", "+x", "{path}"], extensions: ["sh", "py", "command"]),
    ]

    /// The text written to ~/.filee/actions.json on first launch.
    public static var fileText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let body = (try? enc.encode(all)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        // Filee custom actions (SPEC.md 5.4). Filee reloads this file when you save it.
        // command: program and arguments. Placeholders: {path} {paths} {dir} {name} {stem}. ~ is expanded.
        // extensions: lower-case, without the dot. [] = any file, ["/"] = folders.
        // mode: "background" (status bar shows the result, output in ~/.filee/logs/actions.log) or "terminal" (opens in Ghostty).
        // each: true runs the command once per selected item. key: "ctrl+cmd+u" style, or null.
        // shell: true runs the command through zsh -lc. Filee also copies the selected paths to the clipboard first.

        """ + body + "\n"
    }
}
