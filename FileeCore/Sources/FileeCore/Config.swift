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
    /// Size Browser: seconds of quiet after a change on disk before the changed folders are read again (0.2-10).
    public var sizeRefreshDelay: Double
    /// Disk search (SPEC 7.3) without `in:`: "mac" (every local disk), "home" or "folder" (the folder it starts from).
    public var searchScope: String
    /// "spotlight" (the walk only where Spotlight doesn't look: temporary folders, network shares) or "walk" (always walk
    /// the folders: slower, needs an `in:` folder or a scope other than "mac", finds what Spotlight leaves out).
    public var searchEngine: String
    /// Results shown at most (1,000 to 20,000): the count says when there are more.
    public var searchLimit: Int
    /// The search field's Names / Contents switch (roadmap item 5): Contents sends plain words as `text:`.
    public var searchContentsSwitch: Bool
    /// Edit > Select by Pattern… starts with "wildcard" (`*.pdf`) or "regex" (a regular expression).
    public var selectPatternMode: String
    /// Compare Panes (roadmap item 8, SPEC 3.8) in the menus, the top bar and the right-click menu.
    public var comparePanes: Bool
    /// Compare Panes: files of different sizes differ.
    public var compareSizes: Bool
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
    /// The list's Size column: always 3 significant digits (8.40, 84.0, 625), the unit in its own grey column.
    /// Off: "8.4 MB" as before. Other places (status bar, Get Info) keep the short form.
    public var sizeThreeDigits: Bool
    /// Type-filter buttons 28 px high with a hover highlight, easier to hit with the mouse. Off: the old 26 px.
    public var largeTypeFilter: Bool
    /// Calm motion (150 ms, no bounce): a dragged row lifts, the spring-loading ring pulses, a copied row fills with
    /// the copy's progress. Always off while System Settings > Accessibility > Display > Reduce motion is on.
    public var calmMotion: Bool
    /// An empty folder shows an icon, "Drop files here, or" and 2 buttons: New Folder, and Paste (N items) while the
    /// clipboard holds files. Off: "Empty folder" and New Folder alone.
    public var emptyFolderHelp: Bool
    /// 3 dots in the middle of the line between the 2 panes: it can be dragged (↔), a double-click splits 50/50.
    public var dividerGrip: Bool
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
    /// Get Info's Checksum row: a digest worked out only when asked (a click on Calculate), with Copy and a match
    /// against the clipboard. Off: no row.
    public var infoChecksums: Bool
    /// The digest Get Info works out first: "sha256" (default), "sha1" or "md5". The row's ▾ menu picks another.
    public var infoChecksumAlgorithm: String
    /// Get Info's Permissions rows (Owner, Group, Everyone) can be changed with a click: that 1 item's mode, never what
    /// is inside a folder, never ownership or ACLs, with Undo. Off: the permissions are shown, not edited.
    public var infoEditPermissions: Bool
    /// File > Delete Immediately (⌥⌘⌫) and its right-click item. It always asks first, Cancel being the default; off: hidden.
    public var deleteImmediately: Bool
    /// The Share submenu (AirDrop, Mail, Messages…) in the right-click menu and the File menu.
    public var shareMenu: Bool
    /// Quick Actions (SPEC 5.10) in the right-click menu: Shrink PDF, Resize Images, Make Video Smaller and the rest,
    /// each only for the files it works on. Off: the submenu is gone.
    public var quickActions: Bool
    /// Go > Connect to Server… (⌘K): mounts SMB, AFP, NFS and FTP shares through macOS.
    public var connectToServer: Bool
    /// Transfers (SPEC 5.6): each copy and move keeps a record in `run/journal/`; after a crash the next launch
    /// offers to remove the half-copied item or resume.
    public var transferRecovery: Bool
    /// Quitting, ejecting or disconnecting while a copy or move runs asks first: wait, or cancel cleanly.
    public var safeQuit: Bool
    /// Copy verification (SPEC 5.9): off, moves (a move to another disk and a Replace, before the original or the
    /// replaced item goes) or all (every copy too). Checks with SHA-256 by default (`verifyAlgorithm`).
    public var verifyCopies: String
    public var verifyAlgorithm: String
    /// The name-clash sheet (SPEC 5.8) shows both items side by side: preview, kind, date and size, which one is newer.
    /// Off: a short question with the same answers.
    public var clashSheetDetails: Bool
    /// The transfer queue (SPEC 5.7): 1 copy or move per disk at a time, the others wait in order. Off: all at once.
    public var transferQueue: Bool
    /// Window > Transfers keeps the last 100 transfers in a History tab, with Retry (`run/transfer-history.json`).
    public var transferHistory: Bool
    /// While copies and moves run, an icon in the menu bar with their progress, Pause, Cancel and Show in Filee.
    public var menuBarTransfers: Bool
    /// Navigation (SPEC 3 and 6, DJ's Keep list PR 5), each with a switch in Settings > Navigation:
    /// the row of drives above each pane's tabs. A click goes to the drive's last folder, a drop copies onto it.
    public var driveBar: Bool
    /// The path bar's ▾ menus: a click on the arrow after a folder lists the folders inside it.
    public var pathFolderMenus: Bool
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
    /// Download Now and Remove Download in the right-click menu, the File menu and the top bar. Remove Download only
    /// frees the local copy (macOS evicts it); it never deletes the file.
    public var cloudDownloads: Bool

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
        sizeRefreshDelay = 1
        searchScope = "mac"
        searchEngine = "spotlight"
        searchLimit = 5000
        searchContentsSwitch = true
        selectPatternMode = "wildcard"
        comparePanes = true
        compareSizes = true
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
        sizeThreeDigits = true
        largeTypeFilter = true
        calmMotion = true
        emptyFolderHelp = true
        dividerGrip = true
        gitStatus = true
        iconSet = "phosphor"
        iconWeight = "auto"
        duotoneSymbols = true
        menuIcons = true
        deleteImmediately = true
        shareMenu = true
        quickActions = true
        connectToServer = true
        transferRecovery = true
        safeQuit = true
        verifyCopies = VerifyMode.off.rawValue
        verifyAlgorithm = ChecksumAlgorithm.sha256.rawValue
        clashSheetDetails = true
        transferQueue = true
        transferHistory = true
        menuBarTransfers = true
        driveBar = true
        pathFolderMenus = true
        sidebarLocations = true
        locationProviderIcons = false
        sidebarRecent = true
        sidebarTags = true
        sidebarWorkspaces = true
        cloudBadges = true
        cloudDownloads = true
        toolbarLabels = false
        infoChecksums = true
        infoChecksumAlgorithm = ChecksumAlgorithm.sha256.rawValue
        infoEditPermissions = true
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
        sizeRefreshDelay = min(10, max(0.2, try c.decodeIfPresent(Double.self, forKey: .sizeRefreshDelay) ?? d.sizeRefreshDelay))
        let scope = try c.decodeIfPresent(String.self, forKey: .searchScope)
        searchScope = ["mac", "home", "folder"].contains(scope ?? "") ? scope! : d.searchScope
        searchEngine = try c.decodeIfPresent(String.self, forKey: .searchEngine) == "walk" ? "walk" : d.searchEngine
        searchLimit = min(20000, max(1000, try c.decodeIfPresent(Int.self, forKey: .searchLimit) ?? d.searchLimit))
        searchContentsSwitch = try c.decodeIfPresent(Bool.self, forKey: .searchContentsSwitch) ?? d.searchContentsSwitch
        selectPatternMode = try c.decodeIfPresent(String.self, forKey: .selectPatternMode) == "regex" ? "regex" : d.selectPatternMode
        comparePanes = try c.decodeIfPresent(Bool.self, forKey: .comparePanes) ?? d.comparePanes
        compareSizes = try c.decodeIfPresent(Bool.self, forKey: .compareSizes) ?? d.compareSizes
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
        sizeThreeDigits = try c.decodeIfPresent(Bool.self, forKey: .sizeThreeDigits) ?? d.sizeThreeDigits
        largeTypeFilter = try c.decodeIfPresent(Bool.self, forKey: .largeTypeFilter) ?? d.largeTypeFilter
        calmMotion = try c.decodeIfPresent(Bool.self, forKey: .calmMotion) ?? d.calmMotion
        emptyFolderHelp = try c.decodeIfPresent(Bool.self, forKey: .emptyFolderHelp) ?? d.emptyFolderHelp
        dividerGrip = try c.decodeIfPresent(Bool.self, forKey: .dividerGrip) ?? d.dividerGrip
        gitStatus = try c.decodeIfPresent(Bool.self, forKey: .gitStatus) ?? d.gitStatus
        iconSet = try c.decodeIfPresent(String.self, forKey: .iconSet) == "system" ? "system" : d.iconSet
        let weight = try c.decodeIfPresent(String.self, forKey: .iconWeight)
        iconWeight = ["regular", "bold"].contains(weight ?? "") ? weight! : d.iconWeight
        duotoneSymbols = try c.decodeIfPresent(Bool.self, forKey: .duotoneSymbols) ?? d.duotoneSymbols
        menuIcons = try c.decodeIfPresent(Bool.self, forKey: .menuIcons) ?? d.menuIcons
        deleteImmediately = try c.decodeIfPresent(Bool.self, forKey: .deleteImmediately) ?? d.deleteImmediately
        shareMenu = try c.decodeIfPresent(Bool.self, forKey: .shareMenu) ?? d.shareMenu
        quickActions = try c.decodeIfPresent(Bool.self, forKey: .quickActions) ?? d.quickActions
        connectToServer = try c.decodeIfPresent(Bool.self, forKey: .connectToServer) ?? d.connectToServer
        transferRecovery = try c.decodeIfPresent(Bool.self, forKey: .transferRecovery) ?? d.transferRecovery
        safeQuit = try c.decodeIfPresent(Bool.self, forKey: .safeQuit) ?? d.safeQuit
        verifyCopies = VerifyMode(rawValue: try c.decodeIfPresent(String.self, forKey: .verifyCopies) ?? "")?.rawValue ?? d.verifyCopies
        verifyAlgorithm = ChecksumAlgorithm(rawValue: try c.decodeIfPresent(String.self, forKey: .verifyAlgorithm) ?? "")?.rawValue
            ?? d.verifyAlgorithm
        clashSheetDetails = try c.decodeIfPresent(Bool.self, forKey: .clashSheetDetails) ?? d.clashSheetDetails
        transferQueue = try c.decodeIfPresent(Bool.self, forKey: .transferQueue) ?? d.transferQueue
        transferHistory = try c.decodeIfPresent(Bool.self, forKey: .transferHistory) ?? d.transferHistory
        menuBarTransfers = try c.decodeIfPresent(Bool.self, forKey: .menuBarTransfers) ?? d.menuBarTransfers
        driveBar = try c.decodeIfPresent(Bool.self, forKey: .driveBar) ?? d.driveBar
        pathFolderMenus = try c.decodeIfPresent(Bool.self, forKey: .pathFolderMenus) ?? d.pathFolderMenus
        sidebarLocations = try c.decodeIfPresent(Bool.self, forKey: .sidebarLocations) ?? d.sidebarLocations
        locationProviderIcons = try c.decodeIfPresent(Bool.self, forKey: .locationProviderIcons) ?? d.locationProviderIcons
        sidebarRecent = try c.decodeIfPresent(Bool.self, forKey: .sidebarRecent) ?? d.sidebarRecent
        sidebarTags = try c.decodeIfPresent(Bool.self, forKey: .sidebarTags) ?? d.sidebarTags
        sidebarWorkspaces = try c.decodeIfPresent(Bool.self, forKey: .sidebarWorkspaces) ?? d.sidebarWorkspaces
        cloudBadges = try c.decodeIfPresent(Bool.self, forKey: .cloudBadges) ?? d.cloudBadges
        cloudDownloads = try c.decodeIfPresent(Bool.self, forKey: .cloudDownloads) ?? d.cloudDownloads
        toolbarLabels = try c.decodeIfPresent(Bool.self, forKey: .toolbarLabels) ?? d.toolbarLabels
        infoChecksums = try c.decodeIfPresent(Bool.self, forKey: .infoChecksums) ?? d.infoChecksums
        let algorithm = try c.decodeIfPresent(String.self, forKey: .infoChecksumAlgorithm)
        infoChecksumAlgorithm = ChecksumAlgorithm(rawValue: algorithm ?? "")?.rawValue ?? d.infoChecksumAlgorithm
        infoEditPermissions = try c.decodeIfPresent(Bool.self, forKey: .infoEditPermissions) ?? d.infoEditPermissions
    }

    public static var fileText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let body = (try? enc.encode(Settings())).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        // Filee settings (SPEC.md 8). Filee reloads this file when you save it.
        // fontName: "System" or any installed font, for the file lists. columns: name, size, modified, kind, added, created, ext, items.
        // jumps: ⌘J then the letter goes to the folder. defaultView: list, columns or thumbnails.
        // windowCorners: rounded or square. cornerRadius: 0 (square) to 10, for the highlights inside the window.
        // searchScope: mac, home or folder. searchEngine: spotlight or walk. searchLimit: 1000 to 20000 results.
        // searchContentsSwitch: the Names / Contents switch on the search field. selectPatternMode: wildcard or regex.
        // comparePanes, compareSizes, compareDates, compareIgnoreCase, compareDifferencesOnly: View > Compare Panes (Settings > Compare).
        // groupBy: the list's groups for folders without their own: none, kind, date, size or tags (Settings > Browser).
        // sortBy: the sort of folders without their own, a key (name, kind, ext, size, modified, added, created, items) and
        // ascending or descending, with an optional second sort after a comma (e.g. "kind ascending, modified descending").
        // folderSorts: folder path -> sort, e.g. "~/Downloads": "added descending". A header click, Shift-click,
        // or View > Sort By / Then Sort By gives a folder its own; Sort By > Reset to Default Sort forgets it (Settings > Browser).
        // networkPreviews: thumbnails and the side preview for files on network drives (Settings > Browser).
        // colourTheme: accent (the macOS accent colour) or location (each pane in the colour of its folder or volume).
        // activePaneEdge, sizeThreeDigits, largeTypeFilter, calmMotion: the pane polish options (Settings > Panes).
        // emptyFolderHelp (Paste and New Folder in an empty folder), dividerGrip (3 dots on the pane divider): Settings > Panes.
        // gitStatus (the Git branch in the path bar, a tag on changed files): Settings > Panes.
        // locationColours: folder path or volume name -> "#rrggbb" or a tag colour (red, orange, yellow, green, blue, purple, pink, teal, grey).
        // iconSet: phosphor or system (SF Symbols). iconWeight: auto (Bold at 16 pt and below), regular or bold.
        // duotoneSymbols: Filee's own features in duotone with the accent colour.
        // menuIcons: icons in the right-click menus (the menu bar is always text only).
        // driveBar, pathFolderMenus, sidebarLocations, locationProviderIcons, sidebarRecent, sidebarTags: Settings > Navigation.
        // sidebarWorkspaces: the saved pane setups in the sidebar (Settings > Workspaces).
        // cloudBadges, cloudDownloads: cloud status badges and Download Now / Remove Download (Settings > Cloud).
        // toolbarLabels: words under the top bar's icons (Icon and Text); false: icons only.
        // infoChecksums, infoChecksumAlgorithm (sha256, sha1 or md5), infoEditPermissions: Get Info (Settings > Features).
        // verifyCopies: off, moves (moves to another disk and Replaces) or all (every copy too); verifyAlgorithm: sha256,
        // sha1 or md5. A copy that doesn't match is removed and the original kept (Settings > Actions).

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

    public func loadSettings() -> (Settings, String?) {
        guard let data = try? Data(contentsOf: settingsURL) else { return (Settings(), nil) }
        do {
            return (try JSONC.decode(Settings.self, from: data), nil)
        } catch {
            return (Settings(), "settings.json: \(error.localizedDescription)")
        }
    }

    public func loadActions() -> ([CustomAction], String?) {
        guard let data = try? Data(contentsOf: actionsURL) else { return (DefaultActions.all, nil) }
        do {
            return (try JSONC.decode([CustomAction].self, from: data), nil)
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
