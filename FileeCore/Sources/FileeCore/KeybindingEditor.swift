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

        // Decide which existing entries to remove (positive entries of newChords for any command,
        // negative entries of "-id" for newChords, and positive entries of (id, args) for old).
        var removeIndices: [Int] = []
        for (index, el) in elements.enumerated() {
            guard let obj = el.object,
                  let keyStr = obj["key"] as? String,
                  let cmd = obj["command"] as? String,
                  let chords = parseChords(keyStr) else { continue }
            let entryArgs = extractArgs(from: obj)
            if chords == newChords {
                if !cmd.hasPrefix("-") || cmd == "-\(id)" {
                    removeIndices.append(index)
                }
            } else if let old, chords == old, cmd == id, entryArgs == args {
                removeIndices.append(index)
            }
        }

        for index in removeIndices.sorted(by: >) {
            let scanned = try scanTopLevelArray(text)
            text = removeElement(at: index, in: text, scanned: scanned)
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
            let scanned = try scanTopLevelArray(text)
            let entryText = formatEntry(key: chordString(old), command: "-\(id)", args: nil)
            text = appendElement(entryText, to: text, scanned: scanned)
            afterRemove = KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
        }

        let newAlreadyMatches = afterRemove.filter { $0.chords == newChords } == [KeyBinding(chords: newChords, command: id, args: args)]
        if !newAlreadyMatches {
            let scanned = try scanTopLevelArray(text)
            let entryText = formatEntry(key: chordString(newChords), command: id, args: args)
            text = appendElement(entryText, to: text, scanned: scanned)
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
                  let parsedChords = parseChords(keyStr) else { continue }
            if parsedChords == chords, cmd == id, extractArgs(from: obj) == args {
                removeIndices.append(index)
            }
        }

        for index in removeIndices.sorted(by: >) {
            let scanned = try scanTopLevelArray(text)
            text = removeElement(at: index, in: text, scanned: scanned)
        }

        let afterRemove = KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
        if afterRemove.contains(where: { $0.chords == chords && $0.command == id && $0.args == args }) {
            let scanned = try scanTopLevelArray(text)
            let entryText = formatEntry(key: chordString(chords), command: "-\(id)", args: nil)
            text = appendElement(entryText, to: text, scanned: scanned)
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
                  let parsedChords = parseChords(keyStr) else { continue }
            let entryArgs = extractArgs(from: obj)
            let isMine = (cmd == id && entryArgs == args)
            let isMyNegative = (cmd == "-\(id)" && myDefaultChords.contains(parsedChords))
            let stealsMyDefault = (!cmd.hasPrefix("-") && myDefaultChords.contains(parsedChords))
            if isMine || isMyNegative || stealsMyDefault {
                removeIndices.append(index)
            }
        }

        for index in removeIndices.sorted(by: >) {
            let scanned = try scanTopLevelArray(text)
            text = removeElement(at: index, in: text, scanned: scanned)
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
            let scanned = try scanTopLevelArray(text)
            text = removeElement(at: index, in: text, scanned: scanned)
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
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "[]\n" : text
    }

    static func validateAndParseBindings(_ text: String, defaults: [KeyBinding]) throws -> [KeyBinding] {
        guard (try? JSONC.object(from: Data(text.utf8))) is [[String: Any]] else {
            throw KeybindingEditorError.invalidArray
        }
        _ = try scanTopLevelArray(text)
        return KeybindingParser.parse(Data(text.utf8), defaults: defaults).bindings
    }

    static func parseChords(_ key: String) -> [KeyChord]? {
        let parts = key.split(separator: " ")
        let chords = parts.compactMap { KeyChord(String($0)) }
        guard !chords.isEmpty, chords.count == parts.count else { return nil }
        return chords
    }

    static func chordString(_ chords: [KeyChord]) -> String {
        chords.map(\.description).joined(separator: " ")
    }

    /// Matches `KeybindingParser.parse`'s `args` extraction.
    static func extractArgs(from entry: [String: Any]) -> String? {
        guard let a = entry["args"] else { return nil }
        if let s = a as? String { return s }
        if let d = a as? [String: Any], let snip = d["snippet"] as? String { return snip }
        if let d = a as? [String: Any], let text = d["text"] as? String { return text }
        if let d = a as? [String: Any], let path = d["path"] as? String { return path }
        return nil
    }

    static func formatEntry(key: String, command: String, args: String?) -> String {
        var s = "{ \"key\": \"\(jsonEscape(key))\", \"command\": \"\(jsonEscape(command))\""
        if let args {
            s += ", \"args\": \"\(jsonEscape(args))\""
        }
        return s + " }"
    }

    public static func jsonEscape(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.count)
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: JSONC Array Scanner

    struct Element {
        let range: Range<String.Index>
        let trailingComma: String.Index?
        let hasCommentBeforeTrailingComma: Bool
        let object: [String: Any]?
    }

    struct ScannedArray {
        let openBracket: String.Index
        let closeBracket: String.Index
        let elements: [Element]
    }

    static func scanTopLevelArray(_ text: String) throws -> ScannedArray {
        var i = text.startIndex
        func skipWSAndComments(_ idx: inout String.Index, sawComment: inout Bool) {
            while idx < text.endIndex {
                let c = text[idx]
                if c == " " || c == "\t" || c == "\r" || c == "\n" {
                    idx = text.index(after: idx)
                    continue
                }
                if c == "/", let next = text.index(idx, offsetBy: 1, limitedBy: text.endIndex), next < text.endIndex {
                    if text[next] == "/" {
                        sawComment = true
                        idx = text.index(after: next)
                        while idx < text.endIndex && text[idx] != "\n" && text[idx] != "\r" {
                            idx = text.index(after: idx)
                        }
                        continue
                    }
                    if text[next] == "*" {
                        sawComment = true
                        idx = text.index(after: next)
                        while idx < text.endIndex {
                            if text[idx] == "*",
                               let after = text.index(idx, offsetBy: 1, limitedBy: text.endIndex),
                               after < text.endIndex,
                               text[after] == "/" {
                                idx = text.index(after: after)
                                break
                            }
                            idx = text.index(after: idx)
                        }
                        continue
                    }
                }
                break
            }
        }

        var dummy = false
        skipWSAndComments(&i, sawComment: &dummy)
        guard i < text.endIndex, text[i] == "[" else {
            throw KeybindingEditorError.invalidArray
        }
        let openBracket = i
        i = text.index(after: i)

        var elements: [Element] = []
        while i < text.endIndex {
            skipWSAndComments(&i, sawComment: &dummy)
            guard i < text.endIndex else { throw KeybindingEditorError.invalidArray }
            if text[i] == "]" {
                return ScannedArray(openBracket: openBracket, closeBracket: i, elements: elements)
            }

            let elemStart = i
            var depth = 0
            var inString = false
            var elemEnd: String.Index?

            while i < text.endIndex {
                let c = text[i]
                if inString {
                    if c == "\\" {
                        i = text.index(after: i)
                        if i < text.endIndex { i = text.index(after: i) }
                        continue
                    }
                    if c == "\"" { inString = false }
                    i = text.index(after: i)
                    continue
                }
                if c == "/" , let next = text.index(i, offsetBy: 1, limitedBy: text.endIndex), next < text.endIndex {
                    if text[next] == "/" {
                        i = text.index(after: next)
                        while i < text.endIndex && text[i] != "\n" && text[i] != "\r" {
                            i = text.index(after: i)
                        }
                        continue
                    }
                    if text[next] == "*" {
                        i = text.index(after: next)
                        while i < text.endIndex {
                            if text[i] == "*",
                               let after = text.index(i, offsetBy: 1, limitedBy: text.endIndex),
                               after < text.endIndex,
                               text[after] == "/" {
                                i = text.index(after: after)
                                break
                            }
                            i = text.index(after: i)
                        }
                        continue
                    }
                }
                if c == "\"" {
                    inString = true
                    i = text.index(after: i)
                    continue
                }
                if c == "{" || c == "[" {
                    depth += 1
                    i = text.index(after: i)
                    continue
                }
                if c == "}" || c == "]" {
                    if depth == 0 && c == "]" {
                        elemEnd = trimTrailingWS(in: text, from: elemStart, to: i)
                        break
                    }
                    depth -= 1
                    i = text.index(after: i)
                    if depth == 0 {
                        elemEnd = i
                        break
                    }
                    continue
                }
                if depth == 0 && c == "," {
                    elemEnd = trimTrailingWS(in: text, from: elemStart, to: i)
                    break
                }
                i = text.index(after: i)
            }

            guard let end = elemEnd else { throw KeybindingEditorError.invalidArray }
            var afterElem = end
            var sawComment = false
            skipWSAndComments(&afterElem, sawComment: &sawComment)
            var trailingComma: String.Index?
            if afterElem < text.endIndex && text[afterElem] == "," {
                trailingComma = afterElem
                i = text.index(after: afterElem)
            } else {
                i = afterElem
            }

            let slice = String(text[elemStart..<end])
            let obj = (try? JSONC.object(from: Data(slice.utf8))) as? [String: Any]
            elements.append(Element(range: elemStart..<end,
                                    trailingComma: trailingComma,
                                    hasCommentBeforeTrailingComma: sawComment,
                                    object: obj))
        }
        throw KeybindingEditorError.invalidArray
    }

    private static func trimTrailingWS(in text: String, from start: String.Index, to end: String.Index) -> String.Index {
        var idx = end
        while idx > start {
            let prev = text.index(before: idx)
            let c = text[prev]
            if c == " " || c == "\t" || c == "\r" || c == "\n" {
                idx = prev
            } else {
                break
            }
        }
        return idx
    }

    // MARK: Text Edits

    private static func lineEnding(in text: String) -> String {
        text.contains("\r\n") ? "\r\n" : "\n"
    }

    private static func lineStart(of index: String.Index, in text: String) -> String.Index {
        var idx = index
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev] == "\n" || text[prev] == "\r" {
                return idx
            }
            idx = prev
        }
        return text.startIndex
    }

    private static func lineEndIncludingNewline(of index: String.Index, in text: String) -> (contentEnd: String.Index, lineEnd: String.Index) {
        var idx = index
        while idx < text.endIndex {
            let c = text[idx]
            if c == "\r" {
                let next = text.index(after: idx)
                if next < text.endIndex && text[next] == "\n" {
                    return (idx, text.index(after: next))
                }
                return (idx, next)
            }
            if c == "\n" {
                return (idx, text.index(after: idx))
            }
            idx = text.index(after: idx)
        }
        return (text.endIndex, text.endIndex)
    }

    private static func isHorizontalWhitespaceOnly(_ slice: Substring) -> Bool {
        slice.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func removeElement(at index: Int, in text: String, scanned: ScannedArray) -> String {
        let el = scanned.elements[index]
        var s = text

        let prevCommaOffset: Int? = (el.trailingComma == nil && index > 0)
            ? scanned.elements[index - 1].trailingComma.map { text.utf8.distance(from: text.startIndex, to: $0) }
            : nil
        let cutStartOffset = text.utf8.distance(from: text.startIndex, to: el.range.lowerBound)
        let cutEndOffset: Int
        let separateTrailingCommaOffset: Int?
        if let comma = el.trailingComma {
            if el.hasCommentBeforeTrailingComma {
                cutEndOffset = text.utf8.distance(from: text.startIndex, to: el.range.upperBound)
                separateTrailingCommaOffset = text.utf8.distance(from: text.startIndex, to: comma)
            } else {
                cutEndOffset = text.utf8.distance(from: text.startIndex, to: text.index(after: comma))
                separateTrailingCommaOffset = nil
            }
        } else {
            cutEndOffset = text.utf8.distance(from: text.startIndex, to: el.range.upperBound)
            separateTrailingCommaOffset = nil
        }

        // Edit strictly right-to-left using UTF-8 offsets so indices are never invalidated.
        if let commaOff = separateTrailingCommaOffset {
            let idx = s.utf8.index(s.startIndex, offsetBy: commaOff)
            s.remove(at: idx)
        }
        let startIdx = s.utf8.index(s.startIndex, offsetBy: cutStartOffset)
        let endIdx = s.utf8.index(s.startIndex, offsetBy: cutEndOffset)
        s.removeSubrange(startIdx..<endIdx)

        // If the line where the element sat is now only horizontal whitespace, remove that whole line.
        let ls = lineStart(of: s.utf8.index(s.startIndex, offsetBy: cutStartOffset), in: s)
        let (contentEnd, le) = lineEndIncludingNewline(of: ls, in: s)
        if ls < le, isHorizontalWhitespaceOnly(s[ls..<contentEnd]) {
            s.removeSubrange(ls..<le)
        }

        if let prevOff = prevCommaOffset {
            let idx = s.utf8.index(s.startIndex, offsetBy: prevOff)
            s.remove(at: idx)
        }
        return s
    }

    private static func appendElement(_ entryText: String, to text: String, scanned: ScannedArray) -> String {
        var s = text
        let eol = lineEnding(in: s)
        let line = "  " + entryText + eol

        // Insert right-to-left so the earlier insertion index stays valid.
        let closeIdx = scanned.closeBracket
        let closeLineStart = lineStart(of: closeIdx, in: s)
        let beforeClose = s[closeLineStart..<closeIdx]
        if isHorizontalWhitespaceOnly(beforeClose) {
            s.insert(contentsOf: line, at: closeLineStart)
        } else {
            s.insert(contentsOf: eol + line, at: closeIdx)
        }

        if let last = scanned.elements.last, last.trailingComma == nil {
            s.insert(",", at: last.range.upperBound)
        }
        return s
    }
}

