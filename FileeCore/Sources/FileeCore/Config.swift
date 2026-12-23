import Foundation

public enum ViewMode: String, Codable, Sendable {
    case list, columns, thumbnails, sizes
}

public enum SortKey: String, Codable, Sendable {
    case name, size, modified, kind, added, created, ext, items
}

/// ~/.filee/settings.json. Every field is optional in the file; missing ones take the default.
public struct Settings: Codable, Equatable, Sendable {
    public struct Favourite: Codable, Equatable, Sendable {
        public var name: String
        public var path: String
        public init(_ name: String, _ path: String) {
            self.name = name
            self.path = path
        }
    }

    /// File list font. "" or "System" = SF Pro.
    public var fontName: String
    public var fontSize: Double
    /// Interface font (sidebar, tabs, status bar).
    public var uiFontName: String
    public var favourites: [Favourite]
    /// Jumps: letter after the ⌘J prefix -> folder.
    public var jumps: [String: String]
    public var showHidden: Bool
    public var vimKeys: Bool
    public var defaultView: ViewMode
    public var columns: [String]
    public var newTodayMarker: Bool
    public var terminalApp: String
    public var thumbnailSize: Double
    /// Folders new tabs open in.
    public var newTabPath: String
    /// Sidebar text size. Rows, icons and headings scale with it.
    public var sidebarFontSize: Double
    /// Volume name -> SF Symbol name or image file, to replace the icon Filee picks ("Omarchy": "terminal").
    public var volumeIcons: [String: String]
    /// "rounded" (the macOS window shape) or "square".
    public var windowCorners: String
    /// Radius of the highlights inside the window (selection, current folder, tab, buttons). 0 = square, 4 = default.
    public var cornerRadius: Double
    public var quitFinderOnLaunch: Bool
    /// Open a new tab instead of using the active pane, when Filee is handed a folder/file to reveal
    /// (Finder's "Reveal in Filee", or any app opening a path) — not the agent CLI's `filee reveal`,
    /// which always uses the active pane.
    public var revealInNewTab: Bool
    /// Drag a file over a folder, hover: the folder opens. Follows the system's own Accessibility
    /// spring-loading delay — Filee has no delay of its own to set.
    public var springLoadedFolders: Bool
    /// Thumbnails and the side preview for files on network drives. Off: a large image can hold a slow drive for minutes, so
    /// they show their type's icon, and the preview has a button for 1 file at a time.
    public var networkPreviews: Bool
    /// What to do on a name conflict without asking. `nil` = always ask (today's only behavior).
    public var defaultConflictChoice: ConflictChoice?
    /// File sizes in base-1000 units ("1 GB" = 1000 MB) instead of base-2 ("1 GB" = 1024 MB).
    public var sizeUnitBase1000: Bool
    /// Hide a pane's tab bar while it has a single tab.
    public var hideSingleTabBar: Bool
    /// Size Browser: skip the folders macOS guards with a privacy prompt (`PrivacyFolders`) when a walk starts above them.
    public var sizeSkipPrivateFolders: Bool
    /// Size Browser: more folders every walk leaves out ("~/Library/Developer"), unless the walk starts inside one.
    public var sizeSkipFolders: [String]
    /// Disk search (SPEC 7.3) without `in:`: "mac" (every local disk), "home" or "folder" (the folder it starts from).
    public var searchScope: String
    /// "spotlight" (the walk only where Spotlight doesn't look: temporary folders, network shares) or "walk" (always walk
    /// the folders: slower, needs an `in:` folder or a scope other than "mac", finds what Spotlight leaves out).
    public var searchEngine: String
    /// Results shown at most (1,000 to 20,000): the count says when there are more.
    public var searchLimit: Int
    /// Edit > Select by Pattern… starts with "wildcard" (`*.pdf`) or "regex" (a regular expression).
    public var selectPatternMode: String
    /// Compare Panes: files changed at different times (more than 2 s apart) are newer or older.
    public var compareDates: Bool
    /// Compare Panes: "Report.pdf" and "report.pdf" are the same name (APFS's default).
    public var compareIgnoreCase: Bool
    /// Compare Panes starts with Show Differences Only on: the items that are the same are hidden.
    public var compareDifferencesOnly: Bool
    /// The list view's Group By for a folder that has none of its own (none, kind, date, size or tags). View > Group By
    /// sets a folder's own, kept in state.json like its sort.
    public var groupBy: String
    /// The sort of a folder that has none of its own and no `folderSorts` rule (roadmap item 39): "name ascending",
    /// "added descending"… A header click or Sort By gives a folder its own, kept in state.json.
    public var sortBy: String
    /// Folder path -> sort, for folders without their own: `{"~/Downloads": "added descending"}`.
    public var folderSorts: [String: String]
    /// "accent" (default): the macOS accent colour everywhere. "location": each pane takes the colour of its folder or
    /// volume (LocationColours). Not state.json's `theme`, which is light or dark.
    public var colourTheme: String
    /// Location colours: folder path or volume name -> hex or Finder tag colour name ("~/Clients/Acme": "green").
    public var locationColours: [String: String]
    /// Opening a zip (↩, double-click) extracts it in Filee, after the safety checks (SPEC 5.3). Off: the zip opens
    /// in its default app (Archive Utility). Extract Here always uses Filee; the safety checks can't be turned off.
    public var openZipsInFilee: Bool
    /// A 3 px accent edge on the left of the active pane (2 panes). Grey while the window isn't the key window.
    public var activePaneEdge: Bool
    /// Copy and Move on the line between the panes while files are selected (SPEC 3, The Spine).
    public var dividerButtons: Bool
    /// The list's Size column: always 3 significant digits (8.40, 84.0, 625), the unit in its own grey column.
    /// Off: "8.4 MB" as before. Other places (status bar, Get Info) keep the short form.
    public var sizeThreeDigits: Bool
    /// Calm motion (150 ms, no bounce): a dragged row lifts, the spring-loading ring pulses, a copied row fills with
    /// the copy's progress. Always off while System Settings > Accessibility > Display > Reduce motion is on.
    public var calmMotion: Bool
    /// The sidebar is macOS's glass. Off: solid. Always solid while macOS's Reduce transparency or Increase contrast is on.
    public var glassSidebar: Bool
    /// How see-through the glass is, 1 to 5 (`SidebarGlass`).
    public var glassStrength: Int
    /// Git (SPEC 3.9): the branch in the path bar and a small tag on changed files. Read only, in the background.
    public var gitStatus: Bool
    /// Interface icons (SPEC 3, Icons): "phosphor" (default: Phosphor and Filee's own symbols) or "system" (SF Symbols).
    public var iconSet: String
    /// Phosphor's weight: "auto" (default: Bold at 16 points and below, Regular above), "regular" or "bold".
    public var iconWeight: String
    /// Filee's own features (Copy to Other, the drop stack, Size Browser, Location colours) and the sidebar's folders and
    /// drives in duotone: a soft fill under the line, the accent colour on the features.
    public var duotoneSymbols: Bool
    /// Icons beside the items of the right-click menus (files, folders, the empty area, the sidebar, tabs, drives).
    /// The menu bar stays text only either way. Off: right-click menus are text only too.
    public var menuIcons: Bool
    /// The top bar (Window > toolbar): words under its icons ("Icon and Text"). Off: icons only, each with its tooltip.
    /// The toolbar's own right-click menu (Icon Only, Icon and Text) writes it too.
    public var toolbarLabels: Bool
    /// The digest Get Info works out first: "sha256" (default), "sha1" or "md5". The row's ▾ menu picks another.
    public var infoChecksumAlgorithm: String
    /// File > Delete Immediately (⌥⌘⌫) and its right-click item. It always asks first, Cancel being the default; off: hidden.
    public var deleteImmediately: Bool
    /// Quick Actions (SPEC 5.10) in the right-click menu: Shrink PDF, Resize Images, Make Video Smaller and the rest,
    /// each only for the files it works on. Off: the submenu is gone.
    public var quickActions: Bool
    /// Copy verification (SPEC 5.9): off, moves (a move to another disk and a Replace, before the original or the
    /// replaced item goes) or all (every copy too). Checks with SHA-256.
    public var verifyCopies: String
    /// The transfer queue (SPEC 5.7): 1 copy or move per disk at a time, the others wait in order. Off: all at once.
    public var transferQueue: Bool
    /// While copies and moves run, an icon in the menu bar with their progress, Pause, Cancel and Show in Filee.
    public var menuBarTransfers: Bool
    /// Navigation (SPEC 3 and 6, DJ's Keep list PR 5), each with a switch in Settings:
    /// the row of drives above each pane's tabs. A click goes to the drive's last folder, a drop copies onto it.
    public var driveBar: Bool
    /// The sidebar's Locations (cloud folders, disks, the Trash) instead of the plain Volumes list.
    public var sidebarLocations: Bool
    /// Locations: each cloud folder with the icon macOS gives it (the provider's) instead of 1 cloud in the accent colour.
    public var locationProviderIcons: Bool
    /// The sidebar's Recent section (also Go > Recent Folders, which stays).
    public var sidebarRecent: Bool
    /// The sidebar's Tags section: Finder's 7 tag colours; a click lists the files with that tag (Spotlight).
    public var sidebarTags: Bool
    /// The sidebar's Workspaces section: each saved pane setup, a click opens it (SPEC 3.7). Window > Workspaces stays.
    public var sidebarWorkspaces: Bool
    /// Cloud folders (iCloud Drive and every File Provider cloud: Dropbox, Google Drive, OneDrive…): a badge after the
    /// name says cloud-only, downloading, uploading, in conflict, failing or shared (SPEC 3, Cloud status).
    public var cloudBadges: Bool

