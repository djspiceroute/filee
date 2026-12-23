import Foundation

/// Errors thrown by `KeybindingEditor` when `keybindings.json` cannot be edited safely.
public enum KeybindingEditorError: Error, LocalizedError, Equatable, Sendable {
    case invalidArray
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArray:
            return "keybindings.json isn't a valid JSON array."
        case .verificationFailed(let detail):
            return "Couldn't verify the updated keybindings.json: \(detail)"
        }
    }
}

/// Pure text-preserving editor for VS Code-style `keybindings.json` files.
///
/// Comments (`//`, `/* */`), spacing, line endings, unknown entries, and unrelated entries stay byte for byte.
public enum KeybindingEditor {
    /// Replaces `old` chords for `(id, args)` with `newChord`, or adds `newChord` when `old` is `nil`.
    public static func replace(
        fileText: String,
        defaults: [KeyBinding],
        old: [KeyChord]?,
        with newChord: KeyChord,
        id: String,
        args: String? = nil
    ) throws -> String {
        let base = normalizedBase(fileText)
        let beforeBindings = try validateAndParseBindings(base, defaults: defaults)
        let newChords = [newChord]
        if let old, old == newChords {
            return fileText
        }

        var text = base
        let elements = try scanTopLevelArray(text).elements

        // Which entries go (any command's on newChords, and "-id" for them), and which get the new key in place (this
        // command's on old, so their comments, `when` and whole `args` stay).
        let backToDefault = defaults.contains(KeyBinding(chords: newChords, command: id, args: args))
        var removeIndices: [Int] = []
        var changeIndices = Set<Int>()
        for (index, el) in elements.enumerated() {
            guard let obj = el.object,
                  let keyStr = obj["key"] as? String,
                  let cmd = obj["command"] as? String,
                  let chords = KeybindingParser.chords(keyStr) else { continue }
            let entryArgs = KeybindingParser.args(of: obj)
            if chords == newChords {
                if !cmd.hasPrefix("-") || cmd == "-\(id)" {
                    removeIndices.append(index)
                }
            } else if let old, chords == old, cmd == id, entryArgs == args {
                // Back on its default key, an entry that says nothing else has no reason to stay.
                if backToDefault, isPlain(obj) { removeIndices.append(index) } else { changeIndices.insert(index) }
            }
        }

        // From the last to the first, so the indices stay right.
        for index in (removeIndices + changeIndices).sorted(by: >) {
            text = changeIndices.contains(index)
                ? try changeKey(at: index, to: chordString(newChords), in: text)
                : try removeElement(at: index, in: text)
        }

        // Check whether adding "-id" for old or adding positive entry for newChords is needed.
        var afterRemove = KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
        let needNegativeOld: Bool
        if let old, old != newChords {
            needNegativeOld = afterRemove.contains { $0.chords == old && $0.command == id && $0.args == args }
        } else {
            needNegativeOld = false
        }

        if needNegativeOld, let old {
            let entryText = formatEntry(key: chordString(old), command: "-\(id)", args: nil)
            text = try appendElement(entryText, to: text)
            afterRemove = KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
        }

        let newAlreadyMatches = afterRemove.filter { $0.chords == newChords } == [KeyBinding(chords: newChords, command: id, args: args)]
        if !newAlreadyMatches {
            let entryText = formatEntry(key: chordString(newChords), command: id, args: args)
            text = try appendElement(entryText, to: text)
        }

        let parsed = try validateAndParseBindings(text, defaults: defaults)
        let target = KeyBinding(chords: newChords, command: id, args: args)
        guard parsed.filter({ $0.chords == newChords }) == [target] else {
            throw KeybindingEditorError.verificationFailed("Expected \(newChord.symbols) to run \(id).")
        }
        if let old, old != newChords {
            guard !parsed.contains(where: { $0.chords == old && $0.command == id && $0.args == args }) else {
                throw KeybindingEditorError.verificationFailed("Old key \(chordString(old)) is still bound to \(id).")
            }
        }
        for b in beforeBindings where b.chords != newChords && b.chords != old {
            guard parsed.contains(b) else {
                throw KeybindingEditorError.verificationFailed("Unrelated binding \(b.symbols) changed.")
            }
        }
        return text
    }

