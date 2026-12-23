import Foundation

/// Live validation and command preview for editing a `CustomAction`.
public enum ActionCheck {
    public static let placeholders: [String] = ["{path}", "{paths}", "{dir}", "{name}", "{stem}"]

    /// The exact PATH `ActionRunner.execute` uses.
    public static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    public enum FileInfo: Equatable, Sendable {
        case missing
        case folder
        case notExecutable
        case executable
    }

    public enum Field: Equatable, Sendable {
        case name
        case command
        case types
        case shell
        case key
    }

    public enum Level: Equatable, Sendable {
        case error
        case warning
    }

    public enum FixAction: Equatable, Sendable {
        case replaceProgram(String)
        case openApp(path: String)
        case enableShell
    }

    public struct Fix: Equatable, Sendable {
        public let title: String
        public let action: FixAction

        public init(title: String, action: FixAction) {
            self.title = title
            self.action = action
        }
    }

    public struct Finding: Equatable, Sendable {
        public let field: Field
        public let level: Level
        public let text: String
        public let fix: Fix?

        public init(field: Field, level: Level, text: String, fix: Fix? = nil) {
            self.field = field
            self.level = level
            self.text = text
            self.fix = fix
        }
    }

    public struct Draft: Equatable, Sendable {
        public enum AppliesTo: Equatable, Sendable {
            case all
            case folders
            case types(String, includeFolders: Bool)
        }

        public var name: String
        public var commandText: String
        public var shell: Bool
        public var mode: CustomAction.Mode
        public var each: Bool
        public var appliesTo: AppliesTo
        public var refresh: Bool
        public var key: String?

        public init(
            name: String = "",
            commandText: String = "",
            shell: Bool = false,
            mode: CustomAction.Mode = .background,
            each: Bool = true,
            appliesTo: AppliesTo = .all,
            refresh: Bool = true,
            key: String? = nil
        ) {
            self.name = name
            self.commandText = commandText
            self.shell = shell
            self.mode = mode
            self.each = each
            self.appliesTo = appliesTo
            self.refresh = refresh
            self.key = key
        }
    }

    public struct Result: Equatable, Sendable {
        /// Findings ordered with errors first, then warnings.
        public let findings: [Finding]
        /// The resulting action when there are no errors; otherwise `nil`.
        public let action: CustomAction?

        public init(findings: [Finding], action: CustomAction?) {
            self.findings = findings
            self.action = action
        }
    }

    /// Converts an existing `CustomAction` into an editable `Draft`.
    public static func draft(from action: CustomAction) -> Draft {
        let commandText = action.shell
            ? action.command.joined(separator: " ")
            : CommandLineText.text(from: action.command)
        let appliesTo: Draft.AppliesTo
        if action.extensions.isEmpty {
            appliesTo = .all
        } else if action.extensions == ["/"] {
            appliesTo = .folders
        } else {
            let includeFolders = action.extensions.contains("/")
            let exts = action.extensions.filter { $0 != "/" }
            appliesTo = .types(exts.joined(separator: ", "), includeFolders: includeFolders)
        }
        return Draft(
            name: action.name,
            commandText: commandText,
            shell: action.shell,
            mode: action.mode,
            each: action.each,
            appliesTo: appliesTo,
            refresh: action.refresh,
            key: action.key
        )
    }

    /// Parses `"jpg, .PNG; heic"` into `["jpg", "png", "heic"]` (lower-case, no dots, no duplicates, in order).
    public static func parseTypes(_ text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        var seen = Set<String>()
        var out: [String] = []
        for raw in text.components(separatedBy: separators) {
            let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard !clean.isEmpty, clean != "/" else { continue }
            if seen.insert(clean).inserted {
                out.append(clean)
            }
        }
        return out
    }

    /// Builds the command line string for launching an `.app` bundle via `/usr/bin/open -a`.
    public static func appCommand(appPath: String) -> String {
        let escaped = appPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "/usr/bin/open -a \"\(escaped)\" {paths}"
    }

