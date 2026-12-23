import AppKit
import FileeCore

/// Every command: id, palette title, default key (SPEC 4.2). Keys without ⌘ or ⌃ act only while no text is edited.
enum CommandCatalog {
    struct Entry {
        let id: String
        let title: String
        let key: String?
        let args: String?
        /// The title on screen: Open Terminal Here names the terminal chosen in Settings.
        var shownTitle: String { id == "terminalHere" ? "Open \(Theme.settings.terminalApp) Here" : title }
    }

    static let all: [Entry] = [
        // Navigation
        .init(id: "open", title: "Open", key: "enter", args: nil),
        .init(id: "openWith", title: "Open With…", key: nil, args: nil),
        .init(id: "up", title: "Enclosing Folder", key: "cmd+up", args: nil),
        .init(id: "selectLast", title: "Select Last Item", key: "cmd+down", args: nil),
        .init(id: "back", title: "Back", key: "cmd+[", args: nil),
        .init(id: "forward", title: "Forward", key: "cmd+]", args: nil),
        .init(id: "switchPane", title: "Switch Active Pane", key: "tab", args: nil),
        .init(id: "editPath", title: "Go to Folder (Edit Path)", key: "cmd+l", args: nil),
        .init(id: "editPath", title: "Go to Folder (Edit Path)", key: "ctrl+g", args: nil),
        .init(id: "editPath", title: "Go to Folder (Edit Path)", key: "cmd+g", args: nil),
        .init(id: "editPath", title: "Go to Folder (Edit Path)", key: "cmd+o", args: nil),
        .init(id: "palette", title: "Command Palette", key: "shift+cmd+p", args: nil),
        // Disk search (SPEC 7.3): ⌘F is Paste and ⇧⌘F Favourites on Nic's keys, so ⌥⌘S.
        .init(id: "searchDisk", title: "Search the Mac…", key: "alt+cmd+s", args: nil),
        .init(id: "searchHere", title: "Search in This Folder…", key: nil, args: nil),
        .init(id: "showInFolder", title: "Show in Enclosing Folder", key: nil, args: nil),
        .init(id: "go", title: "Go to Home", key: "cmd+h", args: "~"),
        .init(id: "go", title: "Go to Downloads", key: "alt+cmd+d", args: "~/Downloads"),
        .init(id: "go", title: "Go to Applications", key: nil, args: "/Applications"),
        .init(id: "go", title: "Go to Desktop", key: nil, args: "~/Desktop"),
        .init(id: "go", title: "Go to Computer", key: nil, args: "/Volumes"),
        .init(id: "toggleFavourite", title: "Add or Remove Folder in Favourites", key: "shift+cmd+f", args: nil),
        .init(id: "focusFavourites", title: "Go to Favourites in the Sidebar", key: "alt+cmd+f", args: nil),
        .init(id: "focusVolumes", title: "Go to Locations in the Sidebar", key: "shift+alt+cmd+f", args: nil),
        .init(id: "syncPanes", title: "Show This Folder in the Other Pane", key: nil, args: nil),
        .init(id: "parentInOtherPane", title: "Show Enclosing Folder in the Other Pane", key: "alt+cmd+up", args: nil),
        .init(id: "openInNewTab", title: "Open Folder in New Tab", key: nil, args: nil),
        .init(id: "openInOtherPane", title: "Open Folder in Other Pane", key: nil, args: nil),
        .init(id: "swapPanes", title: "Swap Panes", key: nil, args: nil),
        // Foldee (~/ai/lab/foldee, SPEC 9): sends the open Open or Save dialog here.
        .init(id: "sendToDialog", title: "Send to Dialog", key: "alt+cmd+o", args: nil),
        // Views
        .init(id: "singlePane", title: "Single Pane", key: "cmd+1", args: nil),
        .init(id: "dualPane", title: "Dual Pane", key: "cmd+2", args: nil),
        // Fn+= on Nic's Kinesis sends F1: his Path Finder key for the dual browser.
        .init(id: "toggleDualPane", title: "Toggle Single or Dual Pane", key: "f1", args: nil),
        .init(id: "equalPanes", title: "Make Panes Equal Width", key: nil, args: nil),
        .init(id: "viewThumbnails", title: "View as Thumbnails", key: "cmd+3", args: nil),
        .init(id: "viewColumns", title: "View as Columns", key: "cmd+4", args: nil),
        .init(id: "viewList", title: "View as List", key: "cmd+5", args: nil),
        .init(id: "viewSizes", title: "View as Size Browser", key: "cmd+6", args: nil),
        .init(id: "toggleSidebar", title: "Show or Hide Sidebar", key: "cmd+b", args: nil),
        .init(id: "toggleToolbar", title: "Show or Hide Toolbar", key: nil, args: nil),
        .init(id: "toggleToolbarLabels", title: "Show or Hide Toolbar Labels", key: nil, args: nil),
        .init(id: "customizeToolbar", title: "Customize Toolbar…", key: nil, args: nil),
        .init(id: "togglePreview", title: "Show or Hide Preview", key: nil, args: nil),
        .init(id: "togglePreviewTechnical", title: "Show or Hide Technical Details in the Preview", key: nil, args: nil),
        .init(id: "togglePathBar", title: "Show or Hide Path Bar", key: "alt+cmd+p", args: nil),
        .init(id: "toggleTransfers", title: "Show or Hide Transfers", key: "alt+cmd+l", args: nil),
        .init(id: "transferHistory", title: "Transfer History", key: nil, args: nil),
        // Workspaces (SPEC 3.7): no keys; Window > Workspaces, the sidebar and Settings are the mouse paths.
        .init(id: "saveWorkspace", title: "Save Workspace…", key: nil, args: nil),
        .init(id: "updateWorkspace", title: "Update Workspace", key: nil, args: nil),
        .init(id: "manageWorkspaces", title: "Manage Workspaces…", key: nil, args: nil),
        .init(id: "pauseAllTransfers", title: "Pause All Transfers", key: nil, args: nil),
        .init(id: "resumeAllTransfers", title: "Resume All Transfers", key: nil, args: nil),
        .init(id: "sort", title: "Sort by Name", key: nil, args: "name"),
        .init(id: "sort", title: "Sort by Kind", key: nil, args: "kind"),
        .init(id: "sort", title: "Sort by Size", key: nil, args: "size"),
        .init(id: "sort", title: "Sort by Date Modified", key: nil, args: "modified"),
        .init(id: "sort", title: "Sort by Date Added", key: nil, args: "added"),
        .init(id: "sort", title: "Sort by Extension", key: nil, args: "ext"),
        .init(id: "sort", title: "Sort by Date Created", key: nil, args: "created"),
        .init(id: "sort", title: "Sort by Item Count", key: nil, args: "items"),
        .init(id: "sort", title: "Sort Ascending", key: nil, args: "ascending"),
        .init(id: "sort", title: "Sort Descending", key: nil, args: "descending"),
        .init(id: "thenSort", title: "Then Sort by None", key: nil, args: "none"),
        .init(id: "thenSort", title: "Then Sort by Name", key: nil, args: "name"),
        .init(id: "thenSort", title: "Then Sort by Kind", key: nil, args: "kind"),
        .init(id: "thenSort", title: "Then Sort by Size", key: nil, args: "size"),
        .init(id: "thenSort", title: "Then Sort by Date Modified", key: nil, args: "modified"),
        .init(id: "thenSort", title: "Then Sort by Date Added", key: nil, args: "added"),
        .init(id: "thenSort", title: "Then Sort by Extension", key: nil, args: "ext"),
        .init(id: "thenSort", title: "Then Sort by Date Created", key: nil, args: "created"),
        .init(id: "thenSort", title: "Then Sort by Item Count", key: nil, args: "items"),
        .init(id: "thenSort", title: "Then Sort Ascending", key: nil, args: "ascending"),
        .init(id: "thenSort", title: "Then Sort Descending", key: nil, args: "descending"),
        // Roadmap item 39: each folder keeps its own sort. No keys: Sort By, Sort ▾, the empty area's right-click.
        .init(id: "sortReset", title: "Reset to Default Sort", key: nil, args: nil),
        .init(id: "sortUseAsDefault", title: "Use Sort as Default for All Folders", key: nil, args: nil),
        // Group By (roadmap item 15): the list view's collapsible groups. No keys: View > Group By, Sort ▾, right-click.
        .init(id: "groupBy", title: "Group by None", key: nil, args: "none"),
        .init(id: "groupBy", title: "Group by Kind", key: nil, args: "kind"),
        .init(id: "groupBy", title: "Group by Date Modified", key: nil, args: "date"),
        .init(id: "groupBy", title: "Group by Size", key: nil, args: "size"),
        .init(id: "groupBy", title: "Group by Tags", key: nil, args: "tags"),
        .init(id: "collapseGroups", title: "Collapse All Groups", key: nil, args: nil),
        .init(id: "expandGroups", title: "Expand All Groups", key: nil, args: nil),
        // File-type filter of the active tab
        .init(id: "typeFilter", title: "Show All Files", key: nil, args: "all"),
        .init(id: "typeFilter", title: "Show Only PDF Files", key: nil, args: "pdf"),
        .init(id: "typeFilter", title: "Show Only PowerPoint Files", key: nil, args: "powerpoint"),
        .init(id: "typeFilter", title: "Show Only Word Files", key: nil, args: "word"),
        .init(id: "typeFilter", title: "Show Only Excel Files", key: nil, args: "excel"),
        .init(id: "typeFilter", title: "Show Only Markdown Files", key: nil, args: "markdown"),
        .init(id: "typeFilter", title: "Show Only Video Files", key: nil, args: "video"),
        .init(id: "typeFilter", title: "Show Only Images", key: nil, args: "images"),
        .init(id: "toggleTheme", title: "Switch Light or Dark Theme", key: "ctrl+cmd+l", args: nil),
        .init(id: "systemTheme", title: "Use System Theme", key: nil, args: nil),
        .init(id: "newTab", title: "New Tab", key: "cmd+t", args: nil),
        .init(id: "closeTab", title: "Close Tab", key: "cmd+w", args: nil),
        .init(id: "nextTab", title: "Next Tab", key: "shift+cmd+]", args: nil),
        .init(id: "previousTab", title: "Previous Tab", key: "shift+cmd+[", args: nil),
        .init(id: "nextTab", title: "Next Tab", key: "ctrl+tab", args: nil),
        .init(id: "previousTab", title: "Previous Tab", key: "ctrl+shift+tab", args: nil),
        .init(id: "toggleHidden", title: "Show or Hide Invisible Files", key: "shift+cmd+i", args: nil),
        .init(id: "reload", title: "Reload", key: "shift+cmd+r", args: nil),
        .init(id: "focusFilter", title: "Filter This Folder", key: nil, args: nil),
        .init(id: "toggleFilter", title: "Filter This Folder or Clear the Filter", key: nil, args: nil),
        .init(id: "zoomIn", title: "Zoom In", key: "cmd+=", args: nil),
        .init(id: "zoomIn", title: "Zoom In", key: "shift+cmd+=", args: nil),
        .init(id: "zoomOut", title: "Zoom Out", key: "cmd+-", args: nil),
        .init(id: "zoomReset", title: "Reset Zoom", key: "cmd+0", args: nil),
        .init(id: "quickLook", title: "Quick Look", key: "space", args: nil),
        .init(id: "info", title: "Get Info", key: "cmd+i", args: nil),
        .init(id: "findDuplicates", title: "Find Duplicates…", key: nil, args: nil),
        .init(id: "folderSizes", title: "Calculate Folder Sizes", key: "ctrl+cmd+s", args: nil),
        .init(id: "expandAll", title: "Expand All", key: "alt+cmd+right", args: nil),
        .init(id: "collapseAll", title: "Collapse All", key: "alt+cmd+left", args: nil),
        // Files
        // No key here: ⌘C is Edit > Copy's, and ⌘D stays with the macOS App Shortcut on it.
        .init(id: "copy", title: "Copy", key: nil, args: nil),
        .init(id: "copyToOther", title: "Copy to Other Pane", key: "f5", args: nil),
        .init(id: "moveToOther", title: "Move to Other Pane", key: "f6", args: nil),
        .init(id: "rename", title: "Rename…", key: "cmd+r", args: nil),
        .init(id: "batchRename", title: "Batch Rename…", key: nil, args: nil),
        .init(id: "prefixToday", title: "Add Today's Date (YYMMDD-)", key: nil, args: nil),
        .init(id: "slugifyNames", title: "Slugify Names", key: nil, args: nil),
        .init(id: "newFolder", title: "New Folder", key: "shift+cmd+n", args: nil),
        .init(id: "newFolderWithSelection", title: "New Folder with Selection", key: nil, args: nil),
        .init(id: "newFile", title: "New Text File", key: "alt+cmd+n", args: nil),
        // Item 19: the rest of New ▾. The person's own templates are in the menu only, by name.
        .init(id: "newWordDoc", title: "New Word Document", key: nil, args: nil),
        .init(id: "newExcelDoc", title: "New Excel Spreadsheet", key: nil, args: nil),
        .init(id: "newPowerPointDoc", title: "New PowerPoint Presentation", key: nil, args: nil),
        .init(id: "newOther", title: "New File with Any Extension…", key: nil, args: nil),
        .init(id: "templatesFolder", title: "Open Templates Folder", key: nil, args: nil),
        .init(id: "duplicate", title: "Duplicate", key: nil, args: nil),
        // Item 20: the invisible flag of the selected items.
        .init(id: "hideItems", title: "Hide File", key: nil, args: nil),
        .init(id: "showItems", title: "Show File", key: nil, args: nil),
        // Item 18: the details the preview changes, from the keyboard.
        .init(id: "editTags", title: "Change Tags…", key: nil, args: nil),
        .init(id: "editComment", title: "Edit Comment…", key: nil, args: nil),
        .init(id: "editDefaultApp", title: "Change Default App…", key: nil, args: nil),
        .init(id: "editPermissions", title: "Change Permissions…", key: nil, args: nil),
        .init(id: "trash", title: "Move to Trash", key: "cmd+backspace", args: nil),
        .init(id: "emptyTrash", title: "Empty Trash…", key: "shift+cmd+backspace", args: nil),
        .init(id: "deleteNow", title: "Delete Immediately…", key: "alt+cmd+backspace", args: nil),
        .init(id: "share", title: "Share…", key: nil, args: nil),
        // Cloud folders (SPEC 3, Cloud status): macOS downloads or frees the local copy; nothing is ever deleted.
        .init(id: "cloudDownload", title: "Download Now", key: nil, args: nil),
        .init(id: "cloudRemoveDownload", title: "Remove Download", key: nil, args: nil),
        // ⌘K as in Finder (DJ, 21st December 2026); the palette moved to ⇧⌘P.
        .init(id: "connectServer", title: "Connect to Server…", key: "cmd+k", args: nil),
        .init(id: "undo", title: "Undo", key: "cmd+z", args: nil),
        .init(id: "redo", title: "Redo", key: "shift+cmd+z", args: nil),
        .init(id: "eject", title: "Eject", key: "cmd+e", args: nil),
        .init(id: "compress", title: "Compress to Zip", key: "ctrl+cmd+c", args: nil),
        .init(id: "openArchive", title: "Open as Folder", key: nil, args: nil),
        .init(id: "extract", title: "Extract Zip Here", key: nil, args: nil),
        .init(id: "copyPath", title: "Copy Path", key: "shift+cmd+d", args: nil),
        .init(id: "copyTildePath", title: "Copy Path with ~", key: nil, args: nil),
        .init(id: "copyName", title: "Copy Name", key: nil, args: nil),
        .init(id: "copyMarkdownLink", title: "Copy as Markdown Link", key: nil, args: nil),
        .init(id: "revealInFinder", title: "Reveal in Finder", key: "alt+cmd+r", args: nil),
        .init(id: "terminalHere", title: "Open Terminal Here", key: "ctrl+cmd+t", args: nil),
        .init(id: "makeSymlink", title: "Make Symbolic Link", key: nil, args: nil),
        .init(id: "selectAll", title: "Select All", key: "cmd+a", args: nil),
        // Roadmap item 4. The mockup's ⌘+ is Zoom In, so ⌃⌘A (free; next to Select All's ⌘A).
        .init(id: "selectPattern", title: "Select by Pattern…", key: "ctrl+cmd+a", args: nil),
        .init(id: "invertSelection", title: "Invert Selection", key: nil, args: nil),
        // Compare Panes (SPEC 3.8): Option adds difference jumps to the history bracket keys.
        .init(id: "comparePanes", title: "Compare Panes", key: nil, args: nil),
        .init(id: "compareSelectDifferences", title: "Select Differences", key: nil, args: nil),
        .init(id: "nextDifference", title: "Next Difference", key: "alt+cmd+]", args: nil),
        .init(id: "previousDifference", title: "Previous Difference", key: "alt+cmd+[", args: nil),
        .init(id: "compareDifferencesOnly", title: "Show Differences Only", key: nil, args: nil),
        // Drop stack
        .init(id: "stackAdd", title: "Add to Drop Stack", key: "ctrl+cmd+d", args: nil),
        .init(id: "stackCopyHere", title: "Copy Drop Stack Here", key: nil, args: nil),
        .init(id: "stackMoveHere", title: "Move Drop Stack Here", key: nil, args: nil),
        .init(id: "stackClear", title: "Clear Drop Stack", key: nil, args: nil),
        // App
        .init(id: "cancelCut", title: "Cancel Cut", key: nil, args: nil),
        .init(id: "cancelOperation", title: "Cancel Running Operation", key: nil, args: nil),
        .init(id: "openSettings", title: "Settings…", key: "cmd+,", args: nil),
        .init(id: "editSettingsFile", title: "Edit settings.json…", key: nil, args: nil),
        .init(id: "keyboardShortcuts", title: "Keyboard Shortcuts…", key: "cmd+/", args: nil),
        .init(id: "openKeybindings", title: "Edit Keyboard Shortcuts File (keybindings.json)", key: nil, args: nil),
        .init(id: "customActions", title: "Custom Actions…", key: nil, args: nil),
        .init(id: "openActions", title: "Edit Custom Actions File (actions.json)", key: nil, args: nil),
        .init(id: "showMemory", title: "Show Memory Use", key: nil, args: nil),
        .init(id: "newWindow", title: "New Window", key: "cmd+n", args: nil),
    ]