    public init() {
        fontName = "System"
        fontSize = 14
        uiFontName = "Lato"
        favourites = [
            // The home folder by its own name ("nic"), as Finder shows it.
            .init((NSHomeDirectory() as NSString).lastPathComponent, "~"),
            .init("Desktop", "~/Desktop"),
            .init("Documents", "~/Documents"),
            .init("Downloads", "~/Downloads"),
            .init("Applications", "/Applications"),
        ]
        jumps = ["d": "~/Downloads", "h": "~"]
        showHidden = false
        vimKeys = false
        defaultView = .list
        columns = ["name", "size", "modified", "kind"]
        newTodayMarker = true
        terminalApp = "Ghostty"
        thumbnailSize = 160
        newTabPath = "~"
        sidebarFontSize = 14
        volumeIcons = [:]
        windowCorners = "rounded"
        cornerRadius = 4
        quitFinderOnLaunch = false
        revealInNewTab = false
        springLoadedFolders = false
        networkPreviews = false
        defaultConflictChoice = nil
        sizeUnitBase1000 = false
        hideSingleTabBar = false
        sizeSkipPrivateFolders = true
        sizeSkipFolders = []
        searchScope = "mac"
        searchEngine = "spotlight"
        searchLimit = 5000
        selectPatternMode = "wildcard"
        compareDates = true
        compareIgnoreCase = true
        compareDifferencesOnly = false
        groupBy = "none"
        sortBy = FileSortOrder.name.text
        folderSorts = FolderSort.defaultRules
        colourTheme = "accent"
        locationColours = [:]
        openZipsInFilee = true
        activePaneEdge = true
        dividerButtons = true
        sizeThreeDigits = true
        calmMotion = true
        glassSidebar = true
        glassStrength = SidebarGlass.standard
        gitStatus = true
        iconSet = "phosphor"
        iconWeight = "auto"
        duotoneSymbols = true
        menuIcons = true
        deleteImmediately = true
        quickActions = true
        verifyCopies = VerifyMode.off.rawValue
        transferQueue = true
        menuBarTransfers = true
        driveBar = true
        sidebarLocations = true
        locationProviderIcons = false
        sidebarRecent = true
        sidebarTags = true
        sidebarWorkspaces = true
        cloudBadges = true
        toolbarLabels = false
        infoChecksumAlgorithm = ChecksumAlgorithm.sha256.rawValue
    }

