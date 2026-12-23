import Foundation

/// Every setting in the Settings window (SPEC 8): its section, its group, its name and 1 plain sentence. The window builds
/// its pages from this list, search reads it, and a menu opens a setting by its id, so a setting has 1 place and 1 text.
///
/// A new setting: add its key to `Settings`, 1 `Item` here, and its control in SettingsWindow's `controls`. A unit test fails
/// while a key of settings.json is neither here nor in `fileOnly`; the window's QA fails while an item has no control.
public enum SettingsCatalog {
    public struct Section: Sendable, Identifiable {
        public let id: String
        public let title: String
        /// An icons.json name.
        public let icon: String
        public let groups: [Group]
    }

    public struct Group: Sendable {
        public let title: String
        public let items: [Item]
        init(_ title: String, _ items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    public struct Item: Sendable, Identifiable {
        /// The key in settings.json or state.json; for a row that opens something, a name of its own.
        public let id: String
        public let title: String
        /// 1 sentence. "[toggleSidebar]" is that command's key as it is now (" (⌘B)"), or nothing when it has none.
        public let caption: String
        /// Other words people may type for it in the search field.
        public let words: String
        init(_ id: String, _ title: String, _ caption: String, words: String = "") {
            self.id = id
            self.title = title
            self.caption = caption
            self.words = words
        }
    }

    /// Where a setting is: "Copies and moves › Safety".
    public struct Place: Sendable {
        public let section: Section
        public let group: Group
        public let item: Item
        public var path: String { section.title + " › " + group.title }
    }

    public static let sections: [Section] = [
        Section(id: "general", title: "General", icon: "gearshape", groups: [
            Group("New tabs", [
                Item("newTabPath", "New tabs open in", "The folder a new tab starts in[newTab].", words: "home start"),
                Item("defaultView", "Default view", "How a folder shows until you pick another view for it.", words: "list columns thumbnails"),
                Item("revealInNewTab", "Folders from other apps", "Where a folder that another app hands to Filee opens.",
                     words: "reveal in filee tab pane"),
            ]),
            Group("macOS and Finder", [
                Item("defaultFileBrowser", "Default file browser", "Other apps' Reveal in Finder opens Filee; the Dock still opens Finder.",
                     words: "replace finder viewer"),
                Item("hideDesktop", "Hide desktop icons", "Your files stay in the Desktop folder; Finder restarts once to apply it.", words: "finder"),
                Item("quitFinderOnLaunch", "Quit Finder when Filee opens", "A few macOS features, like Time Machine, may need Finder running."),
            ]),
            Group("Folder access", [
                Item("folderGrants", "Folders Filee may open", "Folders you granted with Grant Access…, for when macOS refused one.",
                     words: "privacy permission full disk files desktop documents downloads"),
            ]),
            Group("By hand", [
                Item("settingsFile", "Settings file", "Everything here is also in ~/.filee/settings.json, and an edit there applies when you save it.",
                     words: "json editor folder config"),
            ]),
        ]),
        Section(id: "window", title: "Window", icon: "macwindow", groups: [
            Group("Layout", [
                Item("toolbarVisible", "Toolbar", "The bar of buttons at the top; right-click it to change its buttons[toggleToolbar].", words: "top bar command capsule"),
                Item("toolbarLabels", "Words beside toolbar icons", "Off: icons only, each with its name under the pointer.", words: "labels text"),
                Item("pathBarVisible", "Path bar", "The clickable path and the item count above each pane's files[togglePathBar].", words: "breadcrumb address"),
                Item("previewVisible", "Preview pane", "The selected file and its details, on the right[togglePreview].", words: "quick look side"),
                Item("transfersVisible", "Keep the Transfers panel open", "Copy and move progress stays above the status bar when nothing runs[toggleTransfers].",
                     words: "progress queue"),
                Item("hideSingleTabBar", "Hide the tab of a single tab", "The tabs come back as soon as a pane has 2.", words: "tab bar"),
            ]),
            Group("Panes", [
                Item("dualPane", "2 panes", "2 folders side by side[dualPane], or 1[singlePane].", words: "dual pane split single"),
                Item("activePaneEdge", "Accent edge on the active pane", "A thin accent line on the left of the pane you are in.", words: "highlight border"),
                Item("dividerButtons", "Copy and Move between the panes", "2 buttons on the line between the panes while files are selected.",
                     words: "divider spine other pane transfer"),
                Item("driveBar", "Drive bar", "Every drive as a button above the tabs: click to go there, drop files to copy them there.",
                     words: "disks volumes eject"),
            ]),
            Group("Workspaces", [
                Item("workspaces", "Saved workspaces", "Both panes' tabs and the window's layout under 1 name: + saves this window, a click on a name renames it.",
                     words: "layout setup manage"),
            ]),
        ]),
        Section(id: "sidebar", title: "Sidebar", icon: "sidebar.left", groups: [
            Group("Layout", [
                Item("sidebarVisible", "Sidebar", "The list of places on the left of the window[toggleSidebar]."),
                Item("sidebarWidth", "Width", "Also a drag of the sidebar's edge.", words: "sidebar size"),
                Item("sidebarFontSize", "Text size", "The rows and their icons follow it.", words: "sidebar font bigger"),
            ]),
            Group("Sections", [
                Item("sidebarLocations", "Locations", "Cloud folders, disks and the Trash; off, only the disks show.", words: "volumes drives icloud dropbox"),
                Item("locationProviderIcons", "macOS icons for cloud folders", "Each cloud folder with its app's own icon.", words: "provider dropbox google drive onedrive"),
                Item("sidebarRecent", "Recent folders", "The last 10 folders you opened; the Go menu lists them either way.", words: "history"),
                Item("sidebarTags", "Tags", "Finder's 7 colours: a click lists every file with that tag.", words: "labels colours"),
                Item("sidebarWorkspaces", "Workspaces", "Your saved workspaces, 1 click away."),
            ]),
            Group("Favourites", [
                Item("favourites", "Favourite folders", "The folders at the top of the sidebar, in this order.", words: "bookmarks pinned"),
            ]),
        ]),
        Section(id: "look", title: "Look", icon: "paintbrush", groups: [
            Group("Theme and colours", [
                Item("theme", "Theme", "Light, Dark, or the same as macOS[toggleTheme].", words: "appearance dark light mode"),
                Item("accentColour", "Accent colour", "Selections and the active pane take the accent colour set in macOS.", words: "color highlight system"),
                Item("colourTheme", "Pane colours", "Every pane in the accent colour, or each in the colour of the place it shows.", words: "location color theme"),
                Item("locationColours", "Location colours", "The colour of each disk and folder, when panes take the colour of their place.", words: "color volume"),
                Item("windowCorners", "Window corners", "Rounded like other Mac windows, or square.", words: "shape"),
                Item("cornerRadius", "Rounding inside the window", "How round selections, tabs and buttons are; 0 is square.", words: "corner radius"),
                Item("calmMotion", "Motion", "Small, quick movements; always off while macOS's Reduce Motion is on.", words: "animation reduce"),
                Item("glassSidebar", "Glass sidebar", "What is behind the window shows softly through the sidebar while Filee is in front.",
                     words: "transparency transparent translucent see-through blur solid"),
                Item("glassStrength", "Glass strength", "How much shows through, in Light and in Dark.",
                     words: "transparency transparent sidebar see-through opacity solid"),
            ]),
            Group("Text", [
                Item("fontName", "File list font", "The font of file names, tabs and the path.", words: "typeface"),
                Item("fontSize", "File list text size", "Also Zoom In[zoomIn] and Zoom Out[zoomOut].", words: "font zoom bigger smaller"),
                Item("uiFontName", "Interface font", "The font of the sidebar, buttons and messages.", words: "typeface"),
                Item("sizeUnitBase1000", "File sizes", "Whether 1 GB is 1,000 MB, as in Finder, or 1,024 MB.", words: "units kb mb gb base"),
                Item("sizeThreeDigits", "Sizes with 3 digits", "8.40 MB and 625 KB, so sizes line up; off, 8.4 MB.", words: "decimals"),
                Item("newTodayMarker", "Dot on today's new files", "A small dot by files created today, until midnight.", words: "marker new"),
            ]),
            Group("Icons", [
                Item("iconSet", "Icon style", "Filee's own icons, or Apple's.", words: "phosphor sf symbols"),
                Item("iconWeight", "Icon weight", "How thick the lines of Filee's own icons are.", words: "bold regular"),
                Item("duotoneSymbols", "Soft fill in icons", "Folders, drives and Filee's own features get a second, lighter colour.", words: "duotone"),
                Item("menuIcons", "Icons in right-click menus", "The menu bar stays text only.", words: "context"),
                Item("thumbnailSize", "Thumbnail size", "The pictures in the Thumbnails view.", words: "grid preview"),
            ]),
        ]),
        Section(id: "browsing", title: "Browsing", icon: "safari", groups: [
            Group("Folders", [
                Item("showHidden", "Invisible files", "Show files whose name starts with a dot in new windows and tabs[toggleHidden].", words: "hidden dotfiles"),
                Item("columns", "List columns", "What the list shows after the name; also a right-click on its headers.",
                     words: "size kind date modified added created extension items"),
                Item("sortBy", "Sort folders by", "For folders you haven't sorted yourself.", words: "order ascending descending"),
                Item("groupBy", "Group lists by", "For folders you haven't grouped yourself.", words: "headers kind date size tags"),
                Item("springLoadedFolders", "Open folders while dragging", "Hold a dragged file over a folder and it opens, after the delay set in macOS.",
                     words: "spring loaded hover"),
                Item("networkPreviews", "Previews on network drives", "Off, large pictures can't slow a server down, and the preview has a button for 1 file.",
                     words: "thumbnails nas server slow"),
                Item("gitStatus", "Git status", "In a Git project: the branch in the path bar and a tag on changed files; Filee only reads it.", words: "branch repository"),
            ]),
            Group("Search", [
                Item("searchScope", "Search in", "Where a search looks when it names no folder[searchDisk].", words: "scope mac home"),
                Item("searchEngine", "Find files with", "Spotlight is fast; the slower way also finds what Spotlight leaves out.", words: "walk index"),
                Item("searchLimit", "Results at most", "The count says when there are more.", words: "maximum number"),
            ]),
            Group("Cloud", [
                Item("cloudBadges", "Cloud status icons", "After a name in a cloud folder: only in the cloud, downloading, uploading or in conflict.",
                     words: "badges icloud dropbox sync download"),
            ]),
        ]),
        Section(id: "copies", title: "Copies and moves", icon: "doc.on.doc", groups: [
            Group("Name clashes", [
                Item("defaultConflictChoice", "When a name is taken", "Ask each time, or always do the same.", words: "conflict replace skip keep both newer merge"),
            ]),
            Group("Safety", [
                Item("verifyCopies", "Check copies", "Compares each copy with its original before Filee calls it done, which takes longer.",
                     words: "verify checksum sha compare"),
            ]),
            Group("Progress", [
                Item("transferQueue", "1 copy per disk at a time", "Other copies to the same disk wait their turn; off, all run at once.", words: "queue pause wait"),
                Item("menuBarTransfers", "Progress in the menu bar", "An icon that fills while copies run, with Pause and Cancel in its menu.", words: "transfers status item"),
            ]),
        ]),
        Section(id: "files", title: "Files and menus", icon: "doc.text", groups: [
            Group("Right-click menu", [
                Item("quickActions", "Quick Actions", "Shrink a PDF, convert or resize images, make a video smaller; the original stays as it is.",
                     words: "context convert jpeg combine"),
                Item("deleteImmediately", "Delete Immediately", "Deletes for good, past the Trash, and always asks first[deleteNow].", words: "permanently erase"),
                Item("actionsFile", "Your own actions", "Scripts and apps you add to the right-click menu, each with its own key if you like.",
                     words: "custom script actions.json key shortcut command"),
            ]),
            Group("Opening files", [
                Item("openZipsInFilee", "Open zips in Filee", "A double-click opens a zip as a read-only folder; off, its default app opens it.", words: "archive extract unzip"),
                Item("terminalApp", "Terminal app", "The app that Open Terminal Here uses[terminalHere].", words: "ghostty iterm shell"),
            ]),
        ]),
        Section(id: "tools", title: "Tools and keys", icon: "wrench.and.screwdriver", groups: [
            Group("Compare Panes", [
                Item("compareDates", "Compare dates", "Files changed more than 2 seconds apart are marked newer or older.", words: "time modified"),
                Item("compareIgnoreCase", "Ignore capitals in names", "Report.pdf and report.pdf count as the same file.", words: "case sensitive"),
                Item("compareDifferencesOnly", "Start with differences only", "Files that match in both panes are hidden from the start.", words: "hide same"),
            ]),
            Group("Size Browser", [
                Item("sizeSkipPrivateFolders", "Skip private folders", "Leaves out the folders macOS would ask you about, like Mail and Documents.", words: "privacy"),
                Item("sizeSkipFolders", "Also skip", "More folders to leave out, with ; between them.", words: "exclude ignore"),
            ]),
            Group("Keys", [
                Item("keybindings", "Keyboard shortcuts", "See and change the key of every command[keyboardShortcuts].", words: "keybindings.json hotkeys"),
                Item("jumps", "Jumps", "⌘J, then a letter, goes straight to a folder.", words: "letter shortcut folder"),
                Item("vimKeys", "Vim keys", "h, j, k and l move through files, so a filter can't start with those 4 letters.", words: "hjkl"),
            ]),
        ]),
    ]

    /// Settings that live only in settings.json: rules by hand, and what a sheet or panel remembers by itself.
    public static let fileOnly: [String: String] = [
        "volumeIcons": "a disk's own icon, by name",
        "folderSorts": "a folder's sort rule: Sort By > Use as Default and a header click cover the rest",
        "selectPatternMode": "Select by Pattern keeps the last pick",
        "infoChecksumAlgorithm": "Get Info keeps the last pick",
    ]

    /// Keys this version no longer has (item 35's audit): the app always does what each one's default did. A settings.json
    /// that still has them loads as before; Filee leaves them out the next time it writes the file.
    public static let retired: Set<String> = [
        "dividerGrip", "emptyFolderHelp", "largeTypeFilter", "transferRecovery", "safeQuit", "clashSheetDetails",
        "transferHistory", "infoChecksums", "infoEditPermissions", "verifyAlgorithm", "shareMenu", "connectToServer",
        "searchContentsSwitch", "comparePanes", "compareSizes", "cloudDownloads", "pathFolderMenus", "sizeRefreshDelay",
    ]

    // MARK: Lookup

    /// Every setting with its place, in the order of the pages.
    public static let places: [Place] = sections.flatMap { s in s.groups.flatMap { g in g.items.map { Place(section: s, group: g, item: $0) } } }

    public static func place(_ id: String) -> Place? { places.first { $0.item.id == id } }

    /// "Copies and moves › Progress", for a message about a setting.
    public static func path(_ id: String) -> String? { place(id)?.path }

    /// The commands a sentence names in brackets.
    public static func commands(in caption: String) -> [String] {
        caption.split(separator: "[").dropFirst().compactMap { $0.split(separator: "]", omittingEmptySubsequences: false).first.map(String.init) }
    }

    /// The sentence with each command's key as it is now: "…on the left of the window (⌘B)." `key` gives nil for none.
    public static func text(_ caption: String, key: (String) -> String?) -> String {
        var out = ""
        var rest = Substring(caption)
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            out += rest[..<open]
            if let k = key(String(rest[rest.index(after: open)..<close])) { out += " (\(k))" }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    // MARK: Search

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// The settings that hold every word typed, in their name, sentence, place or other words: a name that starts with the
    /// first word comes first, then the other names, then the rest, each in the pages' order. Nothing typed finds nothing.
    /// `extra` adds a control's own words (a menu's choices).
    public static func search(_ query: String, extra: (String) -> String = { _ in "" }) -> [Place] {
        let terms = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = terms.first else { return [] }
        var ranked: [(rank: Int, place: Place)] = []
        for p in places {
            let title = fold(p.item.title)
            let all = fold([p.item.title, text(p.item.caption) { _ in nil }, p.path, p.item.words, p.item.id, extra(p.item.id)].joined(separator: " "))
            guard terms.allSatisfy(all.contains) else { continue }
            let inTitle = terms.allSatisfy(title.contains)
            ranked.append((title.hasPrefix(first) && inTitle ? 0 : inTitle ? 1 : 2, p))
        }
        return (0...2).flatMap { r in ranked.filter { $0.rank == r }.map(\.place) }
    }
}
