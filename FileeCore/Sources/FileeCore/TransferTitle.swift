import Foundation

/// The words of Copy to Other Pane (F5) and Move to Other Pane (F6) in the menus: they name the folder the files go to
/// ("Copy to Lisbon Offsite"), so it's known before the click (SPEC 5.1).
public enum TransferTitle {
    /// The longest folder name shown whole: more is cut in the middle, or 1 long name makes the whole menu wide.
    public static let nameLimit = 40

    /// `folder`: the path the files go to. Nil with 1 pane shown: a palette asks for the folder.
    public static func menu(move: Bool, folder: String?) -> String {
        let verb = move ? "Move to " : "Copy to "
        guard let folder else { return verb + "Folder…" }
        return verb + shortName(folder)
    }

    /// A folder's name on 1 line, its start and its end kept when it's long.
    static func shortName(_ path: String) -> String {
        let name = path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent.singleLine
        guard name.count > nameLimit else { return name }
        let head = nameLimit / 2, tail = nameLimit - 1 - head
        return name.prefix(head) + "…" + name.suffix(tail)
    }
}