    /// Removes `chords` from `(id, args)`. Writes `"-id"` if `chords` would otherwise come back from `defaults`.
    public static func remove(
        fileText: String,
        defaults: [KeyBinding],
        chords: [KeyChord],
        id: String,
        args: String? = nil
    ) throws -> String {
        let base = normalizedBase(fileText)
        let beforeBindings = try validateAndParseBindings(base, defaults: defaults)

        var text = base
        let elements = try scanTopLevelArray(text).elements
        var removeIndices: [Int] = []
        for (index, el) in elements.enumerated() {
            guard let obj = el.object,
                  let keyStr = obj["key"] as? String,
                  let cmd = obj["command"] as? String,
                  let parsedChords = KeybindingParser.chords(keyStr) else { continue }
            if parsedChords == chords, cmd == id, KeybindingParser.args(of: obj) == args {
                removeIndices.append(index)
            }
        }

        for index in removeIndices.sorted(by: >) {
            text = try removeElement(at: index, in: text)
        }

        let afterRemove = KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
        if afterRemove.contains(where: { $0.chords == chords && $0.command == id && $0.args == args }) {
            let entryText = formatEntry(key: chordString(chords), command: "-\(id)", args: nil)
            text = try appendElement(entryText, to: text)
        }

        let parsed = try validateAndParseBindings(text, defaults: defaults)
        guard !parsed.contains(where: { $0.chords == chords && $0.command == id && $0.args == args }) else {
            throw KeybindingEditorError.verificationFailed("\(chordString(chords)) is still bound to \(id).")
        }
        for b in beforeBindings where b.chords != chords {
            guard parsed.contains(b) else {
                throw KeybindingEditorError.verificationFailed("Unrelated binding \(b.symbols) changed.")
            }
        }
        return text
    }

    /// Restores `(id, args)` to its default keys, removing any overrides (even on another command using that default key).
    public static func reset(
        fileText: String,
        defaults: [KeyBinding],
        id: String,
        args: String? = nil
    ) throws -> String {
        let base = normalizedBase(fileText)
        _ = try validateAndParseBindings(base, defaults: defaults)

        let myDefaults = defaults.filter { $0.command == id && $0.args == args }
        let myDefaultChords = Set(myDefaults.map(\.chords))

        var text = base
        let elements = try scanTopLevelArray(text).elements
        var removeIndices: [Int] = []
        for (index, el) in elements.enumerated() {
            guard let obj = el.object,
                  let keyStr = obj["key"] as? String,
                  let cmd = obj["command"] as? String,
                  let parsedChords = KeybindingParser.chords(keyStr) else { continue }
            let entryArgs = KeybindingParser.args(of: obj)
            let isMine = (cmd == id && entryArgs == args)
            let isMyNegative = (cmd == "-\(id)" && myDefaultChords.contains(parsedChords))
            let stealsMyDefault = (!cmd.hasPrefix("-") && myDefaultChords.contains(parsedChords))
            if isMine || isMyNegative || stealsMyDefault {
                removeIndices.append(index)
            }
        }

        for index in removeIndices.sorted(by: >) {
            text = try removeElement(at: index, in: text)
        }

        let parsed = try validateAndParseBindings(text, defaults: defaults)
        for d in myDefaults {
            guard parsed.contains(d) else {
                throw KeybindingEditorError.verificationFailed("Default \(d.symbols) was not restored for \(id).")
            }
        }
        let actualChords = Set(parsed.filter { $0.command == id && $0.args == args }.map(\.chords))
        guard actualChords == myDefaultChords else {
            throw KeybindingEditorError.verificationFailed("Keys for \(id) don't match its defaults.")
        }
        return text
    }