    public init(from decoder: Decoder) throws {
        let d = Settings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? d.fontName
        fontSize = min(28, max(9, try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize))
        uiFontName = try c.decodeIfPresent(String.self, forKey: .uiFontName) ?? d.uiFontName
        favourites = try c.decodeIfPresent([Favourite].self, forKey: .favourites) ?? d.favourites
        jumps = try c.decodeIfPresent([String: String].self, forKey: .jumps) ?? d.jumps
        showHidden = try c.decodeIfPresent(Bool.self, forKey: .showHidden) ?? d.showHidden
        vimKeys = try c.decodeIfPresent(Bool.self, forKey: .vimKeys) ?? d.vimKeys
        defaultView = try c.decodeIfPresent(ViewMode.self, forKey: .defaultView) ?? d.defaultView
        columns = try c.decodeIfPresent([String].self, forKey: .columns) ?? d.columns
        newTodayMarker = try c.decodeIfPresent(Bool.self, forKey: .newTodayMarker) ?? d.newTodayMarker
        terminalApp = try c.decodeIfPresent(String.self, forKey: .terminalApp) ?? d.terminalApp
        thumbnailSize = min(384, max(64, try c.decodeIfPresent(Double.self, forKey: .thumbnailSize) ?? d.thumbnailSize))
        newTabPath = try c.decodeIfPresent(String.self, forKey: .newTabPath) ?? d.newTabPath
        sidebarFontSize = min(24, max(10, try c.decodeIfPresent(Double.self, forKey: .sidebarFontSize) ?? d.sidebarFontSize))
        volumeIcons = try c.decodeIfPresent([String: String].self, forKey: .volumeIcons) ?? d.volumeIcons
        windowCorners = try c.decodeIfPresent(String.self, forKey: .windowCorners) == "square" ? "square" : d.windowCorners
        cornerRadius = min(10, max(0, try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? d.cornerRadius))
        quitFinderOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .quitFinderOnLaunch) ?? d.quitFinderOnLaunch
        revealInNewTab = try c.decodeIfPresent(Bool.self, forKey: .revealInNewTab) ?? d.revealInNewTab
        springLoadedFolders = try c.decodeIfPresent(Bool.self, forKey: .springLoadedFolders) ?? d.springLoadedFolders
        networkPreviews = try c.decodeIfPresent(Bool.self, forKey: .networkPreviews) ?? d.networkPreviews
        // A misspelled value here (hand-edited settings.json) falls back to "always ask" rather than
        // failing the whole file's decode — every other field still needs to come through.
        defaultConflictChoice = (try? c.decodeIfPresent(ConflictChoice.self, forKey: .defaultConflictChoice))?.flatMap { $0 } ?? d.defaultConflictChoice
        sizeUnitBase1000 = try c.decodeIfPresent(Bool.self, forKey: .sizeUnitBase1000) ?? d.sizeUnitBase1000
        hideSingleTabBar = try c.decodeIfPresent(Bool.self, forKey: .hideSingleTabBar) ?? d.hideSingleTabBar
        sizeSkipPrivateFolders = try c.decodeIfPresent(Bool.self, forKey: .sizeSkipPrivateFolders) ?? d.sizeSkipPrivateFolders
        sizeSkipFolders = try c.decodeIfPresent([String].self, forKey: .sizeSkipFolders) ?? d.sizeSkipFolders
        let scope = try c.decodeIfPresent(String.self, forKey: .searchScope)
        searchScope = ["mac", "home", "folder"].contains(scope ?? "") ? scope! : d.searchScope
        searchEngine = try c.decodeIfPresent(String.self, forKey: .searchEngine) == "walk" ? "walk" : d.searchEngine
        searchLimit = min(20000, max(1000, try c.decodeIfPresent(Int.self, forKey: .searchLimit) ?? d.searchLimit))
        selectPatternMode = try c.decodeIfPresent(String.self, forKey: .selectPatternMode) == "regex" ? "regex" : d.selectPatternMode
        compareDates = try c.decodeIfPresent(Bool.self, forKey: .compareDates) ?? d.compareDates
        compareIgnoreCase = try c.decodeIfPresent(Bool.self, forKey: .compareIgnoreCase) ?? d.compareIgnoreCase
        compareDifferencesOnly = try c.decodeIfPresent(Bool.self, forKey: .compareDifferencesOnly) ?? d.compareDifferencesOnly
        groupBy = GroupBy(rawValue: try c.decodeIfPresent(String.self, forKey: .groupBy) ?? "")?.rawValue ?? d.groupBy
        sortBy = (try c.decodeIfPresent(String.self, forKey: .sortBy)).flatMap { FileSortOrder(parsing: $0) }?.text ?? d.sortBy
        folderSorts = (try? c.decodeIfPresent([String: String].self, forKey: .folderSorts)) ?? d.folderSorts
        colourTheme = try c.decodeIfPresent(String.self, forKey: .colourTheme) == "location" ? "location" : d.colourTheme
        locationColours = try c.decodeIfPresent([String: String].self, forKey: .locationColours) ?? d.locationColours
        openZipsInFilee = try c.decodeIfPresent(Bool.self, forKey: .openZipsInFilee) ?? d.openZipsInFilee
        activePaneEdge = try c.decodeIfPresent(Bool.self, forKey: .activePaneEdge) ?? d.activePaneEdge
        dividerButtons = try c.decodeIfPresent(Bool.self, forKey: .dividerButtons) ?? d.dividerButtons
        sizeThreeDigits = try c.decodeIfPresent(Bool.self, forKey: .sizeThreeDigits) ?? d.sizeThreeDigits
        calmMotion = try c.decodeIfPresent(Bool.self, forKey: .calmMotion) ?? d.calmMotion
        glassSidebar = try c.decodeIfPresent(Bool.self, forKey: .glassSidebar) ?? d.glassSidebar
        glassStrength = (try? c.decodeIfPresent(Double.self, forKey: .glassStrength)).flatMap { $0 }.map(SidebarGlass.notch) ?? d.glassStrength
        gitStatus = try c.decodeIfPresent(Bool.self, forKey: .gitStatus) ?? d.gitStatus
        iconSet = try c.decodeIfPresent(String.self, forKey: .iconSet) == "system" ? "system" : d.iconSet
        let weight = try c.decodeIfPresent(String.self, forKey: .iconWeight)
        iconWeight = ["regular", "bold"].contains(weight ?? "") ? weight! : d.iconWeight
        duotoneSymbols = try c.decodeIfPresent(Bool.self, forKey: .duotoneSymbols) ?? d.duotoneSymbols
        menuIcons = try c.decodeIfPresent(Bool.self, forKey: .menuIcons) ?? d.menuIcons
        deleteImmediately = try c.decodeIfPresent(Bool.self, forKey: .deleteImmediately) ?? d.deleteImmediately
        quickActions = try c.decodeIfPresent(Bool.self, forKey: .quickActions) ?? d.quickActions
        verifyCopies = VerifyMode(rawValue: try c.decodeIfPresent(String.self, forKey: .verifyCopies) ?? "")?.rawValue ?? d.verifyCopies
        transferQueue = try c.decodeIfPresent(Bool.self, forKey: .transferQueue) ?? d.transferQueue
        menuBarTransfers = try c.decodeIfPresent(Bool.self, forKey: .menuBarTransfers) ?? d.menuBarTransfers
        driveBar = try c.decodeIfPresent(Bool.self, forKey: .driveBar) ?? d.driveBar
        sidebarLocations = try c.decodeIfPresent(Bool.self, forKey: .sidebarLocations) ?? d.sidebarLocations
        locationProviderIcons = try c.decodeIfPresent(Bool.self, forKey: .locationProviderIcons) ?? d.locationProviderIcons
        sidebarRecent = try c.decodeIfPresent(Bool.self, forKey: .sidebarRecent) ?? d.sidebarRecent
        sidebarTags = try c.decodeIfPresent(Bool.self, forKey: .sidebarTags) ?? d.sidebarTags
        sidebarWorkspaces = try c.decodeIfPresent(Bool.self, forKey: .sidebarWorkspaces) ?? d.sidebarWorkspaces
        cloudBadges = try c.decodeIfPresent(Bool.self, forKey: .cloudBadges) ?? d.cloudBadges
        toolbarLabels = try c.decodeIfPresent(Bool.self, forKey: .toolbarLabels) ?? d.toolbarLabels
        let algorithm = try c.decodeIfPresent(String.self, forKey: .infoChecksumAlgorithm)
        infoChecksumAlgorithm = ChecksumAlgorithm(rawValue: algorithm ?? "")?.rawValue ?? d.infoChecksumAlgorithm
    }

    public static var fileText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let body = (try? enc.encode(Settings())).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        // Filee settings (SPEC.md 8). Filee reloads this file when you save it, and leaves out names it doesn't know.
        // fontName: "System" or any installed font, for the file lists. columns: name, size, modified, kind, added, created, ext, items.
        // jumps: ⌘J then the letter goes to the folder. defaultView: list, columns or thumbnails.
        // windowCorners: rounded or square. cornerRadius: 0 (square) to 10, for the highlights inside the window.
        // searchScope: mac, home or folder. searchEngine: spotlight or walk. searchLimit: 1000 to 20000 results.
        // selectPatternMode: wildcard or regex, what Select by Pattern starts with (it keeps your last pick).
        // compareDates, compareIgnoreCase, compareDifferencesOnly: View > Compare Panes (Settings > Tools and keys).
        // groupBy: the list's groups for folders without their own: none, kind, date, size or tags (Settings > Browsing).
        // sortBy: the sort of folders without their own, a key (name, kind, ext, size, modified, added, created, items) and
        // ascending or descending, with an optional second sort after a comma (e.g. "kind ascending, modified descending").
        // folderSorts: folder path -> sort, e.g. "~/Downloads": "added descending". A header click, Shift-click,
        // or View > Sort By / Then Sort By gives a folder its own; Sort By > Reset to Default Sort forgets it (Settings > Browsing).
        // networkPreviews: thumbnails and the side preview for files on network drives (Settings > Browsing).
        // colourTheme: accent (the macOS accent colour) or location (each pane in the colour of its folder or volume).
        // activePaneEdge, dividerButtons, driveBar: Settings > Window. sizeThreeDigits, calmMotion: Settings > Look.
        // glassSidebar: see-through, or solid. glassStrength: 1 (more see-through) to 5 (more solid) (Settings > Look).
        // gitStatus (the Git branch in the path bar, a tag on changed files): Settings > Browsing.
        // locationColours: folder path or volume name -> "#rrggbb" or a tag colour (red, orange, yellow, green, blue, purple, pink, teal, grey).
        // iconSet: phosphor or system (SF Symbols). iconWeight: auto (Bold at 16 pt and below), regular or bold.
        // duotoneSymbols: Filee's own features in duotone with the accent colour.
        // menuIcons: icons in the right-click menus (the menu bar is always text only).
        // sidebarLocations, locationProviderIcons, sidebarRecent, sidebarTags, sidebarWorkspaces: Settings > Sidebar.
        // cloudBadges: icons after the names in cloud folders (Settings > Browsing).
        // toolbarLabels: words under the top bar's icons (Icon and Text); false: icons only.
        // infoChecksumAlgorithm: sha256, sha1 or md5, the checksum Get Info starts with (it keeps your last pick).
        // verifyCopies: off, moves (moves to another disk and Replaces) or all (every copy too). A copy that
        // doesn't match is removed and the original kept (Settings > Copies and moves).

        """ + body + "\n"
    }
}

/// 1 tab of a pane. The view and sort are set only in a workspace (SPEC 3.7): the window's own tabs follow each
/// folder's memory (`folders`), so state.json's `panes` keep only the path.
public struct TabState: Codable, Equatable, Sendable {
    public var path: String
    public var view: ViewMode?
    public var sort: SortKey?
    public var ascending: Bool?
    /// The second sort as text ("modified descending"). A string, so a value this build doesn't know is ignored.
    public var then: String?
    public init(path: String, view: ViewMode? = nil, sort: SortKey? = nil, ascending: Bool? = nil, then: String? = nil) {
        self.path = path
        self.view = view
        self.sort = sort
        self.ascending = ascending
        self.then = then
    }

    /// A view or sort this build doesn't know is dropped, never the tab.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        view = try? c.decodeIfPresent(ViewMode.self, forKey: .view)
        sort = try? c.decodeIfPresent(SortKey.self, forKey: .sort)
        ascending = try? c.decodeIfPresent(Bool.self, forKey: .ascending)
        then = try? c.decodeIfPresent(String.self, forKey: .then)
    }
}

public struct PaneState: Codable, Equatable, Sendable {
    public var tabs: [TabState]
    public var activeTab: Int
    public init(tabs: [TabState], activeTab: Int = 0) {
        self.tabs = tabs
        self.activeTab = activeTab
    }
}

/// Per-folder view memory: view, sort.
public struct FolderView: Codable, Equatable, Sendable {
    public var view: ViewMode?
    public var sort: SortKey?
    public var ascending: Bool?
    /// View > Then Sort By for this folder: the second sort as text ("modified descending"). A string, so a value this
    /// build doesn't know can't make state.json unreadable.
    public var then: String?
    /// View > Group By for this folder (the list view): a GroupBy raw value. A string, so a value this build doesn't
    /// know can't make state.json unreadable.
    public var group: String?
    public var thumbnailSize: Double?
    public init() {}

    /// A value this build can't read is dropped alone: 1 bad folder entry must not lose the tabs and workspaces.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        view = try? c.decodeIfPresent(ViewMode.self, forKey: .view)
        sort = try? c.decodeIfPresent(SortKey.self, forKey: .sort)
        ascending = try? c.decodeIfPresent(Bool.self, forKey: .ascending)
        then = try? c.decodeIfPresent(String.self, forKey: .then)
        group = try? c.decodeIfPresent(String.self, forKey: .group)
        thumbnailSize = try? c.decodeIfPresent(Double.self, forKey: .thumbnailSize)
    }
}

/// ~/.filee/state.json: restored at launch.
public struct AppState: Codable, Equatable, Sendable {
    public var frame: String?
    public var panes: [PaneState]
    public var activePane: Int
    public var dualPane: Bool
    public var sidebarVisible: Bool
    /// The top bar: the window's toolbar of capsules (navigation, the folder, views, file commands, panes, filter).
    public var toolbarVisible: Bool
    /// The side preview right of the panes.
    public var previewVisible: Bool
    /// The preview's Technical details, open or folded.
    public var previewTechnical: Bool
    /// The row above each pane's files: Back, Forward, Up, the clickable path and the item count (View > Show or Hide Path Bar).
    public var pathBarVisible: Bool
    /// The copy and move progress panel kept open while nothing runs (Window > Transfers).
    public var transfersVisible: Bool
    public var sidebarWidth: Double
    /// The left pane's share of the room in dual pane (PaneSplit): 0.5 is equal halves.
    public var paneSplit: Double
    public var recent: [String]
    public var dropStack: [String]
    public var folders: [String: FolderView]
    public var zoomSteps: Int
    /// "system", "light" or "dark".
    public var theme: String
    /// Favourites and branches folded in the sidebar tree.
    public var collapsedFavourites: [String]
    /// Connect to Server's recent addresses, newest first, never with a password (ServerAddress.remember).
    public var recentServers: [String]
    /// The size each resizable panel was left at, by panel ("settings", "info", "rename"): NSStringFromSize.
    public var panelSizes: [String: String]
    /// The drive bar: the last folder each volume showed, by mount point (VolumeMemory).
    public var volumeFolders: [String: String]
    /// Folders granted with Grant Access… (FolderAccess): absolute path -> security-scoped bookmark.
    public var folderGrants: [String: Data]
    /// Saved pane setups (SPEC 3.7), in the user's order.
    public var workspaces: [Workspace]
    /// The workspace opened or saved last: checked in Window > Workspaces, and Update Workspace saves over it.
    public var currentWorkspace: String?

    public init() {
        frame = nil
        panes = []
        activePane = 0
        dualPane = true
        sidebarVisible = true
        toolbarVisible = true
        previewVisible = false
        previewTechnical = false
        pathBarVisible = true
        transfersVisible = false
        sidebarWidth = 260
        paneSplit = PaneSplit.equal
        recent = []
        dropStack = []
        folders = [:]
        zoomSteps = 0
        theme = "system"
        collapsedFavourites = []
        recentServers = []
        panelSizes = [:]
        volumeFolders = [:]
        folderGrants = [:]
        workspaces = []
        currentWorkspace = nil
    }

    public init(from decoder: Decoder) throws {
        let d = AppState()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = try c.decodeIfPresent(String.self, forKey: .frame)
        panes = try c.decodeIfPresent([PaneState].self, forKey: .panes) ?? d.panes
        activePane = try c.decodeIfPresent(Int.self, forKey: .activePane) ?? d.activePane
        dualPane = try c.decodeIfPresent(Bool.self, forKey: .dualPane) ?? d.dualPane
        sidebarVisible = try c.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? d.sidebarVisible
        toolbarVisible = try c.decodeIfPresent(Bool.self, forKey: .toolbarVisible) ?? d.toolbarVisible
        previewVisible = try c.decodeIfPresent(Bool.self, forKey: .previewVisible) ?? d.previewVisible
        previewTechnical = try c.decodeIfPresent(Bool.self, forKey: .previewTechnical) ?? d.previewTechnical
        pathBarVisible = try c.decodeIfPresent(Bool.self, forKey: .pathBarVisible) ?? d.pathBarVisible
        transfersVisible = try c.decodeIfPresent(Bool.self, forKey: .transfersVisible) ?? d.transfersVisible
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? d.sidebarWidth
        paneSplit = PaneSplit.clamp(try c.decodeIfPresent(Double.self, forKey: .paneSplit) ?? d.paneSplit)
        recent = try c.decodeIfPresent([String].self, forKey: .recent) ?? d.recent
        dropStack = try c.decodeIfPresent([String].self, forKey: .dropStack) ?? d.dropStack
        folders = try c.decodeIfPresent([String: FolderView].self, forKey: .folders) ?? d.folders
        zoomSteps = try c.decodeIfPresent(Int.self, forKey: .zoomSteps) ?? d.zoomSteps
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? d.theme
        collapsedFavourites = try c.decodeIfPresent([String].self, forKey: .collapsedFavourites) ?? d.collapsedFavourites
        recentServers = try c.decodeIfPresent([String].self, forKey: .recentServers) ?? d.recentServers
        panelSizes = try c.decodeIfPresent([String: String].self, forKey: .panelSizes) ?? d.panelSizes
        volumeFolders = try c.decodeIfPresent([String: String].self, forKey: .volumeFolders) ?? d.volumeFolders
        folderGrants = (try? c.decodeIfPresent([String: Data].self, forKey: .folderGrants)) ?? d.folderGrants
        // 1 bad workspace (a hand edit) costs only itself.
        workspaces = ((try? c.decodeIfPresent([Lenient<Workspace>].self, forKey: .workspaces)) ?? []).compactMap(\.value)
        currentWorkspace = try? c.decodeIfPresent(String.self, forKey: .currentWorkspace)
    }
}

/// Decodes 1 element of a list, or nil instead of failing the whole list.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// The ~/.filee folder (FILEE_HOME moves it). Folder 0700, files 0600.
public final class ConfigStore: @unchecked Sendable {
    public let home: URL
    public var settingsURL: URL { home.appendingPathComponent("settings.json") }
    public var keybindingsURL: URL { home.appendingPathComponent("keybindings.json") }
    public var actionsURL: URL { home.appendingPathComponent("actions.json") }
    public var stateURL: URL { home.appendingPathComponent("state.json") }
    /// The person's own templates: each shows in New ▾ (SPEC 5.5).
    public var templatesURL: URL { home.appendingPathComponent("templates") }
    public var logsURL: URL { home.appendingPathComponent("logs") }
    /// Running copies and moves, for recovery after a crash (SPEC 5.6).
    public var journalURL: URL { home.appendingPathComponent("run/journal") }
    public var transferHistoryURL: URL { home.appendingPathComponent("run/transfer-history.json") }

    public init(home: URL? = nil) {
        if let home {
            self.home = home
        } else if let env = ProcessInfo.processInfo.environment["FILEE_HOME"], !env.isEmpty {
            self.home = URL(fileURLWithPath: env.expandingHome)
        } else {
            self.home = URL(fileURLWithPath: "~/.filee".expandingHome)
        }
    }

    /// Creates the folder and the default files that don't exist yet.
    public func ensureDefaults(keybindingsText: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logsURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logsURL.path)
        let defaults: [(URL, String)] = [
            (settingsURL, Settings.fileText),
            (keybindingsURL, keybindingsText),
            (actionsURL, DefaultActions.fileText),
        ]
        for (url, text) in defaults where !fm.fileExists(atPath: url.path) {
            write(text, to: url)
        }
    }

    /// With an error, the settings are the defaults: the caller keeps the ones it has, and never writes these over the file.
    public func loadSettings() -> (Settings, String?) {
        let data: Data
        do {
            data = try Data(contentsOf: settingsURL)
        } catch {
            guard FileManager.default.fileExists(atPath: settingsURL.path) else { return (Settings(), nil) }
            return (Settings(), "settings.json: \(error.localizedDescription)")
        }
        do {
            return (try JSONC.decode(Settings.self, from: data), nil)
        } catch {
            return (Settings(), "settings.json: \(error.localizedDescription)")
        }
    }

    /// Writes the settings, keeping the comment lines at the top of the file. A file with a mistake in it is never
    /// written over: it holds settings Filee couldn't read. Returns why nothing was written, nil when it was.
    public func saveSettings(_ settings: Settings) -> String? {
        if let problem = loadSettings().1 { return problem }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do { data = try enc.encode(settings) } catch { return "settings.json: \(error.localizedDescription)" }
        let text = (try? String(contentsOf: settingsURL, encoding: .utf8)) ?? ""
        let comments = text.split(separator: "\n", omittingEmptySubsequences: false).prefix { $0.hasPrefix("//") }.joined(separator: "\n")
        write((comments.isEmpty ? "" : comments + "\n\n") + String(decoding: data, as: UTF8.self) + "\n", to: settingsURL)
        return nil
    }

    public func loadActions() -> ([CustomAction], String?) {
        guard let data = try? Data(contentsOf: actionsURL) else { return (DefaultActions.all, nil) }
        do {
            let entries = try ActionsEditor.load(String(decoding: data, as: UTF8.self))
            return (entries.map(\.action), nil)
        } catch {
            return ([], "actions.json: \(error.localizedDescription)")
        }
    }

    public func loadState() -> AppState {
        guard let data = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(AppState.self, from: data) else { return AppState() }
        return s
    }

    public func saveState(_ state: AppState) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(state) else { return }
        write(String(decoding: data, as: UTF8.self), to: stateURL)
    }

    /// Atomic write with 0600 permissions.
    public func write(_ text: String, to url: URL) {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
        if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.moveItem(at: tmp, to: url) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
