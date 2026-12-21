/// The top bar's buttons (SPEC 3, Top bar): one row of capsules in the window's toolbar. Each group is one capsule
/// (an NSToolbarItemGroup); a button runs the command of the same id, as its key and its menu item do.
/// The default row follows the canvas board "Top bar: capsule toolbar"; the other groups are offered in
/// Customize Toolbar (right-click the bar), so every button of the old command bar can still go back.
public enum TopBarLayout {
    public enum Style: String, Sendable {
        /// Buttons that each run a command; a toggle among them is tinted while it's on.
        case momentary
        /// Exactly 1 of them is on: the views.
        case selectOne
        /// 1 button that opens a menu (Sort, Type, Drop Stack).
        case menu
    }

    public struct Item: Sendable, Equatable {
        public let id: String
        public let symbol: String
        public let label: String
        public let tip: String
        /// On while its state is on (isOn): tinted with the accent (NSToolbarItem.style = .prominent).
        public let toggle: Bool
        public init(_ id: String, _ symbol: String, _ label: String, _ tip: String, toggle: Bool = false) {
            self.id = id
            self.symbol = symbol
            self.label = label
            self.tip = tip
            self.toggle = toggle
        }
    }

    public struct Group: Sendable, Equatable {
        public let id: String
        /// The name in Customize Toolbar and in the » overflow menu.
        public let label: String
        public let style: Style
        public let items: [Item]
    }

    public static let groups: [Group] = [
        Group(id: "nav", label: "Back/Forward", style: .momentary, items: [
            Item("back", "chevron.left", "Back", "Back (⌘[). Right-click for the history"),
            Item("forward", "chevron.right", "Forward", "Forward (⌘])"),
        ]),
        Group(id: "views", label: "View", style: .selectOne, items: [
            Item("viewList", "list.bullet", "List", "View as List (⌘5)", toggle: true),
            Item("viewColumns", "rectangle.split.3x1", "Columns", "View as Columns (⌘4)", toggle: true),
            Item("viewThumbnails", "square.grid.2x2", "Thumbnails", "View as Thumbnails (⌘3)", toggle: true),
            Item("viewSizes", "filee.sizeBrowser", "Sizes", "View as Size Browser: largest first (⌘6)", toggle: true),
        ]),
        Group(id: "sort", label: "Sort", style: .menu, items: [
            Item("sortMenu", "arrow.up.arrow.down", "Sort", "Sort this folder"),
        ]),
        Group(id: "files", label: "File Actions", style: .momentary, items: [
            Item("newMenu", "folder.badge.plus", "New", "New folder or file"),
            Item("copy", "doc.on.doc", "Copy", "Copy (⌘D)"),
            Item("pasteHere", "doc.on.clipboard", "Paste", "Paste here (⌘F)"),
            Item("trash", "trash", "Trash", "Move to Trash (⌘⌫)"),
        ]),
        Group(id: "filee", label: "Filee Actions", style: .momentary, items: [
            Item("copyToOther", "arrow.right.doc.on.clipboard", "Copy to Other", "Copy to the other pane (F5)"),
            Item("stackMenu", "tray.and.arrow.down", "Stack", "Drop Stack: add the selection, copy or move it here"),
        ]),
        Group(id: "panes", label: "Panes", style: .momentary, items: [
            Item("toggleSidebar", "sidebar.left", "Sidebar", "Show or hide the sidebar (⌘B)", toggle: true),
            Item("togglePreview", "sidebar.right", "Preview", "Show or hide the preview of the selected file", toggle: true),
            Item("toggleDualPane", "rectangle.split.2x1", "Dual Pane", "Single or dual pane (⌘1, ⌘2)", toggle: true),
            Item("comparePanes", "arrow.left.arrow.right", "Compare", "Compare the 2 panes: what is only here, newer or different", toggle: true),
        ]),
        // Offered in Customize Toolbar: the rest of the old command bar.
        Group(id: "edit", label: "Edit", style: .momentary, items: [
            Item("cut", "scissors", "Cut", "Cut (⌘X)"),
            Item("rename", "character.cursor.ibeam", "Rename", "Rename (⌘R)"),
            Item("moveToOther", "arrow.right.square", "Move to Other", "Move to the other pane (F6)"),
        ]),
        Group(id: "look", label: "Look", style: .momentary, items: [
            Item("quickLook", "eye", "Quick Look", "Quick Look (Space)"),
            Item("info", "info.circle", "Info", "Get Info (⌘I)"),
        ]),
        Group(id: "history", label: "Undo/Redo", style: .momentary, items: [
            Item("undo", "arrow.uturn.backward", "Undo", "Undo (⌘Z)"),
            Item("redo", "arrow.uturn.forward", "Redo", "Redo (⇧⌘Z)"),
        ]),
        Group(id: "type", label: "Type", style: .menu, items: [
            Item("typeMenu", "line.3.horizontal.decrease", "Type", "Show only 1 kind of file (folders stay)"),
        ]),
        Group(id: "searchMac", label: "Search", style: .momentary, items: [
            Item("searchDisk", "text.magnifyingglass", "Search", "Search the whole Mac with Spotlight (⌥⌘S)"),
        ]),
        Group(id: "hidden", label: "Invisible Files", style: .momentary, items: [
            Item("toggleHidden", "eye.slash", "Invisible", "Show or hide invisible files (⇧⌘I)", toggle: true),
        ]),
        // Cloud folders (SPEC 3, Cloud status): greyed outside them. Remove Download never deletes: macOS frees the copy.
        Group(id: "cloud", label: "Cloud", style: .momentary, items: [
            Item("cloudDownload", "icloud.and.arrow.down", "Download", "Download now: keep a copy of the selection on this Mac"),
            Item("cloudRemoveDownload", "xmark.icloud", "Remove Download", "Remove download: free the space, the files stay in the cloud"),
        ]),
    ]

    /// Toolbar item identifiers that aren't groups: the folder title, the filter field, AppKit's flexible space.
    public static let title = "title"
    public static let filter = "filter"
    public static let flexible = "flexible"

    /// Left to right, as a new window shows it.
    public static let defaultOrder = ["nav", title, flexible, "views", "sort", "files", "filee", "panes", filter]

    /// Everything Customize Toolbar offers.
    public static let allowed: [String] = ["nav", title, flexible, filter] + groups.map(\.id).filter { $0 != "nav" }

    public static func group(_ id: String) -> Group? { groups.first { $0.id == id } }

    /// The group that holds a button.
    public static func group(holding itemID: String) -> Group? { groups.first { $0.items.contains { $0.id == itemID } } }
}