    /// Removes every entry from the top-level array while keeping all comments byte for byte.
    public static func resetAll(fileText: String, defaults: [KeyBinding]) throws -> String {
        let base = normalizedBase(fileText)
        _ = try validateAndParseBindings(base, defaults: defaults)

        var text = base
        let count = try scanTopLevelArray(text).elements.count
        for index in stride(from: count - 1, through: 0, by: -1) {
            text = try removeElement(at: index, in: text)
        }

        let parsed = try validateAndParseBindings(text, defaults: defaults)
        guard parsed == defaults else {
            throw KeybindingEditorError.verificationFailed("Result does not match defaults.")
        }
        return text
    }

    // MARK: Formatting & Parsing Helpers

    public static func isValidArray(_ fileText: String) -> Bool {
        let base = normalizedBase(fileText)
        guard (try? JSONC.object(from: Data(base.utf8))) is [[String: Any]],
              (try? scanTopLevelArray(base)) != nil else {
            return false
        }
        return true
    }

    static func normalizedBase(_ text: String) -> String {
        JSONArrayText.normalizedBase(text)
    }

    static func validateAndParseBindings(_ text: String, defaults: [KeyBinding]) throws -> [KeyBinding] {
        guard (try? JSONC.object(from: Data(text.utf8))) is [[String: Any]] else {
            throw KeybindingEditorError.invalidArray
        }
        _ = try scanTopLevelArray(text)
        return KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
    }

    static func chordString(_ chords: [KeyChord]) -> String {
        chords.map(\.description).joined(separator: " ")
    }

    static func formatEntry(key: String, command: String, args: String?) -> String {
        var s = "{ \"key\": \"\(jsonEscape(key))\", \"command\": \"\(jsonEscape(command))\""
        if let args {
            s += ", \"args\": \"\(jsonEscape(args))\""
        }
        return s + " }"
    }

    public static func jsonEscape(_ string: String) -> String {
        JSONArrayText.jsonEscape(string)
    }

    // MARK: Scanner (shared via JSONArrayText)

    static func scanTopLevelArray(_ text: String) throws -> JSONArrayText.ScannedArray {
        do {
            return try JSONArrayText.scanTopLevelArray(text)
        } catch {
            throw KeybindingEditorError.invalidArray
        }
    }

    /// Only what this editor writes itself: a key, a command and plain-text args.
    private static func isPlain(_ object: [String: Any]) -> Bool {
        Set(object.keys).isSubset(of: ["key", "command", "args"]) && (object["args"] == nil || object["args"] is String)
    }

    // MARK: Text edits

    /// Writes another key into an entry and leaves the rest of it as it is.
    private static func changeKey(at index: Int, to key: String, in text: String) throws -> String {
        let el = try scanTopLevelArray(text).elements[index]
        let b = Array(text.utf8)
        guard let value = JSONArrayText.memberValueRange(named: "key", in: b, element: el.range),
              b[value.lowerBound] == UInt8(ascii: "\"") else {
            throw KeybindingEditorError.verificationFailed("The entry's key wasn't found.")
        }
        do {
            return try JSONArrayText.setMember("key", to: JSONArrayText.jsonString(key), ofElement: index, in: text, addIfMissing: false)
        } catch {
            throw KeybindingEditorError.invalidArray
        }
    }

    /// Takes 1 element out with its comma, and its line when nothing else is left on it. Comments stay, its own too.
    private static func removeElement(at index: Int, in text: String) throws -> String {
        do {
            return try JSONArrayText.removeElement(at: index, in: text)
        } catch {
            throw KeybindingEditorError.invalidArray
        }
    }

    /// Adds an entry on its own line before the closing bracket.
    private static func appendElement(_ entry: String, to text: String) throws -> String {
        do {
            return try JSONArrayText.appendElement(entry, to: text)
        } catch {
            throw KeybindingEditorError.invalidArray
        }
    }
}

/// Which keys can be recorded, and who has a key already. Moving a key after a question is Strata Files' idea.
public enum KeybindingRules {
    public enum Clash: Equatable, Sendable {
        case command(KeyBinding)
        case sequence(KeyBinding)
    }