    /// Commands a Settings switch turned off (Settings > Files and menus): not in the palette, hidden in the menus.
    static func isTurnedOff(_ id: String) -> Bool {
        switch id {
        case "deleteNow": return !Theme.settings.deleteImmediately
        default: return false
        }
    }

    /// Commands that act on text being edited stay with the text: Filee doesn't catch them then.
    static let textCommands: Set<String> = ["selectAll", "undo", "redo", "selectLast"]

    /// Keys that never run a command while the path or a name is typed: ⌘↑ and ⌘⌫ move and delete in the text; what changes files (⇧⌘⌫ empties the Trash) never runs from there.
    static func staysWithText(_ id: String) -> Bool {
        ["selectLast", "up"].contains(id) || ["Files", "Selection"].contains(group(of: id))
    }

    static func title(_ id: String, args: String?) -> String {
        all.first { $0.id == id && $0.args == args }?.shownTitle ?? all.first { $0.id == id }?.shownTitle ?? id
    }

    static let groupOrder = [
        "Navigation", "View", "Tabs", "Files", "Selection", "Drop Stack", "Transfers", "App", "Other",
        "Set in settings.json and actions.json",
    ]

    /// The section heading a command appears under in the Keyboard Shortcuts window.
    static func group(of id: String) -> String {
        switch id {
        case "open", "openWith", "up", "selectLast", "back", "forward", "switchPane", "editPath",
             "palette", "searchDisk", "searchHere", "showInFolder", "go", "toggleFavourite",
             "focusFavourites", "focusVolumes", "syncPanes", "parentInOtherPane", "openInNewTab",
             "openInOtherPane", "swapPanes", "sendToDialog", "connectServer", "expandAll",
             "collapseAll", "revealInFinder", "terminalHere":
            return "Navigation"
        case "singlePane", "dualPane", "toggleDualPane", "equalPanes", "viewThumbnails",
             "viewColumns", "viewList", "viewSizes", "toggleSidebar", "toggleToolbar",
             "toggleToolbarLabels", "customizeToolbar", "togglePreview", "togglePreviewTechnical",
             "togglePathBar", "sort", "thenSort", "sortReset", "sortUseAsDefault", "groupBy",
             "collapseGroups", "expandGroups", "typeFilter", "toggleTheme", "systemTheme",
             "toggleHidden", "reload", "focusFilter", "toggleFilter", "zoomIn", "zoomOut",
             "zoomReset", "quickLook", "info", "folderSizes", "findDuplicates", "comparePanes",
             "compareSelectDifferences", "nextDifference", "previousDifference", "compareDifferencesOnly", "saveWorkspace",
             "updateWorkspace", "manageWorkspaces":
            return "View"
        case "newTab", "closeTab", "nextTab", "previousTab":
            return "Tabs"
        case "copy", "copyToOther", "moveToOther", "rename", "batchRename", "prefixToday",
             "slugifyNames", "newFolder", "newFolderWithSelection", "newFile", "duplicate",
             "newWordDoc", "newExcelDoc", "newPowerPointDoc", "newOther", "templatesFolder", "hideItems",
             "showItems", "editTags", "editComment", "editDefaultApp", "editPermissions",
             "trash", "emptyTrash", "deleteNow", "share", "cloudDownload", "cloudRemoveDownload",
             "undo", "redo", "eject", "compress", "openArchive", "extract", "copyPath", "copyTildePath",
             "copyName", "copyMarkdownLink", "makeSymlink":
            return "Files"
        case "selectAll", "selectPattern", "invertSelection":
            return "Selection"
        case "stackAdd", "stackCopyHere", "stackMoveHere", "stackClear":
            return "Drop Stack"
        case "toggleTransfers", "transferHistory", "pauseAllTransfers", "resumeAllTransfers":
            return "Transfers"
        case "cancelCut", "cancelOperation", "openSettings", "editSettingsFile",
             "keyboardShortcuts", "openKeybindings", "customActions", "openActions", "showMemory", "newWindow":
            return "App"
        default:
            return "Other"
        }
    }

