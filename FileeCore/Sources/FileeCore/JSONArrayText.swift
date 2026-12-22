import Foundation

/// Text-preserving scanner and editor for top-level JSONC arrays of objects.
///
/// Works on UTF-8 bytes rather than Swift `Character`s so `\r\n` and combining marks
/// after quotes never skew indices. Used by both `KeybindingEditor` and `ActionsEditor`.
enum JSONArrayText {
    enum ScanError: Error {
        case invalidArray
    }

    struct Element {
        let range: Range<Int>
        /// The comma after this element, if any, and whether only blanks stand between them.
        let comma: Int?
        let commaIsNext: Bool
        let object: [String: Any]?
    }

    struct ScannedArray {
        let closeBracket: Int
        let elements: [Element]
    }

    static func isBlank(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A
    }

    static func isHorizontalBlank(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09
    }

    /// Ensures blank input normalizes to an empty array.
    static func normalizedBase(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "[]\n" : text
    }

    /// The file's dominant line ending (`\r\n` or `\n`).
    static func eol(of b: [UInt8]) -> String {
        b.firstIndex(of: 0x0A).map { $0 > 0 && b[$0 - 1] == 0x0D } ?? false ? "\r\n" : "\n"
    }

    static func eol(of text: String) -> String {
        eol(of: Array(text.utf8))
    }

    static func usesCRLF(_ b: [UInt8]) -> Bool {
        b.firstIndex(of: 0x0A).map { $0 > 0 && b[$0 - 1] == 0x0D } ?? false
    }

    /// Where the comment starting at `i` ends (its line break not included), or `nil` when no comment starts there.
    static func commentEnd(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 1 < b.count, b[i] == UInt8(ascii: "/") else { return nil }
        if b[i + 1] == UInt8(ascii: "/") {
            return b[i...].firstIndex(of: 0x0A) ?? b.count
        }
        guard b[i + 1] == UInt8(ascii: "*") else { return nil }
        var j = i + 2
        while j + 1 < b.count, !(b[j] == UInt8(ascii: "*") && b[j + 1] == UInt8(ascii: "/")) { j += 1 }
        return min(j + 2, b.count)
    }

    static func skipBlanksAndComments(_ b: [UInt8], _ start: Int) -> Int {
        var i = start
        while i < b.count {
            if isBlank(b[i]) { i += 1 } else if let end = commentEnd(b, i) { i = end } else { break }
        }
        return i
    }

