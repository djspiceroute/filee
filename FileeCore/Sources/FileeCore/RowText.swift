import Foundation

/// What VoiceOver says for a row (SPEC 3.11): the name, then its kind, size and date, then what the row shows only as a
/// picture or a colour (a compare mark, a cloud badge, a Git tag, the new-today dot, a cut name).
public enum RowText {
    /// `size`: bytes, or -1 when it isn't known (a folder nobody measured): then it isn't said.
    /// `folder`: where a search result is.
    public static func words(_ item: FileItem, size: Int64, folder: String? = nil, notes: [String] = []) -> String {
        var out = [item.name.singleLine, Format.kind(item)]
        if item.isHidden { out.append("invisible") }
        let bytes = item.isFolder || item.kind == .directory ? size : item.size
        if bytes >= 0 { out.append(Format.size(bytes)) }
        if item.modified > 0 { out.append("modified " + Format.date(item.modified)) }
        if let folder { out.append("in " + folder) }
        return (out + notes).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

public extension String {
    /// A tooltip without its key: "New Tab (⌘T)" is "New Tab". VoiceOver reads the label; the key is in the tooltip.
    var withoutKey: String {
        guard hasSuffix(")"), let open = range(of: " (", options: .backwards) else { return self }
        let key = self[open.upperBound...].dropLast()
        guard key == "Esc" || key.contains(where: { "⌘⌃⌥⇧".contains($0) }) else { return self }
        return String(self[..<open.lowerBound])
    }

    /// A setting's title without the colon its row ends with.
    var withoutColon: String { hasSuffix(":") ? String(dropLast()) : self }
}