/// Pure rules for recording and checking keyboard shortcuts.
/// Clash rules adapted from Strata Files (MIT, © 2026 Cristian Pufu).
public enum KeybindingRules {
    public enum Clash: Equatable, Sendable {
        case command(KeyBinding)
        case sequence(KeyBinding)
    }

    private static let functionKeys: Set<String> = Set((1...15).map { "f\($0)" })

    /// Returns a human-readable reason when a chord can never be recorded, or `nil` if allowed.
    public static func reserved(_ chord: KeyChord) -> String? {
        if chord == KeyChord(key: "d", cmd: true) {
            return "⌘D is kept for the macOS App Shortcut on Edit > Copy."
        }
        if chord == KeyChord(key: "f", cmd: true) {
            return "⌘F is kept for the macOS App Shortcut on Edit > Paste."
        }
        if chord == KeyChord(key: "c", cmd: true) {
            return "⌘C is kept for Edit > Copy."
        }
        if chord == KeyChord(key: "x", cmd: true) {
            return "⌘X is kept for Edit > Cut."
        }
        if chord == KeyChord(key: "v", cmd: true) {
            return "⌘V is kept for Edit > Paste."
        }
        if chord == KeyChord(key: "q", cmd: true) {
            return "⌘Q is kept for Quit Filee."
        }
        if chord == KeyChord(key: "m", cmd: true) {
            return "⌘M is kept for Minimize."
        }
        if chord == KeyChord(key: "space", cmd: true) {
            return "⌘Space is used by macOS (Spotlight)."
        }
        if chord == KeyChord(key: "space", cmd: true, ctrl: true) {
            return "⌃⌘Space is used by macOS (Emoji & Symbols)."
        }
        if chord == KeyChord(key: "tab", cmd: true) {
            return "⌘Tab is used by macOS (App Switcher)."
        }
        if chord == KeyChord(key: "tab", cmd: true, shift: true) {
            return "⇧⌘Tab is used by macOS (App Switcher)."
        }
        if chord == KeyChord(key: "`", cmd: true) {
            return "⌘` is used by macOS (Switch Windows)."
        }
        if chord == KeyChord(key: "3", cmd: true, shift: true) {
            return "⇧⌘3 is used by macOS (Screenshot)."
        }
        if chord == KeyChord(key: "4", cmd: true, shift: true) {
            return "⇧⌘4 is used by macOS (Screenshot)."
        }
        if chord == KeyChord(key: "5", cmd: true, shift: true) {
            return "⇧⌘5 is used by macOS (Screenshot)."
        }
        if chord == KeyChord(key: "q", cmd: true, ctrl: true) {
            return "⌃⌘Q is used by macOS (Lock Screen)."
        }
        if chord == KeyChord(key: "escape", cmd: true, alt: true) {
            return "⌥⌘Esc is used by macOS (Force Quit)."
        }
        return nil
    }

    /// True when the chord is safe to bind as a shortcut (⌘/⌃ modifier, F1–F15, or a chord already used by a default).
    public static func usable(_ chord: KeyChord, defaults: [KeyBinding]) -> Bool {
        guard !chord.key.isEmpty else { return false }
        if chord.cmd || chord.ctrl { return true }
        if functionKeys.contains(chord.key) { return true }
        return defaults.contains { $0.chords == [chord] }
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
