import CoreFoundation
import Foundation

/// Human-readable errors thrown when `actions.json` can't be read or edited safely.
public enum ActionsFileError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON(line: Int?, detail: String)
    case invalidAction(index: Int, name: String?, detail: String)
    case changed(String)
    case taken(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let line, let detail):
            if let line { return "Line \(line): \(detail)" }
            return detail
        case .invalidAction(let index, let name, let detail):
            if let name, !name.isEmpty {
                return "Action \(index + 1) (“\(name)”) \(detail)"
            }
            return "Action \(index + 1) \(detail)"
        case .changed(let detail), .taken(let detail):
            return detail
        case .verificationFailed(let detail):
            return "Couldn't verify the updated actions.json: \(detail)"
        }
    }
}

/// Pure text-preserving editor for `~/.filee/actions.json`.
///
/// Comments (`//`, `/* */`), spacing, line endings, unknown members and unrelated actions stay byte for byte.
public enum ActionsEditor {
    public struct Entry: Equatable, Sendable {
        public let index: Int
        public let action: CustomAction

        public init(index: Int, action: CustomAction) {
            self.index = index
            self.action = action
        }
    }

    private static let changedMessage = "This action changed in actions.json. Close and reopen it to try again."

    /// Parses and validates `actions.json`. A blank file has no actions.
    public static func load(_ text: String) throws -> [Entry] {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        if let openLine = JSONArrayText.unclosedBlockCommentLine(text) {
            throw ActionsFileError.invalidJSON(line: openLine, detail: "A comment isn't closed.")
        }
        let clean = JSONC.strip(text)
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: Data(clean.utf8), options: [.fragmentsAllowed])
        } catch {
            let (line, detail) = parseJSONError(error, in: clean)
            throw ActionsFileError.invalidJSON(line: line, detail: detail)
        }
        guard let array = rawObject as? [Any] else {
            throw ActionsFileError.invalidJSON(line: 1, detail: "actions.json must be a JSON array.")
        }
        for (index, item) in array.enumerated() {
            try validate(item, at: index)
        }
        let decoded: [CustomAction]
        do {
            decoded = try JSONDecoder().decode([CustomAction].self, from: Data(clean.utf8))
        } catch {
            throw ActionsFileError.invalidJSON(line: nil, detail: error.localizedDescription)
        }
        return decoded.enumerated().map { Entry(index: $0.offset, action: $0.element) }
    }

    /// Appends a new action in multi-line style, including only `name`, `command` and non-default members.
    public static func add(_ action: CustomAction, to fileText: String) throws -> String {
        let existing = try load(fileText).map(\.action)
        try checkFree(name: action.name, keyOf: action, among: existing)
        let base = JSONArrayText.normalizedBase(fileText)
        let eol = JSONArrayText.eol(of: base)
        let formatted = formatNewAction(action, eol: eol)
        let updated: String
        do {
            updated = try JSONArrayText.appendElement(formatted, to: base)
        } catch {
            throw ActionsFileError.invalidJSON(line: nil, detail: "actions.json must be a JSON array.")
        }
        try verify(updated, equals: existing + [action])
        return updated
    }

    /// Updates only the members that changed compared to `original`.
    /// Guards against concurrent disk edits using `original`.
    public static func update(at index: Int, original: CustomAction, to action: CustomAction, in fileText: String) throws -> String {
        let entries = try load(fileText)
        let targetIndex = try resolveIndex(index: index, original: original, in: entries)
        if original == action { return fileText }

        var expected = entries.map(\.action)
        expected[targetIndex] = action

        let others = entries.filter { $0.index != targetIndex }.map(\.action)
        try checkFree(name: action.name == original.name ? nil : action.name,
                      keyOf: action.key == original.key ? nil : action, among: others)

        var text = fileText
        let scanned: JSONArrayText.ScannedArray
        do {
            scanned = try JSONArrayText.scanTopLevelArray(text)
        } catch {
            throw ActionsFileError.invalidJSON(line: nil, detail: "actions.json must be a JSON array.")
        }
        guard scanned.elements.indices.contains(targetIndex) else {
            throw ActionsFileError.changed(changedMessage)
        }
        let origBytes = Array(text.utf8)
        let elRange = scanned.elements[targetIndex].range
        func hasMember(_ name: String) -> Bool {
            JSONArrayText.memberValueRange(named: name, in: origBytes, element: elRange) != nil
        }

        let updates: [(name: String, json: String, addIfMissing: Bool)] = changedMembers(
            from: original,
            to: action,
            hasMember: hasMember
        )
        for u in updates {
            do {
                // An array of words changes word by word: comments and line breaks between them stay.
                if let words = u.name == "command" ? action.command : u.name == "extensions" ? action.extensions : nil,
                   let edited = try JSONArrayText.setStrings(words, ofMember: u.name, ofElement: targetIndex, in: text) {
                    text = edited
                    continue
                }
                text = try JSONArrayText.setMember(u.name, to: u.json, ofElement: targetIndex, in: text, addIfMissing: u.addIfMissing)
            } catch {
                throw ActionsFileError.verificationFailed("Couldn't update “\(u.name)”.")
            }
        }
        try verify(text, equals: expected)
        return text
    }

    /// Removes the action at `index` (guarded by `original`), keeping comments and other actions byte for byte.
    public static func remove(at index: Int, original: CustomAction, in fileText: String) throws -> String {
        let entries = try load(fileText)
        let targetIndex = try resolveIndex(index: index, original: original, in: entries)

        var expected = entries.map(\.action)
        expected.remove(at: targetIndex)

        let updated: String
        do {
            updated = try JSONArrayText.removeElement(at: targetIndex, in: fileText)
        } catch {
            throw ActionsFileError.invalidJSON(line: nil, detail: "actions.json must be a JSON array.")
        }
        try verify(updated, equals: expected)
        return updated
    }

    // MARK: Helpers

    private static func resolveIndex(index: Int, original: CustomAction, in entries: [Entry]) throws -> Int {
        if entries.indices.contains(index), entries[index].action == original {
            return index
        }
        let matches = entries.filter { $0.action == original }.map(\.index)
        guard matches.count == 1 else {
            throw ActionsFileError.changed(changedMessage)
        }
        return matches[0]
    }

    /// Actions run by name, and a key runs 1 action: a name or key that came into the file since the check is refused.
    private static func checkFree(name: String?, keyOf action: CustomAction?, among others: [CustomAction]) throws {
        if let name, others.contains(where: { $0.name == name }) {
            throw ActionsFileError.taken("Another action in actions.json has this name now.")
        }
        if let presses = action?.keyPresses, let other = others.first(where: { $0.keyPresses == presses }) {
            throw ActionsFileError.taken("“\(other.name)” in actions.json has this key now.")
        }
    }

    private static func changedMembers(
        from old: CustomAction,
        to new: CustomAction,
        hasMember: (String) -> Bool
    ) -> [(name: String, json: String, addIfMissing: Bool)] {
        var out: [(String, String, Bool)] = []
        if new.name != old.name {
            out.append(("name", JSONArrayText.jsonString(new.name), true))
        }
        if new.command != old.command {
            out.append(("command", formatStringArray(new.command), true))
        }
        if new.extensions != old.extensions {
            if !new.extensions.isEmpty || hasMember("extensions") {
                out.append(("extensions", formatStringArray(new.extensions), !new.extensions.isEmpty))
            }
        }
        if new.mode != old.mode {
            if new.mode != .background || hasMember("mode") {
                out.append(("mode", JSONArrayText.jsonString(new.mode.rawValue), new.mode != .background))
            }
        }
        if new.each != old.each {
            if new.each != true || hasMember("each") {
                out.append(("each", new.each ? "true" : "false", new.each != true))
            }
        }
        if new.key != old.key {
            if let key = new.key {
                out.append(("key", JSONArrayText.jsonString(key), true))
            } else if hasMember("key") {
                out.append(("key", "null", false))
            }
        }
        if new.shell != old.shell {
            if new.shell != false || hasMember("shell") {
                out.append(("shell", new.shell ? "true" : "false", new.shell != false))
            }
        }
        if new.refresh != old.refresh {
            if new.refresh != true || hasMember("refresh") {
                out.append(("refresh", new.refresh ? "true" : "false", new.refresh != true))
            }
        }
        return out
    }

    private static func formatStringArray(_ values: [String]) -> String {
        "[" + values.map(JSONArrayText.jsonString).joined(separator: ", ") + "]"
    }

    /// Formats a new action in SPEC 5.4 style, indented inside the top-level array (line 1 gets `"  "` from `appendElement`).
    private static func formatNewAction(_ action: CustomAction, eol: String) -> String {
        var fields: [String] = [
            "\"name\": \(JSONArrayText.jsonString(action.name))",
            "\"command\": \(formatStringArray(action.command))",
        ]
        if !action.extensions.isEmpty {
            fields.append("\"extensions\": \(formatStringArray(action.extensions))")
        }
        if action.mode != .background {
            fields.append("\"mode\": \(JSONArrayText.jsonString(action.mode.rawValue))")
        }
        if action.each != true {
            fields.append("\"each\": false")
        }
        if let key = action.key {
            fields.append("\"key\": \(JSONArrayText.jsonString(key))")
        }
        if action.shell != false {
            fields.append("\"shell\": true")
        }
        if action.refresh != true {
            fields.append("\"refresh\": false")
        }
        let body = fields.map { "    " + $0 }.joined(separator: "," + eol)
        return "{" + eol + body + eol + "  }"
    }

    private static func verify(_ text: String, equals expected: [CustomAction]) throws {
        let reparsed: [Entry]
        do {
            reparsed = try load(text)
        } catch {
            throw ActionsFileError.verificationFailed(error.localizedDescription)
        }
        guard reparsed.map(\.action) == expected else {
            throw ActionsFileError.verificationFailed("The saved actions don't match what was intended.")
        }
    }

    // MARK: Validation

    private static func isJSONBool(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func isStringArray(_ value: Any) -> Bool {
        guard let arr = value as? [Any] else { return false }
        return arr.allSatisfy { $0 is String }
    }

    private static func validate(_ item: Any, at index: Int) throws {
        guard let obj = item as? [String: Any] else {
            throw ActionsFileError.invalidAction(index: index, name: nil, detail: "isn't an object")
        }
        let actionName = obj["name"] as? String
        if let rawName = obj["name"], !(rawName is NSNull) {
            guard rawName is String else {
                throw ActionsFileError.invalidAction(index: index, name: nil, detail: "has an invalid name")
            }
        } else {
            throw ActionsFileError.invalidAction(index: index, name: nil, detail: "has no name")
        }

        if let rawCmd = obj["command"], !(rawCmd is NSNull) {
            guard rawCmd is String || isStringArray(rawCmd) else {
                throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has an invalid command")
            }
        } else {
            throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has no command")
        }

        if let rawExt = obj["extensions"], !(rawExt is NSNull) {
            guard isStringArray(rawExt) else {
                throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has invalid extensions")
            }
        }

        if let rawMode = obj["mode"], !(rawMode is NSNull) {
            guard let modeStr = rawMode as? String, CustomAction.Mode(rawValue: modeStr) != nil else {
                let shown = (rawMode as? String).map { "“\($0)”" } ?? "value"
                throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has an unknown mode \(shown)")
            }
        }

        for flag in ["each", "shell", "refresh"] {
            if let raw = obj[flag], !(raw is NSNull) {
                guard isJSONBool(raw) else {
                    throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has an invalid “\(flag)” value")
                }
            }
        }

        if let rawKey = obj["key"], !(rawKey is NSNull) {
            guard rawKey is String else {
                throw ActionsFileError.invalidAction(index: index, name: actionName, detail: "has an invalid key")
            }
        }
    }

    private static func parseJSONError(_ error: Error, in clean: String) -> (Int?, String) {
        let nsError = error as NSError
        let debug = (nsError.userInfo["NSDebugDescription"] as? String) ?? error.localizedDescription
        var line: Int?
        if let range = debug.range(of: #"around line (\d+)"#, options: .regularExpression) {
            let digits = debug[range].filter(\.isNumber)
            line = Int(digits)
        } else if let range = debug.range(of: #"around character (\d+)"#, options: .regularExpression),
                  let offset = Int(debug[range].filter(\.isNumber)) {
            let utf16 = clean.utf16
            let clamped = min(offset, utf16.count)
            var count = 1
            var idx = utf16.startIndex
            for _ in 0..<clamped {
                if utf16[idx] == 0x0A { count += 1 }
                idx = utf16.index(after: idx)
            }
            line = count
        }
        var detail = debug
        if let r = detail.range(of: #" around (?:line \d+(?:, column \d+)?|character \d+)\.?"#, options: .regularExpression) {
            detail.removeSubrange(r)
        }
        detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty { detail = "Isn't valid JSON." }
        return (line, detail)
    }
}