    /// Returns the 1-based line number of an unclosed `/*` block comment outside strings, if any.
    static func unclosedBlockCommentLine(_ text: String) -> Int? {
        let b = Array(text.utf8)
        var i = 0
        var line = 1
        while i < b.count {
            let c = b[i]
            if c == UInt8(ascii: "\"") {
                i += 1
                while i < b.count {
                    if b[i] == UInt8(ascii: "\\") {
                        if i + 1 < b.count, b[i + 1] == 0x0A { line += 1 }
                        i += 2
                        continue
                    }
                    if b[i] == 0x0A { line += 1 }
                    if b[i] == UInt8(ascii: "\"") { i += 1; break }
                    i += 1
                }
                continue
            }
            if c == UInt8(ascii: "/"), i + 1 < b.count, b[i + 1] == UInt8(ascii: "/") {
                while i < b.count, b[i] != 0x0A { i += 1 }
                continue
            }
            if c == UInt8(ascii: "/"), i + 1 < b.count, b[i + 1] == UInt8(ascii: "*") {
                let openLine = line
                i += 2
                var closed = false
                while i + 1 < b.count {
                    if b[i] == 0x0A { line += 1 }
                    if b[i] == UInt8(ascii: "*"), b[i + 1] == UInt8(ascii: "/") {
                        i += 2
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed { return openLine }
                continue
            }
            if c == 0x0A { line += 1 }
            i += 1
        }
        return nil
    }

    /// Scans the top-level array's object elements.
    static func scanTopLevelArray(_ text: String) throws -> ScannedArray {
        let b = Array(text.utf8)
        var i = skipBlanksAndComments(b, b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        guard i < b.count, b[i] == UInt8(ascii: "[") else { throw ScanError.invalidArray }
        i += 1
        var elements: [Element] = []
        while true {
            i = skipBlanksAndComments(b, i)
            guard i < b.count else { throw ScanError.invalidArray }
            if b[i] == UInt8(ascii: "]") { return ScannedArray(closeBracket: i, elements: elements) }
            let start = i
            var depth = 0
            repeat {
                guard i < b.count else { throw ScanError.invalidArray }
                if let end = commentEnd(b, i) { i = end; continue }
                switch b[i] {
                case UInt8(ascii: "\""):
                    i += 1
                    while i < b.count, b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                i += 1
            } while depth > 0
            guard i <= b.count else { throw ScanError.invalidArray }
            let end = i
            let next = skipBlanksAndComments(b, end)
            let comma = next < b.count && b[next] == UInt8(ascii: ",") ? next : nil
            elements.append(Element(
                range: start..<end,
                comma: comma,
                commaIsNext: b[end..<next].allSatisfy(isBlank),
                object: (try? JSONC.object(from: Data(b[start..<end]))) as? [String: Any]
            ))
            i = comma.map { $0 + 1 } ?? next
        }
    }

    static func jsonEscape(_ string: String) -> String {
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

    static func jsonString(_ string: String) -> String {
        "\"\(jsonEscape(string))\""
    }

    /// The comments in a range, without their line breaks.
    static func comments(_ b: [UInt8], in range: Range<Int>) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if let end = commentEnd(b, i) {
                var c = Array(b[i..<min(end, range.upperBound)])
                while c.last == 0x0D { c.removeLast() }
                out.append(c)
                i = end
            } else if b[i] == UInt8(ascii: "\"") {
                i += 1
                while i < range.upperBound, b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
                i += 1
            } else {
                i += 1
            }
        }
        return out
    }

    /// End offset of a JSON string starting at `start` (the opening quote), including the closing quote.
    private static func stringEnd(_ b: [UInt8], from start: Int, limit: Int) -> Int {
        var i = start + 1
        while i < limit, b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
        return min(i + 1, limit)
    }

    /// End offset of any JSON value (string, object, array, bool, null, number) starting at `start`.
    private static func valueEnd(_ b: [UInt8], from start: Int, limit: Int) -> Int? {
        guard start < limit else { return nil }
        let quote = UInt8(ascii: "\"")
        switch b[start] {
        case quote:
            return stringEnd(b, from: start, limit: limit)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var i = start
            var depth = 0
            repeat {
                guard i < limit else { return nil }
                if let end = commentEnd(b, i) { i = end; continue }
                switch b[i] {
                case quote:
                    i = stringEnd(b, from: i, limit: limit)
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                i += 1
            } while depth > 0
            return i
        default:
            var i = start
            while i < limit {
                if isBlank(b[i]) || b[i] == UInt8(ascii: ",") || b[i] == UInt8(ascii: "}") || b[i] == UInt8(ascii: "]") {
                    break
                }
                if commentEnd(b, i) != nil { break }
                i += 1
            }
            return i > start ? i : nil
        }
    }

    private struct MemberSpan {
        let keyStart: Int
        let valueRange: Range<Int>
        let comma: Int?
    }

    /// Scans the direct (depth-1) members of the object at `range`.
    private static func scanMembers(_ b: [UInt8], in range: Range<Int>) -> [MemberSpan] {
        let quote = UInt8(ascii: "\"")
        var spans: [MemberSpan] = []
        var depth = 0
        var i = range.lowerBound
        while i < range.upperBound {
            if let end = commentEnd(b, i) { i = end; continue }
            switch b[i] {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                i += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                i += 1
            case quote:
                let kStart = i
                let kEnd = stringEnd(b, from: i, limit: range.upperBound)
                let afterKey = skipBlanksAndComments(b, kEnd)
                if depth == 1, afterKey < range.upperBound, b[afterKey] == UInt8(ascii: ":") {
                    let vStart = skipBlanksAndComments(b, afterKey + 1)
                    if let vEnd = valueEnd(b, from: vStart, limit: range.upperBound) {
                        let afterVal = skipBlanksAndComments(b, vEnd)
                        let comma = afterVal < range.upperBound && b[afterVal] == UInt8(ascii: ",") ? afterVal : nil
                        spans.append(MemberSpan(keyStart: kStart, valueRange: vStart..<vEnd, comma: comma))
                        i = comma.map { $0 + 1 } ?? vEnd
                        continue
                    }
                }
                i = kEnd
            default:
                i += 1
            }
        }
        return spans
    }

    /// Decodes a raw JSON string token (with quotes) using JSONSerialization so escaped keys match accurately.
    private static func decodeKey(_ bytes: ArraySlice<UInt8>) -> String? {
        guard let decoded = try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed]) as? String else {
            return nil
        }
        return decoded
    }

    /// Range of the value of an object's OWN member `name` (never a member of the same name nested deeper).
    static func memberValueRange(named name: String, in b: [UInt8], element range: Range<Int>) -> Range<Int>? {
        let encoded = Array(jsonString(name).utf8)
        var found: Range<Int>?
        let quote = UInt8(ascii: "\"")
        var depth = 0
        var i = range.lowerBound
        while i < range.upperBound {
            if let end = commentEnd(b, i) { i = end; continue }
            switch b[i] {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                i += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                i += 1
            case quote:
                let kStart = i
                let kEnd = stringEnd(b, from: i, limit: range.upperBound)
                let afterKey = skipBlanksAndComments(b, kEnd)
                if depth == 1, afterKey < range.upperBound, b[afterKey] == UInt8(ascii: ":") {
                    let vStart = skipBlanksAndComments(b, afterKey + 1)
                    if let vEnd = valueEnd(b, from: vStart, limit: range.upperBound) {
                        let keySlice = b[kStart..<kEnd]
                        if keySlice.elementsEqual(encoded) || decodeKey(keySlice) == name {
                            found = vStart..<vEnd
                        }
                        i = vEnd
                        continue
                    }
                }
                i = kEnd
            default:
                i += 1
            }
        }
        return found
    }

    /// Replaces the value of the object's own member `name` with `json`, or appends it after the last member
    /// in the object's style (multi-line with matching indent, or single-line with `", "`).
    /// Returns `nil` when `addIfMissing` is `false` and the member isn't present.
    static func setMember(
        _ name: String,
        to json: String,
        ofElement index: Int,
        in text: String,
        addIfMissing: Bool = true
    ) throws -> String {
        let scanned = try scanTopLevelArray(text)
        guard scanned.elements.indices.contains(index) else { throw ScanError.invalidArray }
        let el = scanned.elements[index]
        var b = Array(text.utf8)

        if let existing = memberValueRange(named: name, in: b, element: el.range) {
            b.replaceSubrange(existing, with: Array(json.utf8))
            return String(decoding: b, as: UTF8.self)
        }
        guard addIfMissing else { return text }

        let closeBrace = el.range.upperBound - 1
        guard closeBrace > el.range.lowerBound, b[closeBrace] == UInt8(ascii: "}") else {
            throw ScanError.invalidArray
        }
        let members = scanMembers(b, in: el.range)
        let isMultiline = b[el.range].contains(0x0A)
        let pair = "\(jsonString(name)): \(json)"
        let lineEnd = eol(of: b)

        if isMultiline {
            let objLineStart = b[..<el.range.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
            let objIndent = String(decoding: b[objLineStart..<el.range.lowerBound].prefix(while: isHorizontalBlank), as: UTF8.self)
            let memberIndent: String
            if let last = members.last {
                let mLineStart = b[..<last.keyStart].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
                let raw = b[mLineStart..<last.keyStart].prefix(while: isHorizontalBlank)
                memberIndent = raw.isEmpty ? (objIndent + "  ") : String(decoding: raw, as: UTF8.self)
            } else {
                memberIndent = objIndent + "  "
            }

            let hasTrailingComma = members.last?.comma != nil
            let suffix = hasTrailingComma ? "," : ""
            let closeLineStart = b[..<closeBrace].lastIndex(of: 0x0A).map { $0 + 1 } ?? el.range.lowerBound

            // Insert the new member line first (higher offset), then the comma on the previous member if needed.
            if b[closeLineStart..<closeBrace].allSatisfy(isHorizontalBlank) {
                b.insert(contentsOf: Array((memberIndent + pair + suffix + lineEnd).utf8), at: closeLineStart)
            } else {
                b.insert(contentsOf: Array((lineEnd + memberIndent + pair + suffix + lineEnd + objIndent).utf8), at: closeBrace)
            }
            if let last = members.last, last.comma == nil {
                b.insert(UInt8(ascii: ","), at: last.valueRange.upperBound)
            }
        } else {
            if let last = members.last {
                // Step back past horizontal whitespace before `}` so trailing spaces stay before `}`.
                var insertAt = closeBrace
                while insertAt > last.valueRange.upperBound, isHorizontalBlank(b[insertAt - 1]) {
                    insertAt -= 1
                }
                if last.comma != nil {
                    b.insert(contentsOf: Array((" " + pair + ",").utf8), at: insertAt)
                } else {
                    b.insert(contentsOf: Array((", " + pair).utf8), at: insertAt)
                }
            } else {
                b.insert(contentsOf: Array((" " + pair + " ").utf8), at: closeBrace)
            }
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// Changes a member that is an array of strings to `words`, touching only the strings that differ.
    /// Returns `nil` when the member isn't there or isn't such an array.
    static func setStrings(_ words: [String], ofMember name: String, ofElement index: Int, in text: String) throws -> String? {
        let elements = try scanTopLevelArray(text).elements
        guard elements.indices.contains(index) else { throw ScanError.invalidArray }
        var b = Array(text.utf8)
        guard let array = memberValueRange(named: name, in: b, element: elements[index].range),
              b[array.lowerBound] == UInt8(ascii: "[") else { return nil }

        var old: [(range: Range<Int>, comma: Int?, word: String)] = []
        var i = skipBlanksAndComments(b, array.lowerBound + 1)
        while i < array.upperBound - 1 {
            guard b[i] == UInt8(ascii: "\"") else { return nil }
            let end = stringEnd(b, from: i, limit: array.upperBound)
            guard let word = decodeKey(b[i..<end]) else { return nil }
            let next = skipBlanksAndComments(b, end)
            let comma = b[next] == UInt8(ascii: ",") ? next : nil
            old.append((i..<end, comma, word))
            i = skipBlanksAndComments(b, comma.map { $0 + 1 } ?? next)
        }

        // The words at both ends that stay; between them, old ones are replaced in place, then added or removed.
        var head = 0
        while head < min(old.count, words.count), old[head].word == words[head] { head += 1 }
        var tail = 0
        while tail < min(old.count, words.count) - head,
              old[old.count - 1 - tail].word == words[words.count - 1 - tail] { tail += 1 }
        let oldEnd = old.count - tail, newEnd = words.count - tail
        let paired = min(oldEnd, newEnd)

        // From the end of the text to its start, so the positions before stay right.
        if newEnd > paired {
            let added = words[paired..<newEnd].map(jsonString).joined(separator: ", ")
            if paired > 0 {
                b.insert(contentsOf: Array((", " + added).utf8), at: old[paired - 1].range.upperBound)
            } else if let first = old.first {
                b.insert(contentsOf: Array((added + ", ").utf8), at: first.range.lowerBound)
            } else {
                b.insert(contentsOf: Array(added.utf8), at: array.lowerBound + 1)
            }
        }
        for k in stride(from: oldEnd - 1, through: paired, by: -1) { removeWord(old[k].range, comma: old[k].comma, from: &b) }
        if oldEnd > paired, tail == 0, old[oldEnd - 1].comma == nil, paired > 0, let comma = old[paired - 1].comma {
            b.remove(at: comma)
        }
        for k in stride(from: paired - 1, through: head, by: -1) where old[k].word != words[k] {
            b.replaceSubrange(old[k].range, with: Array(jsonString(words[k]).utf8))
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// Takes a string out of its array with its comma and the blanks before it, and its line when nothing else is on it.
    private static func removeWord(_ range: Range<Int>, comma: Int?, from b: inout [UInt8]) {
        if let comma { b.remove(at: comma) }
        b.removeSubrange(range)
        var at = range.lowerBound
        while at > 0, isHorizontalBlank(b[at - 1]) { at -= 1 }
        let rest = b[range.lowerBound...].prefix { $0 != 0x0A }
        if at > 0, b[at - 1] == 0x0A, rest.allSatisfy(isBlank), range.lowerBound + rest.count < b.count {
            b.removeSubrange(at...(range.lowerBound + rest.count))
        } else if at > 0, b[at - 1] != 0x0A {
            b.removeSubrange(at..<range.lowerBound)
        }
    }

    /// Removes 1 element with its comma, and its line when nothing else is left on it. Comments stay, its own too.
    static func removeElement(at index: Int, in text: String) throws -> String {
        let elements = try scanTopLevelArray(text).elements
        guard elements.indices.contains(index) else { throw ScanError.invalidArray }
        let el = elements[index]
        var b = Array(text.utf8)
        var at = el.range.lowerBound
        let kept = comments(b, in: el.range)
        if let comma = el.comma {
            if el.commaIsNext {
                b.removeSubrange(at...comma)
            } else {
                b.remove(at: comma)
                b.removeSubrange(el.range)
            }
        } else {
            b.removeSubrange(el.range)
            if index > 0, let comma = elements[index - 1].comma {
                b.remove(at: comma)
                at -= 1
            }
        }
        let lineStart = b[..<at].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        if !kept.isEmpty {
            let lineEndBytes = Array(eol(of: b).utf8)
            let indent = Array(b[lineStart..<at].prefix(while: isHorizontalBlank))
            var insert = Array(kept.joined(separator: lineEndBytes + indent))
            let rest = b[at...].prefix { $0 != 0x0A }
            if !rest.allSatisfy(isBlank) { insert += lineEndBytes + indent }
            b.insert(contentsOf: insert, at: at)
            return String(decoding: b, as: UTF8.self)
        }
        let lineEnd = b[at...].firstIndex(of: 0x0A).map { $0 + 1 } ?? b.count
        if b[lineStart..<lineEnd].allSatisfy(isBlank) { b.removeSubrange(lineStart..<lineEnd) }
        return String(decoding: b, as: UTF8.self)
    }

    /// Adds an entry on its own line before the closing bracket.
    static func appendElement(_ entry: String, to text: String) throws -> String {
        let scanned = try scanTopLevelArray(text)
        var b = Array(text.utf8)
        let lineEnd = eol(of: b)
        let close = scanned.closeBracket
        let lineStart = b[..<close].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        if b[lineStart..<close].allSatisfy(isBlank) {
            b.insert(contentsOf: Array(("  " + entry + lineEnd).utf8), at: lineStart)
        } else {
            b.insert(contentsOf: Array((lineEnd + "  " + entry + lineEnd).utf8), at: close)
        }
        if let last = scanned.elements.last, last.comma == nil {
            b.insert(UInt8(ascii: ","), at: last.range.upperBound)
        }
        return String(decoding: b, as: UTF8.self)
    }
}