    static var defaultBindings: [KeyBinding] {
        var out: [KeyBinding] = all.compactMap { c in
            guard let key = c.key else { return nil }
            let chords = key.split(separator: " ").compactMap { KeyChord(String($0)) }
            return KeyBinding(chords: chords, command: c.id, args: c.args)
        }
        // ⌃⌘I, the old Get Info key, still works.
        if let old = KeyChord("ctrl+cmd+i") { out.append(KeyBinding(chords: [old], command: "info", args: nil)) }
        // Jumps from settings.json: ⌘J then the letter.
        for (letter, path) in Theme.settings.jumps.sorted(by: { $0.key < $1.key }) {
            if let a = KeyChord("cmd+j"), let b = KeyChord(letter.lowercased()) {
                out.append(KeyBinding(chords: [a, b], command: "go", args: path))
            }
        }
        return out
    }

    static var defaultFileText: String {
        var lines: [String] = [
            "// Filee key bindings, in VS Code's format. Filee reloads this file when you save it.",
            "// Entries here apply on top of Filee's defaults. Add an entry to change a key.",
            "// To remove a default key: { \"key\": \"cmd+r\", \"command\": \"-rename\" }",
            "// Copy (cmd+d), Cut (cmd+x) and Paste (cmd+f) come from the Edit menu and your macOS App Shortcuts.",
            "// Jumps (cmd+j then a letter) come from \"jumps\" in settings.json.",
            "// The defaults, for reference:",
        ]
        for c in all where c.key != nil {
            var entry = "//   { \"key\": \"\(c.key!)\", \"command\": \"\(c.id)\""
            if let a = c.args { entry += ", \"args\": \"\(a)\"" }
            lines.append(entry + " }")
        }
        lines.append("[")
        lines.append("]")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Turns key presses into commands before views and menus see them.
final class Keymap {
    static let shared = Keymap()

    private(set) var bindings: [KeyBinding] = []
    private var defaults: Set<[KeyChord]> = []
    private(set) var errors: [String] = []
    private var pending: [KeyChord] = []
    private var pendingTime: TimeInterval = 0
    /// Custom action keys, from actions.json.
    var actionBindings: [KeyBinding] = []

    static let debug = ProcessInfo.processInfo.environment["FILEE_DEBUG_KEYS"] == "1"
    static weak var qaWindow: NSWindow?

    func load(_ url: URL) {
        let defaults = CommandCatalog.defaultBindings
        self.defaults = Set(defaults.map(\.chords))
        guard let data = try? Data(contentsOf: url) else {
            bindings = defaults
            errors = []
            return
        }
        let parsed = KeybindingParser.parse(data, defaults: defaults)
        bindings = parsed.bindings
        errors = parsed.errors
    }

    /// The key menus and the palette show: one the person chose before a default (Get Info has 2 of those).
    func binding(for command: String, args: String? = nil) -> KeyBinding? {
        let bindings = self.bindings.filter { action(on: $0.chords) == nil }
        if let own = bindings.last(where: { $0.command == command && $0.args == args && !defaults.contains($0.chords) }) { return own }
        return bindings.first { $0.command == command && $0.args == args } ?? bindings.first { $0.command == command && args == nil }
    }

    /// The custom action (actions.json) on these keys: `handle` runs it before any command there.
    func action(on chords: [KeyChord]) -> KeyBinding? {
        actionBindings.last { $0.chords == chords }
    }

    /// A tooltip that names its command's key, with the key as it is now.
    func tip(_ text: String, _ command: String) -> String {
        // The Edit menu's own keys (⌘D and ⌘F are its App Shortcuts) aren't in the key map and never change.
        if bindings.isEmpty || ["copy", "cut", "pasteHere", "undo", "redo"].contains(command) { return text }
        let bound = bindings.filter { $0.command == command && action(on: $0.chords) == nil }.map(\.symbols)
        return KeybindingRules.tip(text, bound: bound, shown: binding(for: command)?.symbols)
    }

    static func chord(from event: NSEvent) -> KeyChord? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key: String
        switch Int(event.keyCode) {
        case 36, 76: key = "enter"
        case 48: key = "tab"
        case 53: key = "escape"
        case 51: key = "backspace"
        case 117: key = "delete"
        case 49: key = "space"
        case 123: key = "left"
        case 124: key = "right"
        case 125: key = "down"
        case 126: key = "up"
        case 115: key = "home"
        case 119: key = "end"
        case 116: key = "pageup"
        case 121: key = "pagedown"
        case 122: key = "f1"
        case 120: key = "f2"
        case 99: key = "f3"
        case 118: key = "f4"
        case 96: key = "f5"
        case 97: key = "f6"
        case 98: key = "f7"
        case 100: key = "f8"
        case 101: key = "f9"
        case 109: key = "f10"
        case 103: key = "f11"
        case 111: key = "f12"
        case 105: key = "f13"
        case 107: key = "f14"
        case 113: key = "f15"
        default:
            guard let chars = event.charactersIgnoringModifiers?.lowercased(), let c = chars.first else { return nil }
            // Layout-independent letters: ⌘J K on any keyboard layout uses the typed character.
            key = String(c)
        }
        return KeyChord(key: key, cmd: flags.contains(.command), shift: flags.contains(.shift),
                        alt: flags.contains(.option), ctrl: flags.contains(.control))
    }

    /// Normalises shifted punctuation so recorded shortcuts match what `Keymap.handle` sees.
    static func normalise(_ chord: KeyChord) -> KeyChord {
        var c = chord
        if c.shift, c.key == "}" { c.key = "]" }
        if c.shift, c.key == "{" { c.key = "[" }
        if c.shift, c.key == "+" { c.key = "=" }
        return c
    }

    /// True when the key press ran a command or started a chord.
    func handle(_ event: NSEvent, in target: NSWindow? = nil) -> Bool {
        guard event.type == .keyDown,
              let window = target ?? NSApp.keyWindow ?? Self.qaWindow,
              let wc = window.windowController as? BrowserWindowController,
              window.attachedSheet == nil,
              let raw = Self.chord(from: event) else { return false }
        let chord = Self.normalise(raw)

        let editingText = window.firstResponder is NSTextView
        // In the sidebar, plain keys move, fold and open there (SidebarOutline): ↩ must not open the pane's selection.
        if window.firstResponder is SidebarOutline, !chord.cmd, !chord.ctrl, pending.isEmpty { return false }
        // A button with the keyboard (⌃F5 to the toolbar, or Tab from there): Space, the arrows and Tab are its own, Esc
        // goes back to the files.
        if let c = window.firstResponder as? NSControl, !(c is NSTableView), !chord.cmd, !chord.ctrl, pending.isEmpty {
            guard chord.key == "escape" else { return false }
            wc.activePane.focusContent()
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !pending.isEmpty, now - pendingTime > 1.5 { pending = [] }
        let sequence = pending + [chord]
        let all = bindings + actionBindings

        let exact = all.filter { $0.chords == sequence }
        let longer = all.contains { $0.chords.count > sequence.count && Array($0.chords.prefix(sequence.count)) == sequence }
        if Self.debug { NSLog("KEY %@ exact=%d longer=%d editing=%d", sequence.map(\.description).joined(separator: " "), exact.count, longer ? 1 : 0, editingText ? 1 : 0) }

        for b in exact.reversed() {
            if editingText {
                let first = b.chords[0]
                if !(first.cmd || first.ctrl) || CommandCatalog.staysWithText(b.command) { continue }
                // ⌘L, ⇧⌘P and the like still work while the path field is open.
            }
            pending = []
            if wc.perform(b.command, args: b.args) { return true }
        }
        if longer, !editingText || chord.cmd || chord.ctrl || !pending.isEmpty {
            pending = sequence
            pendingTime = now
            return true
        }
        if !pending.isEmpty {
            pending = []
            NSSound.beep()
            return true
        }
        return false
    }
}

/// Tooltips that name a key ("New Tab (⌘T)") and follow it when it changes. Views are held weakly.
enum KeyTips {
    private final class Tip: NSObject {
        let text: String
        let command: String
        init(_ text: String, _ command: String) { self.text = text; self.command = command }
    }

    private static let views = NSMapTable<NSView, Tip>.weakToStrongObjects()

    static func set(_ view: NSView, _ text: String, _ command: String) {
        views.setObject(Tip(text, command), forKey: view)
        show(view, Tip(text, command))
    }

    static func refresh() {
        for case let view as NSView in views.keyEnumerator().allObjects {
            if let tip = views.object(forKey: view) { show(view, tip) }
        }
    }

    private static func show(_ view: NSView, _ tip: Tip) {
        let old = view.toolTip
        view.toolTip = Keymap.shared.tip(tip.text, tip.command)
        // VoiceOver reads the name without its key (SPEC 3.11).
        if let old, view.accessibilityLabel() == old { view.setAccessibilityLabel(tip.text.withoutKey) }
    }
}

/// Lets the key map see every key press first.
final class FileeApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        // QA drives the app with its own events: real key presses (Nic typing elsewhere) are dropped.
        if QAHarness.isRunning, event.type == .keyDown || event.type == .keyUp { return }
        if event.type == .keyDown, Keymap.shared.handle(event) { return }
        super.sendEvent(event)
    }
}