    /// A chosen script as typed text that means the same with and without the shell: `~/bin/tool.sh`, or its whole path
    /// in quotes when a character in it needs them (a `~` inside quotes is only a `~` to the shell).
    public static func scriptText(path: String) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+,:@%"))
        if path.unicodeScalars.allSatisfy(plain.contains) { return path.abbreviatingHome }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The text once Shell is turned on: a `~/` right after a quote becomes the home folder, as it was without the shell.
    public static func shellText(from commandText: String) -> String {
        commandText.replacingOccurrences(of: #"(^|\s)(['"])~/"#, with: "$1$2" + NSRegularExpression.escapedTemplate(for: "~".expandingHome) + "/",
                                         options: .regularExpression)
    }

    /// Replaces the first argument (the program) of a non-shell command line, preserving the remaining arguments.
    public static func replacingProgram(in commandText: String, with program: String) -> String {
        if var args = try? CommandLineText.split(commandText), !args.isEmpty {
            args[0] = program
            return CommandLineText.text(from: args)
        }
        return CommandLineText.text(from: [program])
    }

    /// Looks up a bare program name in `searchPath`.
    public static func defaultFind(program: String) -> String? {
        guard !program.isEmpty, !program.contains("/") else { return nil }
        for dir in searchPath.split(separator: ":") {
            let candidate = (String(dir) as NSString).appendingPathComponent(program)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Inspects a path on disk without running it.
    public static func defaultFileInfo(path: String) -> FileInfo {
        let expanded = path.expandingHome
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else {
            return .missing
        }
        if isDir.boolValue { return .folder }
        return FileManager.default.isExecutableFile(atPath: expanded) ? .executable : .notExecutable
    }

    /// Single-line preview of what the real `invocations(paths:dir:)` would execute.
    public static func preview(action: CustomAction, itemPath: String, dir: String) -> String {
        let args = action.invocations(paths: [itemPath], dir: dir).first ?? []
        return CommandLineText.text(from: args)
    }

    /// Validates a draft against other actions, key bindings and the filesystem callbacks.
    public static func check(
        draft: Draft,
        original: CustomAction? = nil,
        otherActions: [CustomAction],
        bindings: [KeyBinding],
        defaults: [KeyBinding],
        commandTitle: (KeyBinding) -> String = { $0.command },
        fileInfo: (String) -> FileInfo,
        find: (String) -> String?
    ) -> Result {
        var findings: [Finding] = []

        // 1. Name
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            findings.append(Finding(field: .name, level: .error, text: "Enter a name for this action."))
        } else if otherActions.contains(where: { $0.name == trimmedName }) {
            findings.append(Finding(field: .name, level: .error, text: "Another action has this name."))
        }

        // 2. Command
        let trimmedCommand = draft.commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedCommand: [String] = []
        if trimmedCommand.isEmpty {
            findings.append(Finding(field: .command, level: .error, text: "Enter a command to run."))
        } else if draft.shell {
            if let original, original.shell, original.command.joined(separator: " ") == draft.commandText {
                resolvedCommand = original.command
            } else {
                resolvedCommand = [draft.commandText]
            }
        } else {
            do {
                let args = try CommandLineText.split(draft.commandText)
                if args.isEmpty {
                    findings.append(Finding(field: .command, level: .error, text: "Enter a command to run."))
                } else {
                    resolvedCommand = args
                    let program = args[0]
                    if !startsWithPlaceholder(program) {
                        if program.hasPrefix("/") || program.hasPrefix("~/") || program == "~" {
                            switch fileInfo(program.expandingHome) {
                            case .executable:
                                break
                            case .missing:
                                findings.append(Finding(
                                    field: .command,
                                    level: .warning,
                                    text: "Program not found at “\(program)”."
                                ))
                            case .notExecutable:
                                findings.append(Finding(
                                    field: .command,
                                    level: .warning,
                                    text: "“\(program)” isn't executable (run chmod +x)."
                                ))
                            case .folder:
                                if program.lowercased().hasSuffix(".app") {
                                    findings.append(Finding(
                                        field: .command,
                                        level: .error,
                                        text: "An app is a folder: open it with /usr/bin/open -a.",
                                        fix: Fix(title: "Open with this app", action: .openApp(path: program))
                                    ))
                                } else {
                                    findings.append(Finding(
                                        field: .command,
                                        level: .error,
                                        text: "The program is a folder, not a script or app."
                                    ))
                                }
                            }
                        } else {
                            if let found = find(program) {
                                findings.append(Finding(
                                    field: .command,
                                    level: .error,
                                    text: "Use the full path to “\(program)”.",
                                    fix: Fix(title: "Use \(found)", action: .replaceProgram(found))
                                ))
                            } else {
                                findings.append(Finding(
                                    field: .command,
                                    level: .error,
                                    text: "Use a full path (starting with / or ~/). “\(program)” wasn't found."
                                ))
                            }
                        }
                    }

                    // {paths} inside a longer argument stays literal without the shell.
                    if args.contains(where: { $0.contains("{paths}") && $0 != "{paths}" }) {
                        findings.append(Finding(
                            field: .command,
                            level: .warning,
                            text: "{paths} stays as typed when it's part of a longer argument without the shell."
                        ))
                    }

                    // Shell operators without shell enabled.
                    if let shellToken = firstShellOperator(in: args) {
                        findings.append(Finding(
                            field: .shell,
                            level: .warning,
                            text: "\(shellToken) only works through the shell.",
                            fix: Fix(title: "Turn Shell on", action: .enableShell)
                        ))
                    }
                }
            } catch {
                findings.append(Finding(field: .command, level: .error, text: error.localizedDescription))
            }
        }

        // Placeholder warnings (run when command text isn't empty).
        if !trimmedCommand.isEmpty {
            let unknown = unknownPlaceholders(in: draft.commandText)
            for token in unknown {
                findings.append(Finding(
                    field: .command,
                    level: .warning,
                    text: "Unknown placeholder \(token). Use {path}, {paths}, {dir}, {name} or {stem}."
                ))
            }
            if !placeholders.contains(where: { draft.commandText.contains($0) }) {
                findings.append(Finding(
                    field: .command,
                    level: .warning,
                    text: "This runs without the selected files."
                ))
            }
        }

        // 3. File types
        let extensions: [String]
        switch draft.appliesTo {
        case .all:
            extensions = []
        case .folders:
            extensions = ["/"]
        case .types(let raw, let includeFolders):
            let parsed = parseTypes(raw)
            if parsed.isEmpty {
                findings.append(Finding(field: .types, level: .error, text: "Enter at least one file type, like jpg, png."))
            }
            extensions = includeFolders ? parsed + ["/"] : parsed
        }
        // Not touched here: they stay in the order the file has them.
        let kept = original.flatMap { Self.draft(from: $0).appliesTo == draft.appliesTo ? $0.extensions : nil }

        // 4. Key
        let trimmedKey = draft.key?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKey: String? = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
        if let keyStr = resolvedKey {
            if let chords = CustomAction.keyPresses(keyStr) {
                if chords.count == 1 {
                    let chord = chords[0]
                    if let reason = KeybindingRules.reserved(chord) {
                        findings.append(Finding(field: .key, level: .error, text: reason))
                    } else if !KeybindingRules.usable(chord, defaults: defaults) {
                        findings.append(Finding(
                            field: .key,
                            level: .error,
                            text: "Add ⌘ or ⌃, or use a function key: a plain key is for typing in the file list."
                        ))
                    } else {
                        if let other = otherActions.first(where: { $0.keyPresses == [chord] }) {
                            findings.append(Finding(
                                field: .key,
                                level: .error,
                                text: "\(chord.symbols) is used by “\(other.name)”."
                            ))
                        } else if let seq = bindings.first(where: { $0.chords.count > 1 && $0.chords.first == chord }) {
                            findings.append(Finding(
                                field: .key,
                                level: .error,
                                text: "\(chord.symbols) starts \(seq.symbols) (\(commandTitle(seq))). It can't be used alone."
                            ))
                        } else if let otherSeq = otherActions.first(where: {
                            guard let oc = $0.keyPresses else { return false }
                            return oc.count > 1 && oc.first == chord
                        }) {
                            findings.append(Finding(
                                field: .key,
                                level: .error,
                                text: "\(chord.symbols) starts “\(otherSeq.name)”'s key. It can't be used alone."
                            ))
                        } else if let cmd = bindings.first(where: { $0.chords == [chord] && !$0.command.hasPrefix("action:") }) {
                            findings.append(Finding(
                                field: .key,
                                level: .warning,
                                text: "\(chord.symbols) is “\(commandTitle(cmd))”: this action runs instead."
                            ))
                        }
                    }
                } else {
                    // Multi-chord keys written by hand are kept and allowed unless another action or command shares them.
                    if let other = otherActions.first(where: { $0.keyPresses == chords }) {
                        findings.append(Finding(
                            field: .key,
                            level: .error,
                            text: "\(chords.map(\.symbols).joined(separator: " ")) is used by “\(other.name)”."
                        ))
                    } else if let cmd = bindings.first(where: { $0.chords == chords && !$0.command.hasPrefix("action:") }) {
                        findings.append(Finding(
                            field: .key,
                            level: .warning,
                            text: "\(chords.map(\.symbols).joined(separator: " ")) is “\(commandTitle(cmd))”: this action runs instead."
                        ))
                    }
                }
            } else {
                findings.append(Finding(
                    field: .key,
                    level: .warning,
                    text: "This key (“\(keyStr)”) can't be read."
                ))
            }
        }

        // A key written by hand and not touched here never blocks saving the rest: its error is a warning then.
        if resolvedKey != nil, draft.key == original?.key {
            findings = findings.map { $0.field == .key ? Finding(field: .key, level: .warning, text: $0.text, fix: $0.fix) : $0 }
        }

        // Errors first, warnings after, preserving relative order inside each group.
        let ordered = findings.filter { $0.level == .error } + findings.filter { $0.level == .warning }
        let hasErrors = ordered.contains { $0.level == .error }
        let action: CustomAction? = hasErrors ? nil : CustomAction(
            name: trimmedName,
            command: resolvedCommand,
            extensions: kept ?? extensions,
            mode: draft.mode,
            each: draft.each,
            key: resolvedKey,
            shell: draft.shell,
            refresh: draft.refresh
        )
        return Result(findings: ordered, action: action)
    }

    private static func startsWithPlaceholder(_ program: String) -> Bool {
        placeholders.contains { program.hasPrefix($0) }
    }

    private static func firstShellOperator(in args: [String]) -> String? {
        let exact: Set<String> = ["|", ">", ">>", "<", "&&", "||"]
        for arg in args {
            if exact.contains(arg) { return arg }
            if arg.hasSuffix(";") { return ";" }
        }
        return nil
    }

    /// Finds `{word}` placeholders not preceded by `$` that aren't one of Filee's 5 known placeholders.
    private static func unknownPlaceholders(in text: String) -> [String] {
        let scalars = Array(text.unicodeScalars)
        let known = Set(placeholders)
        var seen = Set<String>()
        var out: [String] = []
        var i = 0

        func isWordStart(_ s: Unicode.Scalar) -> Bool {
            (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122) || s == "_"
        }
        func isWordChar(_ s: Unicode.Scalar) -> Bool {
            isWordStart(s) || (s.value >= 48 && s.value <= 57)
        }

        while i < scalars.count {
            if scalars[i] == "{" {
                // Skip shell parameter expansions like ${HOME} or ${@:5}.
                if i > 0, scalars[i - 1] == "$" {
                    i += 1
                    continue
                }
                if i + 1 < scalars.count, isWordStart(scalars[i + 1]) {
                    var j = i + 2
                    while j < scalars.count, isWordChar(scalars[j]) { j += 1 }
                    if j < scalars.count, scalars[j] == "}" {
                        let token = String(String.UnicodeScalarView(scalars[i...j]))
                        if !known.contains(token), seen.insert(token).inserted {
                            out.append(token)
                        }
                        i = j + 1
                        continue
                    }
                }
            }
            i += 1
        }
        return out
    }
}
