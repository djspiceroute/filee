import Foundation

/// The icon of each right-click menu item (roadmap R15, SPEC 3 Icons): the file list's menus (a file, a folder, a
/// selection, the empty area), a folder's menu (path crumbs, tabs), the sidebar's rows and the drive bar.
/// Names are icons.json's (SF Symbols' names, drawn as Phosphor unless Settings > Look picks SF Symbols).
///
/// The menu bar stays text only (`MacOSCompat.menuImagesVisible`): these icons are for right-click menus.
/// Choice lists (Sort By's keys, Group By's groups, the type filter's families) keep their check mark and no icon,
/// as macOS's own menus do: `isChoice` says which.
public enum MenuIcons {
    /// Command id (the `representedObject` of a command item, Commands' catalog) -> icon.
    public static let commands: [String: String] = [
        "open": "arrow.up.right.square",
        "openArchive": "folder.open",
        "showInFolder": "folder.open",
        "openInNewTab": "plus.square.on.square",
        "openInOtherPane": "rectangle.split.2x1",
        "cut": "scissors", "cutEmpty": "scissors",
        "copy": "doc.on.doc", "copyEmpty": "doc.on.doc",
        "pasteHere": "doc.on.clipboard", "pasteIntoFolder": "doc.on.clipboard",
        "undo": "arrow.uturn.backward",
        "newFolder": "folder.badge.plus", "newFile": "doc.text",
        "newWordDoc": "doc.richtext", "newExcelDoc": "tablecells", "newPowerPointDoc": "play.rectangle",
        "newFromTemplate": "doc", "newOther": "doc.badge.plus", "templatesFolder": "folder.open",
        "quickLook": "eye", "info": "info.circle",
        "rename": "character.cursor.ibeam", "batchRename": "textformat",
        "duplicate": "square.on.square",
        "copyToOther": "arrow.right.doc.on.clipboard", "moveToOther": "arrow.right.square",
        "cloudDownload": "icloud.and.arrow.down", "cloudRemoveDownload": "xmark.icloud",
        "stackAdd": "tray.and.arrow.down", "stackCopyHere": "tray", "stackMoveHere": "tray.and.arrow.up",
        "stackClear": "xmark",
        "newFolderWithSelection": "folder.badge.plus",
        "copyPath": "link", "copyTildePath": "house", "copyName": "quote.bubble",
        "prefixToday": "calendar", "slugifyNames": "textformat.abc",
        "convertToJPEG": "photo", "createPDF": "doc.text.image",
        "compress": "doc.zipper", "extract": "archivebox",
        "makeSymlink": "arrowshape.turn.up.right",
        "terminalHere": "terminal",
        "revealInFinder": "macwindow.on.rectangle",
        "trash": "trash", "deleteNow": "xmark.circle",
        "viewList": "list.bullet", "viewColumns": "rectangle.split.3x1", "viewThumbnails": "square.grid.2x2",
        "viewSizes": "filee.sizeBrowser",
        "toggleHidden": "eye", "hideItems": "eye.slash", "showItems": "eye",
        "reload": "arrow.clockwise",
        "selectAll": "checkmark.square", "selectPattern": "asterisk", "invertSelection": "arrow.left.arrow.right",
        "searchDisk": "magnifyingglass", "searchHere": "text.magnifyingglass",
        "connectServer": "network",
        "toggleFavouritePath": "star",
        "folderSizes": "chart.pie", "findDuplicates": "square.on.square",
        "collapseGroups": "arrow.down.right.and.arrow.up.left", "expandGroups": "arrow.up.left.and.arrow.down.right",
        // Quick Actions (SPEC 5.10), by file type.
        "quick.shrinkPDF": "arrow.down.doc", "quick.combinePDFs": "doc.on.doc", "quick.resizeImages": "photo.fill",
        "quick.removeLocation": "map", "quick.makeVideoSmaller": "film",
        // Sort per folder (roadmap item 39) and Compare Panes (SPEC 3.8).
        "sortReset": "arrow.uturn.backward", "sortUseAsDefault": "checkmark.square",
        "comparePanes": "notequal.circle", "compareSelectDifferences": "checkmark.square",
        "compareDifferencesOnly": "line.3.horizontal.decrease",
        "nextDifference": "chevron.down", "previousDifference": "chevron.up",
        "customActions": "bolt",
    ]