    private static let functionKeys: Set<String> = Set((1...15).map { "f\($0)" })

    /// Keys the Edit menu itself answers, for files and for text being edited: they always work, so they never move.
    public static let menuKeys: [String: KeyChord] = [
        "copy": KeyChord(key: "c", cmd: true), "undo": KeyChord(key: "z", cmd: true),
        "redo": KeyChord(key: "z", cmd: true, shift: true), "selectAll": KeyChord(key: "a", cmd: true),
    ]

    private static let reservedKeys: [(key: String, reason: String)] = [
        ("cmd+d", "is kept for the macOS App Shortcut on Edit > Copy"),
        ("cmd+f", "is kept for the macOS App Shortcut on Edit > Paste"),
        ("cmd+c", "is kept for Edit > Copy"), ("cmd+x", "is kept for Edit > Cut"), ("cmd+v", "is kept for Edit > Paste"),
        ("cmd+z", "is kept for Edit > Undo"), ("shift+cmd+z", "is kept for Edit > Redo"),
        ("cmd+a", "is kept for Edit > Select All"),
        ("cmd+q", "is kept for Quit Filee"), ("cmd+m", "is kept for Minimize"),
        ("cmd+space", "belongs to macOS (Spotlight)"), ("ctrl+cmd+space", "belongs to macOS (Emoji & Symbols)"),
        ("cmd+tab", "belongs to macOS (switching apps)"), ("shift+cmd+tab", "belongs to macOS (switching apps)"),
        ("cmd+`", "belongs to macOS (switching windows)"),
        ("shift+cmd+3", "belongs to macOS (screenshots)"), ("shift+cmd+4", "belongs to macOS (screenshots)"),
        ("shift+cmd+5", "belongs to macOS (screenshots)"),
        ("ctrl+cmd+q", "belongs to macOS (Lock Screen)"), ("alt+cmd+escape", "belongs to macOS (Force Quit)"),
    ]

    /// Why a key can never be recorded, or nil when it can.
    public static func reserved(_ chord: KeyChord) -> String? {
        reservedKeys.first { KeyChord($0.key) == chord }.map { "\(chord.symbols) \($0.reason)." }
    }

    /// ⌘ or ⌃ in it, F1 to F15, or a key a default uses alone (↩, ⇥, Space): a plain letter would break typing in the list.
    public static func usable(_ chord: KeyChord, defaults: [KeyBinding]) -> Bool {
        // Keys without a name here (F16, Help) arrive as private characters no file should hold.
        guard let c = chord.key.unicodeScalars.first, c.value >= 0x20, !(0xE000...0xF8FF).contains(c.value) else { return false }
        return chord.cmd || chord.ctrl || functionKeys.contains(chord.key) || defaults.contains { $0.chords == [chord] }
    }

    /// A tooltip's key, "New Tab (⌘T)", as the key map has it: `bound` holds the command's keys, `shown` the one to name.
    /// The words stay as written while their key still works; without any key the brackets go.
    public static func tip(_ text: String, bound: [String], shown: String?) -> String {
        guard let r = text.range(of: #" \((?:[⌃⌥⇧⌘]+[^⌃⌥⇧⌘ )]+|F[0-9]+|Space)\)"#, options: .regularExpression) else { return text }
        if bound.contains(String(text[r].dropFirst(2).dropLast())) { return text }
        return text.replacingCharacters(in: r, with: shown.map { " (\($0))" } ?? "")
    }

    /// Detects whether `chord` clashes with an existing binding or starts a multi-chord sequence.
    public static func clash(_ chord: KeyChord, bindings: [KeyBinding], for id: String, args: String? = nil) -> Clash? {
        if let seq = bindings.first(where: { $0.chords.count > 1 && $0.chords.first == chord }) {
            return .sequence(seq)
        }
        if let other = bindings.first(where: { $0.chords == [chord] && !($0.command == id && $0.args == args) }) {
            return .command(other)
        }
        return nil
    }
}