    /// Items without a command (folder, sidebar, tab and drive menus; submenu titles), by title: the title without
    /// its "…" and without a quoted name (“…”), as `key(_:)` makes it.
    public static let titles: [String: String] = [
        "Open": "arrow.up.right.square",
        "Open in New Tab": "plus.square.on.square",
        "Open in Other Pane": "rectangle.split.2x1",
        "Open the Top of the Drive": "arrow.up.to.line",
        "Open With": "macwindow",
        "Search in This Folder": "text.magnifyingglass",
        "Copy Path": "link", "Copy Path with ~": "house",
        "Paste Into Folder": "doc.on.clipboard",
        "Undo This Copy": "arrow.uturn.backward",
        "Undo This Move": "arrow.uturn.backward",
        "Add to Favourites": "star", "Add Folder to Favourites": "star",
        "Remove from Favourites": "star.fill", "Remove Folder from Favourites": "star.fill",
        "Reveal in Finder": "macwindow.on.rectangle",
        "Close Tab": "xmark", "Close Other Tabs": "xmark.square", "Duplicate Tab": "square.on.square",
        "Eject": "eject.fill",
        "Disk Colour": "paintpalette", "Colour Panes by Disk": "rectangle.split.2x1",
        "Show Sidebar": "sidebar.left", "Hide Sidebar": "eye.slash",
        "Empty Trash": "trash",
        "Remove from Drop Stack": "xmark", "Remove from Recent": "xmark",
        "Show Files Tagged": "tag", "Show Them in the Other Pane": "rectangle.split.2x1",
        "Expand": "arrow.up.left.and.arrow.down.right", "Collapse": "arrow.down.right.and.arrow.up.left",
        "Collapse All Groups": "arrow.down.right.and.arrow.up.left",
        "Expand All Groups": "arrow.up.left.and.arrow.down.right",
        "Hide Invisible Files": "eye.slash", "Show Invisible Files": "eye",
        // Submenus.
        "New": "plus.circle", "View": "square.grid.2x2", "Sort By": "arrow.up.arrow.down", "Then Sort By": "arrow.up.arrow.down", "Group By": "square.stack",
        "Copy As": "link", "Naming": "textformat", "Tools": "wrench.and.screwdriver", "Share": "square.and.arrow.up",
        "Quick Actions": "bolt", "Resize Images": "photo.fill", "Make Video Smaller": "film", "Compare": "notequal.circle",
        // The menu bar icon's menu (SPEC 5.7).
        "Pause": "pause.fill", "Pause All": "pause.fill", "Resume": "play.fill", "Resume All": "play.fill",
        "Cancel": "xmark", "Show in Filee": "macwindow",
        // A workspace's sidebar row (SPEC 3.7).
        "Open Workspace": "arrow.up.right.square", "Update with This Window": "arrow.clockwise",
        "Rename": "character.cursor.ibeam", "Delete Workspace": "trash", "Manage Workspaces": "gearshape",
    ]

    /// Commands whose items are 1 choice of a list: no icon, the check mark says which is on.
    public static let choiceCommands: Set<String> = ["sort", "thenSort", "groupBy", "typeFilter"]

    /// `title` as `titles` keys it: no trailing "…", nothing from a quoted name on, an "Open <app> Here" as "Open Terminal Here".
    public static func key(_ title: String) -> String {
        var t = title
        if let q = t.range(of: " “") { t = String(t[..<q.lowerBound]) }
        while t.hasSuffix("…") || t.hasSuffix(" ") { t.removeLast() }
        return t
    }

    /// The icon for an item: its command first (with the title where the command's item changes its words), else its title.
    public static func symbol(command: String?, title: String) -> String? {
        let k = key(title)
        if let command {
            if choiceCommands.contains(command) { return nil }
            if command.hasPrefix("action:") { return "bolt" }
            switch command {
            case "toggleHidden": return k.hasPrefix("Hide") ? "eye.slash" : "eye"
            case "toggleFavouritePath": return k.hasPrefix("Remove") ? "star.fill" : "star"
            case "searchDisk": return "magnifyingglass"
            default: if let s = commands[command] { return s }
            }
        }
        if let s = titles[k] { return s }
        if k.hasPrefix("Open "), k.hasSuffix(" Here") { return "terminal" }
        // "Tags Settings…", "Drive Bar Settings…": each opens its setting in Settings.
        if k.hasSuffix(" Settings") { return "gearshape" }
        if k.hasPrefix("Convert to JPEG") { return "photo" }
        return nil
    }

    /// Whether an item is a choice in a list (so it has no icon on purpose).
    public static func isChoice(command: String?) -> Bool { command.map(choiceCommands.contains) ?? false }

    /// Every icon name these menus use: each must be in icons.json (a unit test checks).
    public static var allSymbols: Set<String> {
        Set(commands.values).union(titles.values).union(["bolt", "eye.slash", "star.fill", "terminal", "photo"])
    }
}
