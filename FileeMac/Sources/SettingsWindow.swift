import AppKit
import FileeCore
import UniformTypeIdentifiers

/// The Settings window (⌘,): a sidebar of sections down the left, grouped under headings, with a search field on top
/// (DJ's pick, 21st December 2026: a list never runs out of room, where a toolbar hid tabs behind »). Every control
/// writes the same key the menus, the command bar and
/// settings.json use: settings.json keys go through `AppDelegate.updateSettings`, the window layout
/// (state.json) goes through the active window's own commands, so a menu item and its Settings
/// control never disagree.
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = SettingsWindowController()
    /// Whether the window was made yet: a change elsewhere (Workspaces) doesn't build it just to refresh it.
    private(set) static var created = false

    /// The sections' list down the left.
    static let sidebarWidth: CGFloat = 200
    /// The narrowest a pane can be: the captions (408 wide) plus its margins; the lists start at 400.
    static let paneMinWidth: CGFloat = 480
    /// The narrowest and shortest Settings can be: the list and the narrowest pane. Both scroll past that.
    static let minSize = NSSize(width: sidebarWidth + paneMinWidth, height: 240)
    /// The size a first open starts at (it fits a 1024 x 768 screen).
    static let defaultSize = NSSize(width: 820, height: 560)

    private var panes: [String: NSView] = [:]
    private var defaultBrowserSwitch: NSSwitch?
    private var hideDesktopSwitch: NSSwitch?
    private var quitFinderSwitch: NSSwitch?
    // Browser pane
    private var showHiddenSwitch: NSSwitch?
    private var defaultViewPopup: NSPopUpButton?
    private var newTabPathField: NSTextField?
    private var revealInNewTabPopup: NSPopUpButton?
    private var springLoadedSwitch: NSSwitch?
    private var networkPreviewsSwitch: NSSwitch?
    // Features pane
    private var vimKeysSwitch: NSSwitch?
    private var terminalAppField: NSTextField?
    private var defaultConflictPopup: NSPopUpButton?
    private var openZipsSwitch: NSSwitch?
    private var infoChecksumsSwitch: NSSwitch?
    private var infoChecksumPopup: NSPopUpButton?
    private var infoPermissionsSwitch: NSSwitch?
    private var iconSetPopup: NSPopUpButton?
    private var iconWeightPopup: NSPopUpButton?
    private var duotoneSwitch: NSSwitch?
    private var menuIconsSwitch: NSSwitch?
    private var deleteNowSwitch: NSSwitch?
    private var shareMenuSwitch: NSSwitch?
    private var quickActionsSwitch: NSSwitch?
    private var connectServerSwitch: NSSwitch?
    private var transferRecoverySwitch: NSSwitch?
    private var safeQuitSwitch: NSSwitch?
    private var verifyCopiesPopup: NSPopUpButton?
    private var verifyAlgorithmPopup: NSPopUpButton?
    private var clashDetailsSwitch: NSSwitch?
    private var transferQueueSwitch: NSSwitch?
    private var transferHistorySwitch: NSSwitch?
    private var menuBarTransfersSwitch: NSSwitch?
    // Appearance pane
    private var fontNameField: NSTextField?
    private var fontSizeSlider: NSSlider?
    private var uiFontNameField: NSTextField?
    private var sidebarFontSizeSlider: NSSlider?
    private var thumbnailSizeSlider: NSSlider?
    private var newTodayMarkerSwitch: NSSwitch?
    private var windowCornersPopup: NSPopUpButton?
    /// The line under Window corners when Square can't be used on this macOS (QA reads it).
    private(set) var windowCornersNote: NSTextField?
    private var cornerRadiusSlider: NSSlider?
    private var fontSizeValueLabel: NSTextField?
    private var sidebarFontSizeValueLabel: NSTextField?
    private var thumbnailSizeValueLabel: NSTextField?
    private var cornerRadiusValueLabel: NSTextField?
    private var themePopup: NSPopUpButton?
    private var sizeUnitPopup: NSPopUpButton?
    private var hideTabBarSwitch: NSSwitch?
    private var activePaneEdgeSwitch: NSSwitch?
    private var sizeThreeDigitsSwitch: NSSwitch?
    private var largeTypeFilterSwitch: NSSwitch?
    private var calmMotionSwitch: NSSwitch?
    private var emptyFolderHelpSwitch: NSSwitch?
    private var dividerGripSwitch: NSSwitch?
    private var gitStatusSwitch: NSSwitch?
    // Navigation pane
    private var driveBarSwitch: NSSwitch?
    private var pathMenusSwitch: NSSwitch?
    private var locationsSwitch: NSSwitch?
    private var providerIconsSwitch: NSSwitch?
    private var recentSwitch: NSSwitch?
    private var tagsSwitch: NSSwitch?
    private var cloudBadgesSwitch: NSSwitch?
    private var comparePanesSwitch: NSSwitch?
    private var compareSizesSwitch: NSSwitch?
    private var compareDatesSwitch: NSSwitch?
    private var compareIgnoreCaseSwitch: NSSwitch?
    private var compareDifferencesOnlySwitch: NSSwitch?
    private var cloudDownloadsSwitch: NSSwitch?
    // Features pane, Size Browser
    private var sizeSkipPrivateSwitch: NSSwitch?
    private var sizeSkipFoldersField: NSTextField?
    private var sizeRefreshSlider: NSSlider?
    private var sizeRefreshValueLabel: NSTextField?
    // Search pane
    private var searchScopePopup: NSPopUpButton?
    private var searchEnginePopup: NSPopUpButton?
    private var searchLimitPopup: NSPopUpButton?
    private var searchContentsSwitchToggle: NSSwitch?
    private var selectPatternModePopup: NSPopUpButton?
    private var groupByPopup: NSPopUpButton?
    private var sortByPopup: NSPopUpButton?
    private var sortOrderPopup: NSPopUpButton?
    private let searchScopeOptions = ["mac", "home", "folder"]
    private let searchEngineOptions = ["spotlight", "walk"]
    private let searchLimitOptions = [1000, 2000, 5000, 10000, 20000]
    // Window pane (state.json: the active window's layout)
    private var commandBarSwitch: NSSwitch?
    private var toolbarLabelsSwitch: NSSwitch?
    private var sidebarSwitch: NSSwitch?
    private var previewSwitch: NSSwitch?
    private var pathBarSwitch: NSSwitch?
    private var transfersSwitch: NSSwitch?
    private var dualPaneSwitch: NSSwitch?
    private var sidebarWidthSlider: NSSlider?
    private var sidebarWidthValueLabel: NSTextField?
    // Browser pane: list columns
    private var columnChecks: [ListColumn: NSButton] = [:]
    // Sidebar pane
    private var favouritesTable: SettingsListTable?
    private var jumpsTable: SettingsListTable?
    // Folder Access pane
    private var accessTable: SettingsListTable?
    // Workspaces pane: the table and the names its rows showed before an edit (WorkspaceList.edited)
    private var workspacesTable: SettingsListTable?
    private var workspaceRowNames: [String] = []
    private var sidebarWorkspacesSwitch: NSSwitch?
    // Colours pane
    private var colourThemePopup: NSPopUpButton?
    private let locationRows = NSStackView()
    /// The rows scroll once they pass `locationRowsMaxHeight`: many volumes and folders still fit the window.
    private let locationScroll = NSScrollView()
    private var locationScrollHeight: NSLayoutConstraint?
    private let locationRowsMaxHeight: CGFloat = 260

    // The sections' list (option C)
    private let sectionTable = NSTableView()
    private let searchField = NSSearchField()
    /// Where the current pane sits, right of the list.
    private let detail = NSView()
    /// The list's rows: a heading, or a pane by its id. Rebuilt by the search field.
    private enum SectionRow: Equatable { case heading(String), pane(String) }
    private var sectionRows: [SectionRow] = []
    /// The pane shown now.
    private(set) var currentPane = "general"
    /// Every pane's words (its name, its group, its labels, captions and popup items), for the search field.
    private var searchText: [String: String] = [:]

    private init() {
        let window = FileeWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        // Resizable (DJ, 21st December 2026): the list and every pane scroll instead of clipping. The size the user
        // leaves it at is kept in state.json (`panelSizes.settings`).
        window.contentMinSize = Self.minSize
        super.init(window: window)
        Self.created = true
        window.delegate = self
        window.contentView = buildRoot()
        if let saved = AppDelegate.shared.panelSize("settings", min: Self.minSize, window: window) {
            window.setContentSize(saved)
        }
        buildPanes()
        indexPanes()
        reloadSections()
        showPane("general")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the window, bringing it forward if already open, and refreshes every
    /// toggle from live OS/settings state (another app, or Terminal, may have changed
    /// it while the window was closed).
    func show() {
        refresh()
        let wasVisible = window?.isVisible == true
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if !wasVisible { window?.center() }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opens Settings on 1 pane (Window > Workspaces > Manage Workspaces…).
    func show(pane id: String) {
        show()
        showPane(id)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        AppDelegate.shared.rememberPanelSize("settings", window.contentRect(forFrameRect: window.frame).size)
    }

    /// QA: whether every section is in the list (the search field empty) and every row can be reached: it fits, or
    /// the list scrolls to it.
    var qaSectionsAllListed: Bool {
        let listed = listedPanes
        guard Set(listed) == Set(panes.keys), let scroll = sectionTable.enclosingScrollView else { return false }
        sectionTable.layoutSubtreeIfNeeded()
        return sectionTable.frame.height <= scroll.contentView.bounds.height + 0.5 || scroll.hasVerticalScroller
    }

    /// Settings can change behind the window's back (a menu item, the command bar, a drag of the
    /// sidebar edge, settings.json in an editor): coming back to it shows the live values.
    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    /// Every control from the live settings, state and OS values.
    func refresh() {
        defaultBrowserSwitch?.state = FinderIntegration.isDefaultFileViewer() ? .on : .off
        hideDesktopSwitch?.state = FinderIntegration.isDesktopHidden() ? .on : .off
        quitFinderSwitch?.state = Theme.settings.quitFinderOnLaunch ? .on : .off
        showHiddenSwitch?.state = Theme.settings.showHidden ? .on : .off
        if let idx = defaultViewOptions.firstIndex(of: Theme.settings.defaultView) { defaultViewPopup?.selectItem(at: idx) }
        newTabPathField?.stringValue = Theme.settings.newTabPath
        revealInNewTabPopup?.selectItem(at: Theme.settings.revealInNewTab ? 1 : 0)
        springLoadedSwitch?.state = Theme.settings.springLoadedFolders ? .on : .off
        networkPreviewsSwitch?.state = Theme.settings.networkPreviews ? .on : .off
        vimKeysSwitch?.state = Theme.settings.vimKeys ? .on : .off
        terminalAppField?.stringValue = Theme.settings.terminalApp
        if let idx = defaultConflictOptions.firstIndex(of: Theme.settings.defaultConflictChoice) { defaultConflictPopup?.selectItem(at: idx) }
        openZipsSwitch?.state = Theme.settings.openZipsInFilee ? .on : .off
        infoChecksumsSwitch?.state = Theme.settings.infoChecksums ? .on : .off
        if let idx = ChecksumAlgorithm.allCases.firstIndex(where: { $0.rawValue == Theme.settings.infoChecksumAlgorithm }) { infoChecksumPopup?.selectItem(at: idx) }
        infoChecksumPopup?.isEnabled = Theme.settings.infoChecksums
        infoPermissionsSwitch?.state = Theme.settings.infoEditPermissions ? .on : .off
        if let idx = iconSetOptions.firstIndex(of: Theme.settings.iconSet) { iconSetPopup?.selectItem(at: idx) }
        if let idx = iconWeightOptions.firstIndex(of: Theme.settings.iconWeight) { iconWeightPopup?.selectItem(at: idx) }
        duotoneSwitch?.state = Theme.settings.duotoneSymbols ? .on : .off
        menuIconsSwitch?.state = Theme.settings.menuIcons ? .on : .off
        iconWeightPopup?.isEnabled = Theme.settings.iconSet != "system"
        duotoneSwitch?.isEnabled = Theme.settings.iconSet != "system"
        deleteNowSwitch?.state = Theme.settings.deleteImmediately ? .on : .off
        shareMenuSwitch?.state = Theme.settings.shareMenu ? .on : .off
        quickActionsSwitch?.state = Theme.settings.quickActions ? .on : .off
        toolbarLabelsSwitch?.state = Theme.settings.toolbarLabels ? .on : .off
        connectServerSwitch?.state = Theme.settings.connectToServer ? .on : .off
        transferRecoverySwitch?.state = Theme.settings.transferRecovery ? .on : .off
        safeQuitSwitch?.state = Theme.settings.safeQuit ? .on : .off
        if let idx = VerifyMode.allCases.firstIndex(where: { $0.rawValue == Theme.settings.verifyCopies }) { verifyCopiesPopup?.selectItem(at: idx) }
        if let idx = ChecksumAlgorithm.allCases.firstIndex(where: { $0.rawValue == Theme.settings.verifyAlgorithm }) { verifyAlgorithmPopup?.selectItem(at: idx) }
        verifyAlgorithmPopup?.isEnabled = Theme.settings.verifyCopies != VerifyMode.off.rawValue
        clashDetailsSwitch?.state = Theme.settings.clashSheetDetails ? .on : .off
        transferQueueSwitch?.state = Theme.settings.transferQueue ? .on : .off
        transferHistorySwitch?.state = Theme.settings.transferHistory ? .on : .off
        menuBarTransfersSwitch?.state = Theme.settings.menuBarTransfers ? .on : .off
        fontNameField?.stringValue = Theme.settings.fontName
        fontSizeSlider?.doubleValue = Theme.settings.fontSize
        fontSizeValueLabel?.stringValue = "\(Int(Theme.settings.fontSize.rounded()))"
        uiFontNameField?.stringValue = Theme.settings.uiFontName
        sidebarFontSizeSlider?.doubleValue = Theme.settings.sidebarFontSize
        sidebarFontSizeValueLabel?.stringValue = "\(Int(Theme.settings.sidebarFontSize.rounded()))"
        thumbnailSizeSlider?.doubleValue = Theme.settings.thumbnailSize
        thumbnailSizeValueLabel?.stringValue = "\(Int(Theme.settings.thumbnailSize.rounded()))"
        newTodayMarkerSwitch?.state = Theme.settings.newTodayMarker ? .on : .off
        if let idx = windowCornersOptions.firstIndex(of: Theme.settings.windowCorners) { windowCornersPopup?.selectItem(at: idx) }
        cornerRadiusSlider?.doubleValue = Theme.settings.cornerRadius
        cornerRadiusValueLabel?.stringValue = "\(Int(Theme.settings.cornerRadius.rounded()))"
        if let idx = themeOptions.firstIndex(of: AppDelegate.shared.state.theme) { themePopup?.selectItem(at: idx) }
        sizeUnitPopup?.selectItem(at: Theme.settings.sizeUnitBase1000 ? 1 : 0)
        hideTabBarSwitch?.state = Theme.settings.hideSingleTabBar ? .on : .off
        activePaneEdgeSwitch?.state = Theme.settings.activePaneEdge ? .on : .off
        sizeThreeDigitsSwitch?.state = Theme.settings.sizeThreeDigits ? .on : .off
        largeTypeFilterSwitch?.state = Theme.settings.largeTypeFilter ? .on : .off
        calmMotionSwitch?.state = Theme.settings.calmMotion ? .on : .off
        emptyFolderHelpSwitch?.state = Theme.settings.emptyFolderHelp ? .on : .off
        dividerGripSwitch?.state = Theme.settings.dividerGrip ? .on : .off
        gitStatusSwitch?.state = Theme.settings.gitStatus ? .on : .off
        driveBarSwitch?.state = Theme.settings.driveBar ? .on : .off
        pathMenusSwitch?.state = Theme.settings.pathFolderMenus ? .on : .off
        locationsSwitch?.state = Theme.settings.sidebarLocations ? .on : .off
        providerIconsSwitch?.state = Theme.settings.locationProviderIcons ? .on : .off
        providerIconsSwitch?.isEnabled = Theme.settings.sidebarLocations
        recentSwitch?.state = Theme.settings.sidebarRecent ? .on : .off
        tagsSwitch?.state = Theme.settings.sidebarTags ? .on : .off
        sidebarWorkspacesSwitch?.state = Theme.settings.sidebarWorkspaces ? .on : .off
        fillWorkspacesTable()
        cloudBadgesSwitch?.state = Theme.settings.cloudBadges ? .on : .off
        comparePanesSwitch?.state = Theme.settings.comparePanes ? .on : .off
        compareSizesSwitch?.state = Theme.settings.compareSizes ? .on : .off
        compareDatesSwitch?.state = Theme.settings.compareDates ? .on : .off
        compareIgnoreCaseSwitch?.state = Theme.settings.compareIgnoreCase ? .on : .off
        compareDifferencesOnlySwitch?.state = Theme.settings.compareDifferencesOnly ? .on : .off
        cloudDownloadsSwitch?.state = Theme.settings.cloudDownloads ? .on : .off
        sizeSkipPrivateSwitch?.state = Theme.settings.sizeSkipPrivateFolders ? .on : .off
        sizeSkipFoldersField?.stringValue = Self.foldersText(Theme.settings.sizeSkipFolders)
        sizeRefreshSlider?.doubleValue = Theme.settings.sizeRefreshDelay
        sizeRefreshValueLabel?.stringValue = Self.secondsText(Theme.settings.sizeRefreshDelay)
        if let idx = searchScopeOptions.firstIndex(of: Theme.settings.searchScope) { searchScopePopup?.selectItem(at: idx) }
        searchEnginePopup?.selectItem(at: Theme.settings.searchEngine == "walk" ? 1 : 0)
        searchLimitPopup?.selectItem(at: searchLimitOptions.lastIndex { $0 <= Theme.settings.searchLimit } ?? 2)
        searchContentsSwitchToggle?.state = Theme.settings.searchContentsSwitch ? .on : .off
        selectPatternModePopup?.selectItem(at: Theme.settings.selectPatternMode == "regex" ? 1 : 0)
        groupByPopup?.selectItem(at: GroupBy.allCases.firstIndex { $0.rawValue == Theme.settings.groupBy } ?? 0)
        let sort = Theme.settings.defaultSort
        sortByPopup?.selectItem(at: BrowserWindowController.sortTitles.firstIndex { $0.0 == sort.key } ?? 0)
        sortOrderPopup?.selectItem(at: sort.ascending ? 0 : 1)
        for (c, b) in columnChecks { b.state = Theme.settings.columns.contains(c.rawValue) ? .on : .off }
        favouritesTable?.rows = Theme.settings.favourites.map { [$0.name, $0.path] }
        jumpsTable?.rows = Theme.settings.jumps.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        accessTable?.rows = FolderGrants.shared.paths.map { [$0.abbreviatingHome] }
        refreshColours()
        refreshLayout()
    }

    /// The Window pane: the active window's layout, as its menus and command bar show it.
    private func refreshLayout() {
        guard let w = AppDelegate.shared.activeWindow else { return }
        commandBarSwitch?.state = w.toolbarVisible ? .on : .off
        sidebarSwitch?.state = w.sidebarVisible ? .on : .off
        previewSwitch?.state = w.previewVisible ? .on : .off
        pathBarSwitch?.state = w.pathBarVisible ? .on : .off
        transfersSwitch?.state = w.transfersVisible ? .on : .off
        dualPaneSwitch?.state = w.dualPane ? .on : .off
        sidebarWidthSlider?.doubleValue = Double(w.sidebarWidth)
        sidebarWidthValueLabel?.stringValue = "\(Int(w.sidebarWidth))"
    }

    // MARK: Panes

    private func buildPanes() {
        panes["general"] = paneView(title: "Default File Browser", rows: [
            labeledSwitch(
                title: "Set Filee as the default file browser",
                caption: "Other apps' \"Reveal in Finder\" will open Filee instead. macOS still opens Finder "
                    + "for the Dock and for apps that open folders directly — Filee can't fully replace Finder.",
                initial: FinderIntegration.isDefaultFileViewer(),
                store: { self.defaultBrowserSwitch = $0 },
                action: #selector(toggleDefaultBrowser(_:))),
            captioned(buttonRow(titles: ["Edit settings.json…", "Show Settings Folder"],
                                actions: [#selector(editSettingsFile(_:)), #selector(revealSettingsFolder(_:))]),
                      caption: "Every control in this window writes settings.json or state.json in ~/.filee. "
                        + "Changes made in an editor apply as soon as the file is saved."),
        ])
        panes["window"] = paneView(title: "Window Layout", rows: [
            labeledSwitch(
                title: "Show the toolbar",
                caption: "The top bar of capsules: Back and Forward, the folder, views, Sort, file commands, panes "
                    + "and the filter. Right-click it to customise. Also View > Show or Hide Toolbar.",
                initial: AppDelegate.shared.state.toolbarVisible,
                store: { self.commandBarSwitch = $0 },
                action: #selector(toggleCommandBar(_:))),
            labeledSwitch(
                title: "Show toolbar labels",
                caption: "A word beside each toolbar icon (Icon and Text). Off: icons only, each with its tooltip. "
                    + "Also a right-click on the toolbar.",
                initial: Theme.settings.toolbarLabels,
                store: { self.toolbarLabelsSwitch = $0 },
                action: #selector(toggleToolbarLabels(_:))),
            labeledSwitch(
                title: "Show the sidebar",
                caption: "Favourites, Locations, recent folders, tags and the Drop Stack (Settings > Navigation). Also ⌘B.",
                initial: AppDelegate.shared.state.sidebarVisible,
                store: { self.sidebarSwitch = $0 },
                action: #selector(toggleSidebar(_:))),
            labeledSlider(
                title: "Sidebar width:",
                range: Double(BrowserWindowController.sidebarWidths.lowerBound)...Double(BrowserWindowController.sidebarWidths.upperBound),
                initial: AppDelegate.shared.state.sidebarWidth,
                store: { self.sidebarWidthSlider = $0 },
                valueLabelStore: { self.sidebarWidthValueLabel = $0 },
                action: #selector(changeSidebarWidth(_:))),
            labeledSwitch(
                title: "Show the preview pane",
                caption: "A live Quick Look of the selected file and its details, right of the panes. "
                    + "Also View > Show or Hide Preview.",
                initial: AppDelegate.shared.state.previewVisible,
                store: { self.previewSwitch = $0 },
                action: #selector(togglePreview(_:))),
            labeledSwitch(
                title: "Show the path bar",
                caption: "Back, Forward, Up, the clickable path and the item count above each pane's files. "
                    + "It still opens for ⌘L and for searches. Also View > Show or Hide Path Bar (⌥⌘P).",
                initial: AppDelegate.shared.state.pathBarVisible,
                store: { self.pathBarSwitch = $0 },
                action: #selector(togglePathBar(_:))),
            labeledSwitch(
                title: "Keep the Transfers panel open",
                caption: "The copy and move progress above the status bar, shown even when nothing runs. "
                    + "Also Window > Transfers (⌥⌘L).",
                initial: AppDelegate.shared.state.transfersVisible,
                store: { self.transfersSwitch = $0 },
                action: #selector(toggleTransfers(_:))),
            labeledSwitch(
                title: "Dual pane",
                caption: "2 panes side by side (⌘2), or 1 (⌘1). Drag the line between them to give one more room.",
                initial: AppDelegate.shared.state.dualPane,
                store: { self.dualPaneSwitch = $0 },
                action: #selector(toggleDualPane(_:))),
            captioned(buttonRow(titles: ["Make Panes Equal Width"], actions: [#selector(equalPanes(_:))]),
                      caption: "Also a double-click on the line between the panes, or View > Make Panes Equal Width. "
                        + "These apply to the front window and come back at the next launch."),
        ])
        panes["workspaces"] = paneView(title: "Workspaces", rows: [
            captioned(workspacesEditor(),
                      caption: "A workspace keeps both panes' tabs, each with its view and sort, and the window's layout: single "
                        + "or dual pane, the divider, the sidebar and the preview. + saves the front window as a new one; click a "
                        + "name to rename it; ↑ ↓ set the order; − deletes. Window > Workspaces opens them, as does the sidebar."),
            captioned(buttonRow(titles: ["Open Selected Workspace"], actions: [#selector(openSelectedWorkspace(_:))]),
                      caption: "A folder that has gone, or is on a disk that isn't connected, keeps its tab: the tab says why, "
                        + "with Try Again for when it's back."),
            labeledSwitch(
                title: "Workspaces in the sidebar",
                caption: "Each workspace under Favourites: a click opens it, a right-click updates, renames or deletes it.",
                initial: Theme.settings.sidebarWorkspaces,
                store: { self.sidebarWorkspacesSwitch = $0 },
                action: #selector(toggleSidebarWorkspaces(_:))),
        ])
        panes["access"] = paneView(title: "Folder Access", rows: [
            captioned(accessEditor(),
                      caption: "Filee never asks for Full Disk Access. macOS asks once for each protected folder (Desktop, "
                        + "Documents, Downloads, other disks) the first time a pane opens it. If you chose Don't Allow, the pane "
                        + "offers Grant Access…: pick the folder and Filee keeps it here. + adds one ahead of time; − forgets one."),
            captioned(buttonRow(titles: ["Open Privacy Settings"], actions: [#selector(openPrivacySettings(_:))]),
                      caption: "System Settings > Privacy & Security > Files & Folders: the switches macOS keeps for Filee."),
        ])
        panes["finder"] = paneView(title: "Finder", rows: [
            labeledSwitch(
                title: "Hide Finder's Desktop",
                caption: "Removes desktop icons until you turn this back on. Finder quits and reopens to apply the change.",
                initial: FinderIntegration.isDesktopHidden(),
                store: { self.hideDesktopSwitch = $0 },
                action: #selector(toggleHideDesktop(_:))),
            labeledSwitch(
                title: "Quit Finder When Filee Launches",
                caption: "Some macOS features, like Time Machine, may not work correctly while Finder isn't running.",
                initial: Theme.settings.quitFinderOnLaunch,
                store: { self.quitFinderSwitch = $0 },
                action: #selector(toggleQuitFinderOnLaunch(_:))),
        ])
        panes["colours"] = buildColoursPane()
        panes["browser"] = paneView(title: "Browser", rows: [
            labeledSwitch(
                title: "Show invisible files by default",
                caption: "New windows and tabs start with dotfiles visible. ⇧⌘. still toggles it per window.",
                initial: Theme.settings.showHidden,
                store: { self.showHiddenSwitch = $0 },
                action: #selector(toggleShowHidden(_:))),
            labeledPicker(
                title: "Default view for new tabs:",
                options: [(ViewMode.list, "List"), (.columns, "Columns"), (.thumbnails, "Thumbnails")],
                initial: Theme.settings.defaultView,
                store: { self.defaultViewPopup = $0 },
                action: #selector(changeDefaultView(_:))),
            labeledTextField(
                title: "New tabs open in:",
                initial: Theme.settings.newTabPath,
                store: { self.newTabPathField = $0 },
                action: #selector(changeNewTabPath(_:)), choose: .folder),
            labeledPicker(
                title: "Reveal in Filee:",
                options: [(false, "Use active pane"), (true, "Open in a new tab")],
                initial: Theme.settings.revealInNewTab,
                store: { self.revealInNewTabPopup = $0 },
                action: #selector(changeRevealInNewTab(_:))),
            labeledSwitch(
                title: "Spring-loaded folders",
                caption: "Drag a file over a folder and hold: it opens. Follows System Settings > Accessibility > "
                    + "Pointer Control's own spring-loading delay — Filee has no delay of its own to set.",
                initial: Theme.settings.springLoadedFolders,
                store: { self.springLoadedSwitch = $0 },
                action: #selector(toggleSpringLoadedFolders(_:))),
            labeledSwitch(
                title: "Previews on network drives",
                caption: "Thumbnails and the side preview for files on a server or NAS. Off: a large image can't hold up a slow "
                    + "drive, and the preview has a button to show 1 file.",
                initial: Theme.settings.networkPreviews,
                store: { self.networkPreviewsSwitch = $0 },
                action: #selector(toggleNetworkPreviews(_:))),
            labeledPicker(
                title: "Select by Pattern starts with:",
                options: [("wildcard", "Wildcards (*.pdf)"), ("regex", "Regular expression")],
                initial: Theme.settings.selectPatternMode,
                store: { self.selectPatternModePopup = $0 },
                action: #selector(changeSelectPatternMode(_:))),
            captioned(labeledPicker(
                title: "Group lists by:",
                options: GroupBy.allCases.map { ($0.rawValue, $0.title) },
                initial: Theme.settings.groupBy,
                store: { self.groupByPopup = $0 },
                action: #selector(changeGroupBy(_:))),
                      caption: "For folders without their own. View > Group By, or Sort ▾ > Group By, sets a folder's "
                        + "own, kept like its sort. A click on a group's header folds it."),
            captioned(sortByRow(),
                      caption: "For folders without their own. A click on a column header, or View > Sort By, gives a "
                        + "folder its own sort, kept for that folder; Sort By > Reset to Default Sort forgets it. "
                        + "Downloads opens newest first (settings.json folderSorts)."),
            columnsRow(),
        ])
        panes["sidebar"] = paneView(title: "Sidebar", rows: [
            captioned(favouritesEditor(),
                      caption: "Double-click a name or path to change it. The sidebar shows them as a tree by path. "
                        + "Also the + in the sidebar's Favourites heading, or ⇧⌘F."),
            captioned(jumpsEditor(),
                      caption: "⌘J, then the letter, goes to the folder."),
            captioned(buttonRow(titles: ["Clear Recent Folders", "Clear Drop Stack"],
                                actions: [#selector(clearRecent(_:)), #selector(clearDropStack(_:))]),
                      caption: "Volume icons (volumeIcons) are set in settings.json: Edit settings.json… in General."),
        ])
        panes["features"] = paneView(title: "Features", rows: [
            labeledSwitch(
                title: "Vim keys",
                caption: "hjkl move and select in the file list, alongside the arrow keys.",
                initial: Theme.settings.vimKeys,
                store: { self.vimKeysSwitch = $0 },
                action: #selector(toggleVimKeys(_:))),
            labeledTextField(
                title: "Terminal app:",
                initial: Theme.settings.terminalApp,
                store: { self.terminalAppField = $0 },
                action: #selector(changeTerminalApp(_:)), choose: .app),
            // On its own row: all 3 side by side are wider than the pane at the window's minimum.
            buttonRow(titles: ["Keyboard Shortcuts…"], actions: [#selector(openKeyboardShortcuts(_:))]),
            buttonRow(titles: ["Edit keybindings.json…", "Edit actions.json…"],
                      actions: [#selector(editKeybindings(_:)), #selector(editActions(_:))]),
            labeledPicker(
                title: "Default conflict policy:",
                options: [(nil, "Always Ask"), (.keepBoth, "Keep Both"), (.replace, "Replace"), (.skip, "Skip"),
                          (.keepNewer, "Keep Newer (folders: Merge)")] as [(ConflictChoice?, String)],
                initial: Theme.settings.defaultConflictChoice,
                store: { self.defaultConflictPopup = $0 },
                action: #selector(changeDefaultConflictChoice(_:))),
            labeledSwitch(
                title: "Show both items when names clash",
                caption: "The question about a name already there shows the one being copied and the one there side by "
                    + "side: preview, kind, date, size, and which is newer. Off: a short question with the same answers.",
                initial: Theme.settings.clashSheetDetails,
                store: { self.clashDetailsSwitch = $0 },
                action: #selector(toggleClashDetails(_:))),
            labeledSwitch(
                title: "Size Browser: skip private folders",
                caption: "Sizing a folder leaves out the ones macOS asks about (Desktop, Documents, Downloads, "
                    + "iCloud Drive, Mail, other apps' data), so it never asks. Open a skipped folder to size it.",
                initial: Theme.settings.sizeSkipPrivateFolders,
                store: { self.sizeSkipPrivateSwitch = $0 },
                action: #selector(toggleSizeSkipPrivate(_:))),
            labeledTextField(
                title: "Size Browser also skips:",
                initial: Self.foldersText(Theme.settings.sizeSkipFolders),
                store: { self.sizeSkipFoldersField = $0 },
                action: #selector(changeSizeSkipFolders(_:)), choose: .addFolder),
            labeledSlider(
                title: "Size Browser refresh after (s):",
                range: 0.2...10,
                initial: Theme.settings.sizeRefreshDelay,
                store: { self.sizeRefreshSlider = $0 },
                valueLabelStore: { self.sizeRefreshValueLabel = $0 },
                action: #selector(changeSizeRefreshDelay(_:))),
            labeledSwitch(
                title: "Open zips in Filee",
                caption: "A double-click extracts the zip next to it. Off: it opens in Archive Utility. Zips with "
                    + "unsafe paths, links or bomb sizes are always refused; zips with a password go to Archive Utility.",
                initial: Theme.settings.openZipsInFilee,
                store: { self.openZipsSwitch = $0 },
                action: #selector(toggleOpenZipsInFilee(_:))),
            labeledSwitch(
                title: "Get Info: checksums",
                caption: "A Checksum row for a file: Calculate works out its digest (only when clicked), with Copy and a "
                    + "check against a checksum on the clipboard. A file that changes while it's read gives no digest.",
                initial: Theme.settings.infoChecksums,
                store: { self.infoChecksumsSwitch = $0 },
                action: #selector(toggleInfoChecksums(_:))),
            labeledPicker(
                title: "Checksum to work out:",
                options: ChecksumAlgorithm.allCases.map { ($0.rawValue, $0.title) },
                initial: Theme.settings.infoChecksumAlgorithm,
                store: { self.infoChecksumPopup = $0 },
                action: #selector(changeInfoChecksumAlgorithm(_:))),
            labeledSwitch(
                title: "Get Info: change permissions",
                caption: "Owner, Group and Everyone can be set to Read & Write, Read only, Write only or No access with a "
                    + "click, and a file made executable. That 1 item only, never what's inside a folder. Undo puts it back.",
                initial: Theme.settings.infoEditPermissions,
                store: { self.infoPermissionsSwitch = $0 },
                action: #selector(toggleInfoEditPermissions(_:))),
        ])
        panes["actions"] = paneView(title: "File Actions", rows: [
            labeledSwitch(
                title: "Delete Immediately",
                caption: "File > Delete Immediately (⌥⌘⌫) and the right-click menu delete for good, skipping the Trash. "
                    + "Filee always asks first, and Cancel is the default button. Move to Trash stays the normal way.",
                initial: Theme.settings.deleteImmediately,
                store: { self.deleteNowSwitch = $0 },
                action: #selector(toggleDeleteImmediately(_:))),
            labeledSwitch(
                title: "Share menu",
                caption: "Share in the right-click menu and the File menu: AirDrop, Mail, Messages, Notes and more.",
                initial: Theme.settings.shareMenu,
                store: { self.shareMenuSwitch = $0 },
                action: #selector(toggleShareMenu(_:))),
            labeledSwitch(
                title: "Quick Actions",
                caption: "Quick Actions in the right-click menu, each only for the files it works on: Shrink PDF and "
                    + "Combine into One PDF for PDFs; Convert to JPEG, Resize Images, Remove Photo Location and Create PDF "
                    + "for images; Make Video Smaller (HEVC, in the transfer queue) for videos. Each makes a new file next "
                    + "to the original, which is never changed.",
                initial: Theme.settings.quickActions,
                store: { self.quickActionsSwitch = $0 },
                action: #selector(toggleQuickActions(_:))),
            labeledSwitch(
                title: "Connect to Server",
                caption: "Go > Connect to Server… (⌘K) mounts SMB, AFP, NFS and FTP shares through macOS, which asks "
                    + "for the name and password. The share then shows in Volumes. SFTP comes later.",
                initial: Theme.settings.connectToServer,
                store: { self.connectServerSwitch = $0 },
                action: #selector(toggleConnectToServer(_:))),
            labeledSwitch(
                title: "Recover copies after a crash",
                caption: "Each copy and move keeps a small record while it runs. If Filee or the Mac stops part way, "
                    + "the next launch shows what stopped, with Remove Partial Copy and Resume. Never on another disk "
                    + "mounted at the same path.",
                initial: Theme.settings.transferRecovery,
                store: { self.transferRecoverySwitch = $0 },
                action: #selector(toggleTransferRecovery(_:))),
            labeledSwitch(
                title: "Ask before quitting or ejecting during copies",
                caption: "Quit, or an eject of a disk a copy or move uses, asks first: Wait, Then Quit, or Cancel Copies, "
                    + "which stops them cleanly. A disk ejected outside Filee stops its copies at once. Off: Filee quits "
                    + "straight away and ejecting cancels the copies.",
                initial: Theme.settings.safeQuit,
                store: { self.safeQuitSwitch = $0 },
                action: #selector(toggleSafeQuit(_:))),
            captioned(labeledPicker(
                title: "Verify copies:",
                options: VerifyMode.allCases.map { ($0.rawValue, $0.title) },
                initial: Theme.settings.verifyCopies,
                store: { self.verifyCopiesPopup = $0 },
                action: #selector(changeVerifyCopies(_:))),
                caption: "Checks each copy against its original, byte for byte, before Filee counts it done. Moves and "
                    + "replaces: before a move to another disk deletes the original, and before a Replace moves the old "
                    + "item to the Trash. A copy that doesn't match is removed and the original kept. Reads everything "
                    + "twice more, so large copies take longer."),
            labeledPicker(
                title: "Verify with:",
                options: ChecksumAlgorithm.allCases.map { ($0.rawValue, $0.title) },
                initial: Theme.settings.verifyAlgorithm,
                store: { self.verifyAlgorithmPopup = $0 },
                action: #selector(changeVerifyAlgorithm(_:))),
            labeledSwitch(
                title: "Queue copies: 1 per disk at a time",
                caption: "A copy or move to a disk another copy is using waits its turn, in order, instead of both "
                    + "running at half speed. Each row has Pause, Resume and Move Up; right-click for more. Moves within "
                    + "1 disk never wait. Off: every copy starts at once.",
                initial: Theme.settings.transferQueue,
                store: { self.transferQueueSwitch = $0 },
                action: #selector(toggleTransferQueue(_:))),
            labeledSwitch(
                title: "Keep a history of transfers",
                caption: "Window > Transfer History lists the last 100 copies and moves, with what failed and why, and "
                    + "Retry for the items that weren't done.",
                initial: Theme.settings.transferHistory,
                store: { self.transferHistorySwitch = $0 },
                action: #selector(toggleTransferHistory(_:))),
            labeledSwitch(
                title: "Show transfers in the menu bar",
                caption: "While copies and moves run, an icon in the menu bar fills with their progress, even with Filee "
                    + "hidden. Its menu has Pause, Cancel and Show in Filee. It goes when they're done.",
                initial: Theme.settings.menuBarTransfers,
                store: { self.menuBarTransfersSwitch = $0 },
                action: #selector(toggleMenuBarTransfers(_:))),
        ])
        panes["search"] = paneView(title: "Search", rows: [
            labeledPicker(
                title: "Search without in: looks in:",
                options: [("mac", "The whole Mac (local disks)"), ("home", "My home folder"), ("folder", "The folder I search from")],
                initial: Theme.settings.searchScope,
                store: { self.searchScopePopup = $0 },
                action: #selector(changeSearchScope(_:))),
            labeledPicker(
                title: "Find files with:",
                options: [("spotlight", "Spotlight (fast)"), ("walk", "Without Spotlight (slower, finds what it skips)")],
                initial: Theme.settings.searchEngine,
                store: { self.searchEnginePopup = $0 },
                action: #selector(changeSearchEngine(_:))),
            labeledPicker(
                title: "Show at most:",
                options: searchLimitOptions.map { ($0, "\($0.formatted()) results") },
                initial: searchLimitOptions.contains(Theme.settings.searchLimit) ? Theme.settings.searchLimit : 5000,
                store: { self.searchLimitPopup = $0 },
                action: #selector(changeSearchLimit(_:))),
            labeledSwitch(
                title: "Names / Contents switch",
                caption: "A switch beside the search box: Contents looks for the words inside files, as typing "
                    + "text:word does. It uses Spotlight's index, so network shares and temporary folders find nothing.",
                initial: Theme.settings.searchContentsSwitch,
                store: { self.searchContentsSwitchToggle = $0 },
                action: #selector(toggleSearchContentsSwitch(_:))),
            captionRow("Type in the search box (⌥⌘S, or Search in the command bar): words match names, and filters narrow "
                + "the results: ext:pdf, type:folder, in:~/Projects, size:>10mb, modified:<7d, text:word (inside files, "
                + "Spotlight only), path:part, re:regex. Without Spotlight needs a folder: the whole Mac always uses it. "
                + "Temporary folders and network shares are always searched without it."),
        ])
        panes["panes"] = paneView(title: "Panes", rows: [
            labeledSwitch(
                title: "Accent edge on the active pane",
                caption: "A 3 px edge in the accent colour on the left of the pane you're in, with 2 panes. "
                    + "It turns grey while another window or app has the keys.",
                initial: Theme.settings.activePaneEdge,
                store: { self.activePaneEdgeSwitch = $0 },
                action: #selector(toggleActivePaneEdge(_:))),
            labeledSwitch(
                title: "Sizes: always 3 digits",
                caption: "8.40 MB, 84.0 KB, 625 KB, everywhere a size shows. In the list the unit has its own grey column, "
                    + "so the Size column lines up. Off: 8.4 MB, 84 KB.",
                initial: Theme.settings.sizeThreeDigits,
                store: { self.sizeThreeDigitsSwitch = $0 },
                action: #selector(toggleSizeThreeDigits(_:))),
            labeledSwitch(
                title: "Bigger type-filter buttons",
                caption: "The buttons right of the tabs grow to 28 px and show a highlight under the pointer.",
                initial: Theme.settings.largeTypeFilter,
                store: { self.largeTypeFilterSwitch = $0 },
                action: #selector(toggleLargeTypeFilter(_:))),
            labeledSwitch(
                title: "Motion (follows Reduce Motion)",
                caption: "Small and quick (150 ms), no bounce: a dragged row lifts, the folder a drag will open pulses, "
                    + "a row fills as it copies. Always off while Accessibility > Display > Reduce motion is on.",
                initial: Theme.settings.calmMotion,
                store: { self.calmMotionSwitch = $0 },
                action: #selector(toggleCalmMotion(_:))),
            labeledSwitch(
                title: "Paste and New Folder in empty folders",
                caption: "An empty folder says where to drop files, with a New Folder button and, while the clipboard "
                    + "holds files, Paste 3 Items (Move 3 Items Here after a cut). Off: \u{201C}Empty folder\u{201D} and New Folder.",
                initial: Theme.settings.emptyFolderHelp,
                store: { self.emptyFolderHelpSwitch = $0 },
                action: #selector(toggleEmptyFolderHelp(_:))),
            labeledSwitch(
                title: "Grip on the pane divider",
                caption: "3 dots in the middle of the line between the 2 panes show it can be dragged. "
                    + "The pointer turns to \u{2194} over the line; a double-click splits the panes 50/50.",
                initial: Theme.settings.dividerGrip,
                store: { self.dividerGripSwitch = $0 },
                action: #selector(toggleDividerGrip(_:))),
            labeledSwitch(
                title: "Show Git status",
                caption: "Inside a Git repository: the branch at the end of the path bar, and a small tag on changed files "
                    + "(M changed, A added, U new). Filee only reads; it never changes the repository.",
                initial: Theme.settings.gitStatus,
                store: { self.gitStatusSwitch = $0 },
                action: #selector(toggleGitStatus(_:))),
        ])
        panes["navigation"] = paneView(title: "Navigation", rows: [
            labeledSwitch(
                title: "Drive bar above the tabs",
                caption: "Every mounted drive as a button above each pane's tabs. A click goes back to the last folder you "
                    + "had open on that drive, a second click to its top. Drop files on a drive to copy them onto it; ⏏ ejects.",
                initial: Theme.settings.driveBar,
                store: { self.driveBarSwitch = $0 },
                action: #selector(toggleDriveBar(_:))),
            labeledSwitch(
                title: "Folder menus in the path bar",
                caption: "A click on the › after a folder in the path lists the folders inside it (▾), the one you're in "
                    + "checked. The › after the current folder lists its own folders.",
                initial: Theme.settings.pathFolderMenus,
                store: { self.pathMenusSwitch = $0 },
                action: #selector(togglePathFolderMenus(_:))),
            labeledSwitch(
                title: "Locations in the sidebar",
                caption: "Cloud folders (iCloud Drive, Dropbox, Google Drive, OneDrive…), then the disks, then the Trash, "
                    + "in place of Volumes. Off: the disks only, under Volumes.",
                initial: Theme.settings.sidebarLocations,
                store: { self.locationsSwitch = $0 },
                action: #selector(toggleSidebarLocations(_:))),
            labeledSwitch(
                title: "Provider icons in Locations",
                caption: "Each cloud folder with the icon macOS gives it. Off: 1 cloud in the accent colour for every provider.",
                initial: Theme.settings.locationProviderIcons,
                store: { self.providerIconsSwitch = $0 },
                action: #selector(toggleProviderIcons(_:))),
            labeledSwitch(
                title: "Recent folders in the sidebar",
                caption: "The last 10 folders either pane showed. Go > Recent Folders lists them too, with this off.",
                initial: Theme.settings.sidebarRecent,
                store: { self.recentSwitch = $0 },
                action: #selector(toggleSidebarRecent(_:))),
            labeledSwitch(
                title: "Tags in the sidebar",
                caption: "Finder's 7 tag colours. A click lists every file with that tag, found with Spotlight.",
                initial: Theme.settings.sidebarTags,
                store: { self.tagsSwitch = $0 },
                action: #selector(toggleSidebarTags(_:))),
        ])
        // Compare Panes (SPEC 3.8, roadmap item 8): metadata only.
        panes["compare"] = paneView(title: "Compare", rows: [
            labeledSwitch(
                title: "Compare Panes",
                caption: "View > Compare Panes, the Compare button in the top bar's Panes capsule and the right-click menu's Compare: each item is marked only here, newer, older or different next to the other pane's folder. Names, sizes and dates only: nothing is read inside a file, nothing is copied.",
                initial: Theme.settings.comparePanes,
                store: { self.comparePanesSwitch = $0 },
                action: #selector(toggleCompareSetting(_:))),
            labeledSwitch(
                title: "Compare sizes",
                caption: "Files of the same name and date but not the same size are marked different (\u{2260}).",
                initial: Theme.settings.compareSizes,
                store: { self.compareSizesSwitch = $0 },
                action: #selector(toggleCompareSetting(_:))),
            labeledSwitch(
                title: "Compare dates",
                caption: "A file changed more than 2 seconds apart from the other pane's copy is marked newer (\u{2191}) or older (\u{2193}); 2 seconds, as FAT disks and network shares round times. Folders are compared by name only: their contents aren't compared.",
                initial: Theme.settings.compareDates,
                store: { self.compareDatesSwitch = $0 },
                action: #selector(toggleCompareSetting(_:))),
            labeledSwitch(
                title: "Ignore case in names",
                caption: "Report.pdf and report.pdf are the same item, as on Mac disks. Off: for case-sensitive disks, where they are 2 items.",
                initial: Theme.settings.compareIgnoreCase,
                store: { self.compareIgnoreCaseSwitch = $0 },
                action: #selector(toggleCompareSetting(_:))),
            labeledSwitch(
                title: "Start with Differences Only",
                caption: "Compare Panes hides files with matching details, and folders both panes have, from the start. The checkbox in the compare bar turns it on and off while comparing.",
                initial: Theme.settings.compareDifferencesOnly,
                store: { self.compareDifferencesOnlySwitch = $0 },
                action: #selector(toggleCompareSetting(_:))),
        ])
        // Cloud status (SPEC 3): iCloud Drive and every File Provider cloud, through the same public macOS keys.
        panes["cloud"] = paneView(title: "Cloud", rows: [
            labeledSwitch(
                title: "Cloud status badges",
                caption: "In iCloud Drive, Dropbox, Google Drive, OneDrive and other cloud folders, an icon after the name "
                    + "says the file is in the cloud only, downloading, uploading, in conflict, failing to sync or shared. "
                    + "Files that are on this Mac and synced show none. Only the rows on screen are checked.",
                initial: Theme.settings.cloudBadges,
                store: { self.cloudBadgesSwitch = $0 },
                action: #selector(toggleCloudBadges(_:))),
            labeledSwitch(
                title: "Download Now and Remove Download",
                caption: "In the right-click menu, the File menu and the top bar (right-click it > Customize Toolbar to add "
                    + "the Cloud buttons). Remove Download frees the space a downloaded file takes; the file stays in the "
                    + "cloud, and a file with changes still to upload keeps its copy. Nothing is ever deleted.",
                initial: Theme.settings.cloudDownloads,
                store: { self.cloudDownloadsSwitch = $0 },
                action: #selector(toggleCloudDownloads(_:))),
        ])
        // Icons: their own pane, so Appearance still fits a small screen (the panes don't scroll).
        panes["icons"] = paneView(title: "Icons", rows: [
            labeledPicker(
                title: "Icons:",
                options: [("phosphor", "Phosphor (Filee's own)"), ("system", "SF Symbols (Apple's)")],
                initial: Theme.settings.iconSet,
                store: { self.iconSetPopup = $0 },
                action: #selector(changeIconSet(_:))),
            labeledPicker(
                title: "Icon weight:",
                options: [("auto", "Bold when small, Regular when large"), ("regular", "Regular"), ("bold", "Bold")],
                initial: Theme.settings.iconWeight,
                store: { self.iconWeightPopup = $0 },
                action: #selector(changeIconWeight(_:))),
            labeledSwitch(
                title: "Duotone accents on Filee symbols",
                caption: "Filee's own features (Copy to Other, Size Browser, the drop stack, Location colours) get a soft "
                    + "fill in the accent colour; folders and drives in the sidebar a soft fill in their own colour.",
                initial: Theme.settings.duotoneSymbols,
                store: { self.duotoneSwitch = $0 },
                action: #selector(toggleDuotoneSymbols(_:))),
            labeledSwitch(
                title: "Icons in right-click menus",
                caption: "An icon beside each item of the menus on files, folders, the empty area, the sidebar, tabs "
                    + "and drives. The menu bar stays text only.",
                initial: Theme.settings.menuIcons,
                store: { self.menuIconsSwitch = $0 },
                action: #selector(toggleMenuIcons(_:))),
        ])
        panes["appearance"] = paneView(title: "Appearance", rows: [
            labeledTextField(
                title: "File list font:",
                initial: Theme.settings.fontName,
                store: { self.fontNameField = $0 },
                action: #selector(changeFontName(_:)), choose: .font),
            labeledSlider(
                title: "File list font size:",
                range: 9...28,
                initial: Theme.settings.fontSize,
                store: { self.fontSizeSlider = $0 },
                valueLabelStore: { self.fontSizeValueLabel = $0 },
                action: #selector(changeFontSize(_:))),
            labeledTextField(
                title: "Interface font:",
                initial: Theme.settings.uiFontName,
                store: { self.uiFontNameField = $0 },
                action: #selector(changeUIFontName(_:)), choose: .font),
            labeledSlider(
                title: "Sidebar font size:",
                range: 10...24,
                initial: Theme.settings.sidebarFontSize,
                store: { self.sidebarFontSizeSlider = $0 },
                valueLabelStore: { self.sidebarFontSizeValueLabel = $0 },
                action: #selector(changeSidebarFontSize(_:))),
            labeledSlider(
                title: "Thumbnail size:",
                range: 64...384,
                initial: Theme.settings.thumbnailSize,
                store: { self.thumbnailSizeSlider = $0 },
                valueLabelStore: { self.thumbnailSizeValueLabel = $0 },
                action: #selector(changeThumbnailSize(_:))),
            labeledSwitch(
                title: "New today marker",
                caption: "Items created today get a small dot in the list, until local midnight.",
                initial: Theme.settings.newTodayMarker,
                store: { self.newTodayMarkerSwitch = $0 },
                action: #selector(toggleNewTodayMarker(_:))),
            windowCornersRow(),
            labeledSlider(
                title: "Corner radius:",
                range: 0...10,
                initial: Theme.settings.cornerRadius,
                store: { self.cornerRadiusSlider = $0 },
                valueLabelStore: { self.cornerRadiusValueLabel = $0 },
                action: #selector(changeCornerRadius(_:))),
            labeledPicker(
                title: "Theme:",
                options: [("system", "System"), ("light", "Light"), ("dark", "Dark")],
                initial: AppDelegate.shared.state.theme,
                store: { self.themePopup = $0 },
                action: #selector(changeTheme(_:))),
            captioned(buttonRow(titles: ["Accent Colour…"], actions: [#selector(openAppearanceSettings(_:))]),
                      caption: "The active pane's bar, its selection and the current folder take the macOS accent colour "
                        + "(System Settings > Appearance). A new accent applies at once."),
            labeledPicker(
                title: "File size unit:",
                options: [(false, "Base 2 (1 GB = 1024 MB)"), (true, "Base 10 (1 GB = 1000 MB)")],
                initial: Theme.settings.sizeUnitBase1000,
                store: { self.sizeUnitPopup = $0 },
                action: #selector(changeSizeUnit(_:))),
            labeledSwitch(
                title: "Hide tab bar when there's a single tab",
                caption: "Hides the tab title, not the row itself: the type-filter buttons, when shown, "
                    + "keep their place there. The bar reappears as soon as a pane has 2 or more tabs.",
                initial: Theme.settings.hideSingleTabBar,
                store: { self.hideTabBarSwitch = $0 },
                action: #selector(toggleHideSingleTabBar(_:))),
        ])
    }

    private func paneView(title: String, rows: [NSView]) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = Theme.system(.title, weight: .bold)
        let stack = NSStackView(views: [heading] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.l
        stack.edgeInsets = NSEdgeInsets(top: Theme.Space.xl, left: Theme.Space.xl, bottom: Theme.Space.xl, right: Theme.Space.xl)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // Lists (Favourites, Jumps, Location colours) stretch with the window; the rest keeps its width.
        for row in rows where row.identifier == Self.stretches {
            row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        }
        // The pane scrolls when the window is shorter than its content: nothing is ever cut off.
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.paneMinWidth, height: 300))
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            {
                // Just below required: a legacy (always shown) scroller narrows the clip view by 15 points.
                let c = doc.widthAnchor.constraint(equalTo: clip.widthAnchor)
                c.priority = .init(999)
                return c
            }(),
        ])
        let container = SettingsPane(stack: stack, scroll: scroll)
        container.frame = scroll.frame
        container.addSubview(scroll)
        return container
    }

    /// The identifier of a pane row that stretches to the window's width.
    static let stretches = NSUserInterfaceItemIdentifier("settings.stretches")

    private func placeholderPane() -> NSView {
        let label = NSTextField(labelWithString: "Nothing here yet.")
        label.textColor = Theme.muted
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    /// 1 switch + title + wrapping caption, stacked. `store` captures the switch so the
    /// controller can read/set its state later (refresh on show, revert on cancel).
    private func labeledSwitch(title: String, caption: String, initial: Bool,
                                store: (NSSwitch) -> Void, action: Selector) -> NSView {
        let toggle = NSSwitch()
        toggle.setAccessibilityLabel(title)
        toggle.setAccessibilityHelp(caption)
        toggle.state = initial ? .on : .off
        toggle.target = self
        toggle.action = action
        store(toggle)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [toggle, titleLabel])
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        let captionLabel = NSTextField(wrappingLabelWithString: caption)
        captionLabel.textColor = Theme.muted
        captionLabel.font = Theme.system(.caption)
        captionLabel.preferredMaxLayoutWidth = 408
        let column = NSStackView(views: [row, captionLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Theme.Space.xs
        return column
    }

    /// 1 labeled popup, title + choices, stacked like labeledSwitch.
    /// Window corners: Rounded or Square. On a macOS the square-corner override isn't tested on (or can't work on),
    /// Square is greyed and a line under the menu says why; the setting itself is kept for a Mac where it works.
    private func windowCornersRow() -> NSView {
        let row = labeledPicker(
            title: "Window corners:",
            options: [("rounded", "Rounded"), ("square", "Square")],
            initial: Theme.settings.windowCorners,
            store: { self.windowCornersPopup = $0 },
            action: #selector(changeWindowCorners(_:)))
        guard let note = WindowCorners.unavailableNote, let popup = windowCornersPopup else { return row }
        popup.autoenablesItems = false
        popup.item(at: 1)?.isEnabled = false
        popup.item(at: 1)?.toolTip = note
        popup.toolTip = note
        let caption = NSTextField(wrappingLabelWithString: note)
        caption.font = Theme.system(.caption)
        caption.textColor = Theme.muted
        caption.preferredMaxLayoutWidth = 360
        windowCornersNote = caption
        let stack = NSStackView(views: [row, caption])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.xs
        return stack
    }

    private func labeledPicker<T: Hashable>(title: String, options: [(T, String)], initial: T,
                                             store: (NSPopUpButton) -> Void, action: Selector) -> NSView {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (_, label) in options { popup.addItem(withTitle: label) }
        if let idx = options.firstIndex(where: { $0.0 == initial }) { popup.selectItem(at: idx) }
        popup.target = self
        popup.action = action
        store(popup)
        popup.setAccessibilityLabel(title.withoutColon)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [titleLabel, popup])
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        return row
    }

    /// 1 labeled slider with a numeric value label, title above. Commits (and fires `action`) only
    /// on mouse-up, not on every drag tick — each commit writes settings.json and refreshes every
    /// open window, so a continuous slider would do that dozens of times per drag.
    private func labeledSlider(title: String, range: ClosedRange<Double>, initial: Double,
                                store: (NSSlider) -> Void, valueLabelStore: (NSTextField) -> Void,
                                action: Selector) -> NSView {
        let slider = NSSlider(value: initial, minValue: range.lowerBound, maxValue: range.upperBound, target: self, action: action)
        slider.isContinuous = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        store(slider)
        slider.setAccessibilityLabel(title.withoutColon)
        let valueLabel = NSTextField(labelWithString: "\(Int(initial.rounded()))")
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true
        valueLabelStore(valueLabel)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [titleLabel, slider, valueLabel])
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        return row
    }

    /// 1 labeled text field, title + field, stacked like labeledPicker.
    /// What a field's Choose… button picks, so a path, an app or a font is never typed by hand.
    /// `addFolder`: the chosen folder joins the list in the field ("; " between folders).
    enum Choose { case folder, addFolder, app, font }

    private func labeledTextField(title: String, initial: String,
                                   store: (NSTextField) -> Void, action: Selector, choose: Choose? = nil) -> NSView {
        let field = NSTextField(string: initial)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 180).isActive = true
        field.target = self
        field.action = action
        store(field)
        field.setAccessibilityLabel(title.withoutColon)
        let titleLabel = NSTextField(labelWithString: title)
        var views: [NSView] = [titleLabel, field]
        if let choose {
            let b = ClosureButton(symbol: "ellipsis", tip: "Choose…") { [weak self, weak field] in
                guard let self, let field else { return }
                self.choose(choose, for: field)
            }
            b.title = "Choose…"
            b.setAccessibilityLabel("Choose " + title.withoutColon)
            b.imagePosition = .noImage
            b.isBordered = true
            b.bezelStyle = .rounded
            views.append(b)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        return row
    }

    /// A row of plain push buttons, equally spaced — for actions with no value to show (open a file).
    private func buttonRow(titles: [String], actions: [Selector]) -> NSView {
        let buttons = zip(titles, actions).map { title, action -> NSButton in
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            return button
        }
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        return row
    }

    /// A control row with a small grey caption under it, like labeledSwitch's.
    private func captioned(_ view: NSView, caption: String) -> NSView {
        let captionLabel = NSTextField(wrappingLabelWithString: caption)
        captionLabel.textColor = Theme.muted
        captionLabel.font = Theme.system(.caption)
        captionLabel.preferredMaxLayoutWidth = 408
        let column = NSStackView(views: [view, captionLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Theme.Space.xs
        if view.identifier == Self.stretches {
            // A list keeps stretching inside its caption's column.
            column.identifier = Self.stretches
            view.trailingAnchor.constraint(equalTo: column.trailingAnchor).isActive = true
        }
        return column
    }

    /// The list view's columns (settings.json `columns`), as checkboxes: the same list the header's
    /// right-click menu shows. Name always shows.
    private func columnsRow() -> NSView {
        let title = NSTextField(labelWithString: "List columns:")
        let grid = NSGridView(numberOfColumns: 4, rows: 0)
        grid.rowSpacing = 6
        grid.columnSpacing = 14
        var row: [NSView] = []
        for c in ListColumn.allCases where c != .name {
            let b = NSButton(checkboxWithTitle: c.title, target: self, action: #selector(toggleListColumn(_:)))
            b.identifier = NSUserInterfaceItemIdentifier("column." + c.rawValue)
            b.state = Theme.settings.columns.contains(c.rawValue) ? .on : .off
            columnChecks[c] = b
            row.append(b)
            if row.count == 4 { grid.addRow(with: row); row = [] }
        }
        if !row.isEmpty { grid.addRow(with: row + Array(repeating: NSGridCell.emptyContentView, count: 4 - row.count)) }
        return captioned(
            {
                let v = NSStackView(views: [title, grid])
                v.orientation = .vertical
                v.alignment = .leading
                v.spacing = Theme.Space.s
                return v
            }(),
            caption: "Name always shows. Also a right-click on the list's column headers.")
    }

    private func favouritesEditor() -> NSView {
        let t = SettingsListTable(title: "Favourites", columns: [("Name", 130), ("Folder", 260)], reorderable: true)
        t.rows = Theme.settings.favourites.map { [$0.name, $0.path] }
        t.onAdd = { [weak self] in self?.chooseFolder { url in
            let path = url.path.abbreviatingHome
            AppDelegate.shared.updateSettings { s in
                guard !s.favourites.contains(where: { $0.path.expandingHome == url.path }) else { return }
                s.favourites.append(.init(url.lastPathComponent, path))
            }
            self?.refresh()
        } }
        t.onChange = { [weak self] rows in
            AppDelegate.shared.updateSettings { s in
                s.favourites = rows.filter { !$0[1].isEmpty }.map { .init($0[0].isEmpty ? ($0[1] as NSString).lastPathComponent : $0[0], $0[1]) }
            }
            self?.refresh()
        }
        favouritesTable = t
        t.identifier = Self.stretches
        return t
    }

    private func jumpsEditor() -> NSView {
        let t = SettingsListTable(title: "Jumps", columns: [("Letter", 60), ("Folder", 330)], reorderable: false)
        t.rows = Theme.settings.jumps.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        t.onAdd = { [weak self] in self?.chooseFolder { url in
            AppDelegate.shared.updateSettings { s in
                let free = "abcdefghijklmnopqrstuvwxyz".map(String.init).first { s.jumps[$0] == nil } ?? "z"
                s.jumps[free] = url.path.abbreviatingHome
            }
            self?.refresh()
        } }
        t.onChange = { [weak self] rows in
            var jumps: [String: String] = [:]
            for r in rows {
                // 1 letter or digit, lower case: what ⌘J then a key can reach.
                let key = r[0].trimmingCharacters(in: .whitespaces).lowercased()
                guard key.count == 1, key.first?.isLetter == true || key.first?.isNumber == true,
                      !r[1].isEmpty, jumps[key] == nil else {
                    // A bad or duplicate letter would drop a jump: keep the saved ones and show them again.
                    NSSound.beep()
                    self?.refresh()
                    return
                }
                jumps[key] = r[1]
            }
            AppDelegate.shared.updateSettings { $0.jumps = jumps }
            self?.refresh()
        }
        t.identifier = Self.stretches
        jumpsTable = t
        return t
    }

    /// Folder Access: the folders granted with Grant Access… (FolderGrants), 1 per row, not edited in place.
    private func accessEditor() -> NSView {
        let t = SettingsListTable(title: "Folders Filee may open", columns: [("Folder", 400)], reorderable: false, editable: false)
        t.rows = FolderGrants.shared.paths.map { [$0.abbreviatingHome] }
        t.onAdd = { [weak self] in self?.chooseFolder { url in
            FolderGrants.shared.add(url)
            self?.refresh()
            AppDelegate.shared.windows.forEach { $0.folderAccessChanged() }
        } }
        t.onChange = { [weak self] rows in
            let kept = Set(rows.map { $0[0].expandingHome })
            for p in FolderGrants.shared.paths where !kept.contains(p) { FolderGrants.shared.remove(p) }
            self?.refresh()
        }
        accessTable = t
        t.identifier = Self.stretches
        return t
    }

    @objc private func openPrivacySettings(_ sender: Any?) { FolderGrants.openPrivacySettings() }

    /// Workspaces: name (renamed in place) and what it holds; + saves the front window, ↑ ↓ order, − deletes.
    private func workspacesEditor() -> NSView {
        let t = SettingsListTable(title: "Workspaces", columns: [("Name", 220), ("Holds", 180)], reorderable: true)
        t.onAdd = { [weak self] in
            guard let w = AppDelegate.shared.activeWindow else { return }
            w.saveWorkspace(named: w.suggestedWorkspaceName)
            self?.fillWorkspacesTable()
        }
        t.onChange = { [weak self] rows in
            guard let self else { return }
            let app = AppDelegate.shared!
            let list = WorkspaceList.edited(app.state.workspaces, before: self.workspaceRowNames, after: rows.map { $0.first ?? "" })
            // The current workspace follows a rename in its own cell (the same number of rows); deleted, there is none.
            var current = app.state.currentWorkspace
            if let c = current, WorkspaceList.index(of: c, in: list) == nil,
               rows.count == self.workspaceRowNames.count,
               let old = self.workspaceRowNames.firstIndex(where: { WorkspaceList.same($0, c) }),
               let renamed = WorkspaceList.clean(rows[old].first ?? ""), WorkspaceList.index(of: renamed, in: list) != nil {
                current = renamed
            }
            app.setWorkspaces(list, current: current)
            // The list the workspaces kept (a taken or empty name stays as it was), after the edit ends.
            DispatchQueue.main.async { self.fillWorkspacesTable() }
        }
        t.identifier = Self.stretches
        workspacesTable = t
        return t
    }

    /// The table from state.json's workspaces.
    func fillWorkspacesTable() {
        let list = AppDelegate.shared.state.workspaces
        workspaceRowNames = list.map(\.name)
        workspacesTable?.rows = list.map { [$0.name, $0.summary] }
    }

    /// Window > Workspaces, the sidebar or a save changed the list: the table shows it.
    func workspacesChanged() { fillWorkspacesTable() }

    @objc private func openSelectedWorkspace(_ sender: Any?) {
        guard let t = workspacesTable, let r = t.selectedRow, workspaceRowNames.indices.contains(r) else { return NSSound.beep() }
        AppDelegate.shared.activeWindow?.openWorkspace(named: workspaceRowNames[r])
    }

    @objc private func toggleSidebarWorkspaces(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sidebarWorkspaces = sender.state == .on }
    }

    /// QA: the names Settings > Workspaces lists.
    var qaWorkspaceRows: [String] { workspacesTable?.rows.map { $0.first ?? "" } ?? [] }
    /// QA: a row selected as a click would, then Open Selected Workspace.
    func qaOpenWorkspaceRow(_ index: Int) -> Bool {
        guard let t = workspacesTable, workspaceRowNames.indices.contains(index) else { return false }
        t.select(index)
        openSelectedWorkspace(nil)
        return true
    }
    /// QA: + as a click.
    func qaAddWorkspace() { workspacesTable?.onAdd?() }

    private func chooseFolder(_ then: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { r in
            guard r == .OK, let url = panel.url else { return }
            then(url)
        }
    }

    private weak var fontTarget: NSTextField?

    private func choose(_ kind: Choose, for field: NSTextField) {
        switch kind {
        case .folder, .addFolder, .app:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = kind != .app
            panel.canChooseFiles = kind == .app
            panel.allowsMultipleSelection = false
            if kind == .app {
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
            } else if kind == .folder {
                panel.directoryURL = URL(fileURLWithPath: field.stringValue.expandingHome)
            }
            guard let w = window else { return }
            panel.beginSheetModal(for: w) { [weak self, weak field] r in
                guard r == .OK, let url = panel.url, let field, let self else { return }
                switch kind {
                case .app: field.stringValue = url.deletingPathExtension().lastPathComponent
                case .addFolder: field.stringValue = Self.foldersText(Self.folders(field.stringValue) + [url.path.abbreviatingHome])
                default: field.stringValue = url.path.abbreviatingHome
                }
                if let a = field.action { NSApp.sendAction(a, to: self, from: field) }
            }
        case .font:
            fontTarget = field
            let fm = NSFontManager.shared
            fm.target = self
            fm.action = #selector(fontPicked(_:))
            fm.setSelectedFont(NSFont(name: field.stringValue, size: 13) ?? .systemFont(ofSize: 13), isMultiple: false)
            fm.orderFrontFontPanel(self)
        }
    }

    @objc private func fontPicked(_ sender: NSFontManager) {
        guard let field = fontTarget else { return }
        let font = sender.convert(NSFont(name: field.stringValue, size: 13) ?? .systemFont(ofSize: 13))
        field.stringValue = font.fontName
        if let a = field.action { NSApp.sendAction(a, to: self, from: field) }
    }

    // MARK: Actions

    @objc private func toggleDefaultBrowser(_ sender: NSSwitch) {
        FinderIntegration.setDefaultFileViewer(sender.state == .on)
    }

    @objc private func toggleHideDesktop(_ sender: NSSwitch) {
        guard sender.state == .on else {
            FinderIntegration.setDesktopHidden(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Hide Finder's desktop icons?"
        alert.informativeText = "This quits and reopens Finder. Any open Finder windows will close."
        alert.addButton(withTitle: "Hide Desktop")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            FinderIntegration.setDesktopHidden(true)
        } else {
            sender.state = .off
        }
    }

    @objc private func toggleQuitFinderOnLaunch(_ sender: NSSwitch) {
        AppDelegate.shared.setQuitFinderOnLaunch(sender.state == .on)
    }

    @objc private func toggleShowHidden(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.showHidden = sender.state == .on }
    }

    private let defaultViewOptions: [ViewMode] = [.list, .columns, .thumbnails]

    @objc private func changeDefaultView(_ sender: NSPopUpButton) {
        guard defaultViewOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.defaultView = self.defaultViewOptions[sender.indexOfSelectedItem] }
    }

    @objc private func changeNewTabPath(_ sender: NSTextField) {
        AppDelegate.shared.updateSettings { $0.newTabPath = sender.stringValue }
    }

    @objc private func changeRevealInNewTab(_ sender: NSPopUpButton) {
        AppDelegate.shared.updateSettings { $0.revealInNewTab = sender.indexOfSelectedItem == 1 }
    }

    @objc private func toggleSpringLoadedFolders(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.springLoadedFolders = sender.state == .on }
    }

    @objc private func toggleNetworkPreviews(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.networkPreviews = sender.state == .on }
    }

    @objc private func toggleOpenZipsInFilee(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.openZipsInFilee = sender.state == .on }
    }

    @objc private func toggleDeleteImmediately(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.deleteImmediately = sender.state == .on }
    }

    @objc private func toggleToolbarLabels(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.toolbarLabels = sender.state == .on }
    }

    @objc private func toggleShareMenu(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.shareMenu = sender.state == .on }
    }

    @objc private func toggleQuickActions(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.quickActions = sender.state == .on }
    }

    @objc private func toggleTransferRecovery(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.transferRecovery = sender.state == .on }
    }

    @objc private func toggleSafeQuit(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.safeQuit = sender.state == .on }
    }

    @objc private func changeVerifyCopies(_ sender: NSPopUpButton) {
        let v = VerifyMode.allCases[max(0, sender.indexOfSelectedItem)]
        AppDelegate.shared.updateSettings { $0.verifyCopies = v.rawValue }
    }

    @objc private func changeVerifyAlgorithm(_ sender: NSPopUpButton) {
        let v = ChecksumAlgorithm.allCases[max(0, sender.indexOfSelectedItem)]
        AppDelegate.shared.updateSettings { $0.verifyAlgorithm = v.rawValue }
    }

    @objc private func toggleTransferQueue(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.transferQueue = sender.state == .on }
    }

    @objc private func toggleTransferHistory(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.transferHistory = sender.state == .on }
    }

    @objc private func toggleMenuBarTransfers(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.menuBarTransfers = sender.state == .on }
    }

    @objc private func toggleConnectToServer(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.connectToServer = sender.state == .on }
    }

    @objc private func toggleVimKeys(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.vimKeys = sender.state == .on }
    }

    @objc private func changeTerminalApp(_ sender: NSTextField) {
        AppDelegate.shared.updateSettings { $0.terminalApp = sender.stringValue }
    }

    @objc private func openKeyboardShortcuts(_ sender: NSButton) {
        KeyboardShortcutsWindowController.shared.show()
    }

    @objc private func editKeybindings(_ sender: NSButton) {
        AppDelegate.shared.openConfig(AppDelegate.shared.config.keybindingsURL)
    }

    @objc private func editActions(_ sender: NSButton) {
        AppDelegate.shared.openConfig(AppDelegate.shared.config.actionsURL)
    }

    private let defaultConflictOptions: [ConflictChoice?] = [nil, .keepBoth, .replace, .skip, .keepNewer]

    @objc private func toggleClashDetails(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.clashSheetDetails = sender.state == .on }
    }

    @objc private func changeDefaultConflictChoice(_ sender: NSPopUpButton) {
        guard defaultConflictOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.defaultConflictChoice = self.defaultConflictOptions[sender.indexOfSelectedItem] }
    }

    @objc private func toggleInfoChecksums(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.infoChecksums = sender.state == .on }
        infoChecksumPopup?.isEnabled = sender.state == .on
    }

    @objc private func changeInfoChecksumAlgorithm(_ sender: NSPopUpButton) {
        guard ChecksumAlgorithm.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        let picked = ChecksumAlgorithm.allCases[sender.indexOfSelectedItem]
        AppDelegate.shared.updateSettings { $0.infoChecksumAlgorithm = picked.rawValue }
    }

    @objc private func toggleInfoEditPermissions(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.infoEditPermissions = sender.state == .on }
    }

    @objc private func changeFontName(_ sender: NSTextField) {
        AppDelegate.shared.updateSettings { $0.fontName = sender.stringValue }
    }

    @objc private func changeFontSize(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        sender.doubleValue = value
        fontSizeValueLabel?.stringValue = "\(Int(value))"
        AppDelegate.shared.updateSettings { $0.fontSize = value }
    }

    @objc private func changeUIFontName(_ sender: NSTextField) {
        AppDelegate.shared.updateSettings { $0.uiFontName = sender.stringValue }
    }

    @objc private func changeSidebarFontSize(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        sender.doubleValue = value
        sidebarFontSizeValueLabel?.stringValue = "\(Int(value))"
        AppDelegate.shared.updateSettings { $0.sidebarFontSize = value }
    }

    @objc private func changeThumbnailSize(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        sender.doubleValue = value
        thumbnailSizeValueLabel?.stringValue = "\(Int(value))"
        AppDelegate.shared.updateSettings { $0.thumbnailSize = value }
    }

    @objc private func toggleNewTodayMarker(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.newTodayMarker = sender.state == .on }
    }

    private let windowCornersOptions = ["rounded", "square"]
    private let iconSetOptions = ["phosphor", "system"]
    private let iconWeightOptions = ["auto", "regular", "bold"]

    @objc private func changeIconSet(_ sender: NSPopUpButton) {
        guard iconSetOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.iconSet = self.iconSetOptions[sender.indexOfSelectedItem] }
        refresh()
    }

    @objc private func changeIconWeight(_ sender: NSPopUpButton) {
        guard iconWeightOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.iconWeight = self.iconWeightOptions[sender.indexOfSelectedItem] }
    }

    @objc private func toggleDuotoneSymbols(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.duotoneSymbols = sender.state == .on }
    }

    @objc private func toggleMenuIcons(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.menuIcons = sender.state == .on }
    }

    /// QA: the icon controls as the window shows them: (icon set, weight, duotone on).
    var qaIconControls: (String, String, Bool)? {
        guard let set = iconSetPopup, let weight = iconWeightPopup, let duo = duotoneSwitch else { return nil }
        return (iconSetOptions[max(0, set.indexOfSelectedItem)], iconWeightOptions[max(0, weight.indexOfSelectedItem)], duo.state == .on)
    }

    /// QA: picks the icon set in the popup, as a click does.
    func qaChooseIconSet(_ set: String) -> Bool {
        guard let popup = iconSetPopup, let i = iconSetOptions.firstIndex(of: set) else { return false }
        popup.selectItem(at: i)
        changeIconSet(popup)
        return Theme.settings.iconSet == set
    }

    /// QA: turns the duotone switch, as a click does.
    func qaSetDuotone(_ on: Bool) -> Bool {
        guard let sw = duotoneSwitch else { return false }
        sw.state = on ? .on : .off
        toggleDuotoneSymbols(sw)
        return Theme.settings.duotoneSymbols == on
    }

    @objc private func changeWindowCorners(_ sender: NSPopUpButton) {
        guard windowCornersOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.windowCorners = self.windowCornersOptions[sender.indexOfSelectedItem] }
    }

    @objc private func changeCornerRadius(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        sender.doubleValue = value
        cornerRadiusValueLabel?.stringValue = "\(Int(value))"
        AppDelegate.shared.updateSettings { $0.cornerRadius = value }
    }

    private let themeOptions = ["system", "light", "dark"]

    @objc private func changeTheme(_ sender: NSPopUpButton) {
        guard themeOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.setTheme(themeOptions[sender.indexOfSelectedItem])
    }

    @objc private func changeSizeUnit(_ sender: NSPopUpButton) {
        AppDelegate.shared.updateSettings { $0.sizeUnitBase1000 = sender.indexOfSelectedItem == 1 }
    }

    @objc private func changeSearchScope(_ sender: NSPopUpButton) {
        let v = searchScopeOptions[max(0, sender.indexOfSelectedItem)]
        AppDelegate.shared.updateSettings { $0.searchScope = v }
    }

    @objc private func changeSearchEngine(_ sender: NSPopUpButton) {
        let v = searchEngineOptions[max(0, sender.indexOfSelectedItem)]
        AppDelegate.shared.updateSettings { $0.searchEngine = v }
    }

    @objc private func toggleSearchContentsSwitch(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.searchContentsSwitch = sender.state == .on }
    }

    @objc private func changeSelectPatternMode(_ sender: NSPopUpButton) {
        let v = sender.indexOfSelectedItem == 1 ? "regex" : "wildcard"
        AppDelegate.shared.updateSettings { $0.selectPatternMode = v }
    }

    /// Settings > Browser's "Sort folders by": a key and its direction (roadmap item 39).
    private func sortByRow() -> NSView {
        let sort = Theme.settings.defaultSort
        let key = NSPopUpButton(frame: .zero, pullsDown: false)
        for (_, title) in BrowserWindowController.sortTitles { key.addItem(withTitle: title) }
        key.selectItem(at: BrowserWindowController.sortTitles.firstIndex { $0.0 == sort.key } ?? 0)
        key.target = self
        key.action = #selector(changeSortKey(_:))
        let order = NSPopUpButton(frame: .zero, pullsDown: false)
        order.addItems(withTitles: ["Ascending", "Descending"])
        order.selectItem(at: sort.ascending ? 0 : 1)
        order.target = self
        order.action = #selector(changeSortOrder(_:))
        key.setAccessibilityLabel("Sort folders by")
        order.setAccessibilityLabel("Sort direction")
        sortByPopup = key
        sortOrderPopup = order
        let row = NSStackView(views: [NSTextField(labelWithString: "Sort folders by:"), key, order])
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        return row
    }

    /// A new key starts in its own direction (dropping the second sort): names A to Z, dates newest first.
    @objc private func changeSortKey(_ sender: NSPopUpButton) {
        let key = BrowserWindowController.sortTitles[max(0, sender.indexOfSelectedItem)].0
        let order = Theme.settings.defaultSort.picking(key)
        sortOrderPopup?.selectItem(at: order.ascending ? 0 : 1)
        AppDelegate.shared.updateSettings { $0.sortBy = order.text }
    }

    @objc private func changeSortOrder(_ sender: NSPopUpButton) {
        let order = Theme.settings.defaultSort.directed(ascending: sender.indexOfSelectedItem == 0)
        AppDelegate.shared.updateSettings { $0.sortBy = order.text }
    }

    /// QA: Settings > Browser's Sort folders by, picked as a click does (key index, then 0 ascending / 1 descending).
    func qaPickSortBy(key: Int?, order: Int?) -> Bool {
        if let key {
            guard let p = sortByPopup, key >= 0, key < p.numberOfItems else { return false }
            p.selectItem(at: key)
            changeSortKey(p)
        }
        if let order {
            guard let p = sortOrderPopup, order >= 0, order < p.numberOfItems else { return false }
            p.selectItem(at: order)
            changeSortOrder(p)
        }
        return true
    }

    @objc private func changeGroupBy(_ sender: NSPopUpButton) {
        let v = GroupBy.allCases[max(0, sender.indexOfSelectedItem)].rawValue
        AppDelegate.shared.updateSettings { $0.groupBy = v }
    }

    /// QA: Settings > Browser's Group lists by, picked as a click does.
    func qaPickGroupBy(_ index: Int) -> Bool {
        guard let p = groupByPopup, index >= 0, index < p.numberOfItems else { return false }
        p.selectItem(at: index)
        changeGroupBy(p)
        return true
    }

    @objc private func changeSearchLimit(_ sender: NSPopUpButton) {
        let v = searchLimitOptions[max(0, sender.indexOfSelectedItem)]
        AppDelegate.shared.updateSettings { $0.searchLimit = v }
    }

    // MARK: QA

    /// QA: a pane, as a click on its row in the list picks it. The window stays off screen: QA never takes the front.
    func qaShowPane(_ id: String) { showPane(id) }

    /// QA: a Search pane popup set to an item, and its action sent, as a click does.
    func qaPickSearch(_ control: String, index: Int) -> Bool {
        let popup: NSPopUpButton?
        switch control {
        case "scope": popup = searchScopePopup
        case "engine": popup = searchEnginePopup
        case "limit": popup = searchLimitPopup
        default: popup = nil
        }
        guard let popup, index >= 0, index < popup.numberOfItems else { return false }
        popup.selectItem(at: index)
        if let action = popup.action { NSApp.sendAction(action, to: popup.target, from: popup) }
        return true
    }

    /// A wrapping note under a pane's controls.
    private func captionRow(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = Theme.muted
        label.font = Theme.system(.caption)
        label.preferredMaxLayoutWidth = 432
        return label
    }

    @objc private func toggleDriveBar(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.driveBar = sender.state == .on }
    }

    @objc private func togglePathFolderMenus(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.pathFolderMenus = sender.state == .on }
    }

    @objc private func toggleSidebarLocations(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sidebarLocations = sender.state == .on }
        providerIconsSwitch?.isEnabled = sender.state == .on
    }

    @objc private func toggleProviderIcons(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.locationProviderIcons = sender.state == .on }
    }

    @objc private func toggleSidebarRecent(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sidebarRecent = sender.state == .on }
    }

    @objc private func toggleSidebarTags(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sidebarTags = sender.state == .on }
    }

    @objc private func toggleCompareSetting(_ sender: NSSwitch) {
        let on = sender.state == .on
        let key = sender === comparePanesSwitch ? "comparePanes" : sender === compareSizesSwitch ? "compareSizes"
            : sender === compareDatesSwitch ? "compareDates" : sender === compareIgnoreCaseSwitch ? "compareIgnoreCase" : "compareDifferencesOnly"
        AppDelegate.shared.updateSettings { s in
            switch key {
            case "comparePanes": s.comparePanes = on
            case "compareSizes": s.compareSizes = on
            case "compareDates": s.compareDates = on
            case "compareIgnoreCase": s.compareIgnoreCase = on
            default: s.compareDifferencesOnly = on
            }
        }
    }

    @objc private func toggleCloudBadges(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.cloudBadges = sender.state == .on }
    }

    @objc private func toggleCloudDownloads(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.cloudDownloads = sender.state == .on }
    }

    @objc private func toggleActivePaneEdge(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.activePaneEdge = sender.state == .on }
    }

    @objc private func toggleSizeThreeDigits(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sizeThreeDigits = sender.state == .on }
    }

    @objc private func toggleLargeTypeFilter(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.largeTypeFilter = sender.state == .on }
    }

    @objc private func toggleCalmMotion(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.calmMotion = sender.state == .on }
    }

    @objc private func toggleEmptyFolderHelp(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.emptyFolderHelp = sender.state == .on }
    }

    @objc private func toggleDividerGrip(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.dividerGrip = sender.state == .on }
    }

    @objc private func toggleGitStatus(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.gitStatus = sender.state == .on }
    }

    @objc private func toggleHideSingleTabBar(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.hideSingleTabBar = sender.state == .on }
    }

    @objc private func toggleSizeSkipPrivate(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.sizeSkipPrivateFolders = sender.state == .on }
    }

    @objc private func changeSizeSkipFolders(_ sender: NSTextField) {
        let list = Self.folders(sender.stringValue)
        sender.stringValue = Self.foldersText(list)
        AppDelegate.shared.updateSettings { $0.sizeSkipFolders = list }
    }

    @objc private func changeSizeRefreshDelay(_ sender: NSSlider) {
        let v = (sender.doubleValue * 10).rounded() / 10
        sizeRefreshValueLabel?.stringValue = Self.secondsText(v)
        AppDelegate.shared.updateSettings { $0.sizeRefreshDelay = v }
    }

    /// The skip list in 1 field: folders apart by ";" (a path can hold a comma; ";" is rare in names).
    static func folders(_ text: String) -> [String] {
        text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func foldersText(_ list: [String]) -> String { list.joined(separator: "; ") }

    static func secondsText(_ v: Double) -> String { String(format: "%.1f", v) }

    @objc private func editSettingsFile(_ sender: NSButton) {
        AppDelegate.shared.openConfig(AppDelegate.shared.config.settingsURL)
    }

    @objc private func revealSettingsFolder(_ sender: NSButton) {
        NSWorkspace.shared.activateFileViewerSelecting([AppDelegate.shared.config.settingsURL])
    }

    // Window pane: each runs the window's own command, so the menu's check marks and state.json follow.
    private func layoutCommand(_ id: String, wanted: Bool, current: (BrowserWindowController) -> Bool) {
        guard let w = AppDelegate.shared.activeWindow else { return }
        if current(w) != wanted { _ = w.perform(id) }
        refreshLayout()
    }

    @objc private func toggleCommandBar(_ sender: NSSwitch) {
        layoutCommand("toggleToolbar", wanted: sender.state == .on) { $0.toolbarVisible }
    }

    @objc private func toggleSidebar(_ sender: NSSwitch) {
        // Not the command: in a narrow window that folds the sidebar to its strip, or opens it, and leaves this choice alone.
        AppDelegate.shared.activeWindow?.setSidebar(shown: sender.state == .on)
        refreshLayout()
    }

    @objc private func togglePreview(_ sender: NSSwitch) {
        layoutCommand("togglePreview", wanted: sender.state == .on) { $0.previewVisible }
    }

    @objc private func togglePathBar(_ sender: NSSwitch) {
        layoutCommand("togglePathBar", wanted: sender.state == .on) { $0.pathBarVisible }
    }

    @objc private func toggleTransfers(_ sender: NSSwitch) {
        layoutCommand("toggleTransfers", wanted: sender.state == .on) { $0.transfersVisible }
    }

    @objc private func toggleDualPane(_ sender: NSSwitch) {
        layoutCommand(sender.state == .on ? "dualPane" : "singlePane", wanted: sender.state == .on) { $0.dualPane }
    }

    @objc private func changeSidebarWidth(_ sender: NSSlider) {
        let value = sender.doubleValue.rounded()
        sender.doubleValue = value
        sidebarWidthValueLabel?.stringValue = "\(Int(value))"
        AppDelegate.shared.activeWindow?.setSidebarWidth(CGFloat(value))
    }

    @objc private func equalPanes(_ sender: NSButton) {
        _ = AppDelegate.shared.activeWindow?.perform("equalPanes")
    }

    @objc private func toggleListColumn(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "column.", with: "") else { return }
        var cols = Theme.settings.columns
        if sender.state == .on { if !cols.contains(id) { cols.append(id) } } else { cols.removeAll { $0 == id } }
        AppDelegate.shared.saveColumns(cols)
    }

    @objc private func clearRecent(_ sender: NSButton) {
        AppDelegate.shared.clearRecent()
    }

    @objc private func clearDropStack(_ sender: NSButton) {
        AppDelegate.shared.clearStack()
    }

    @objc private func openAppearanceSettings(_ sender: NSButton) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension") { NSWorkspace.shared.open(u) }
    }

    // MARK: Colours (SPEC 3, Location colours: the colour theme and the Location colours)

    private let colourThemeOptions = ["accent", "location"]

    private func buildColoursPane() -> NSView {
        locationRows.orientation = .vertical
        locationRows.alignment = .leading
        locationRows.spacing = Theme.Space.s
        let heading = NSTextField(labelWithString: "Location colours")
        heading.font = Theme.system(.control, weight: .bold)
        let caption = NSTextField(wrappingLabelWithString: "Each pane takes the colour of the place it shows: the bar over it, "
            + "its tabs and path, its selection. A volume keeps its sidebar colour, your Mac is blue, and a folder you add "
            + "colours everything inside it. Click a colour to change it.")
        caption.textColor = Theme.muted
        caption.font = Theme.system(.caption)
        caption.preferredMaxLayoutWidth = 408
        let add = NSButton(title: "Add Folder…", target: self, action: #selector(addLocationFolder(_:)))
        add.bezelStyle = .rounded
        add.toolTip = "Choose a folder: it and everything inside it get their own colour."
        let doc = FlippedView()
        locationRows.translatesAutoresizingMaskIntoConstraints = false
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(locationRows)
        locationScroll.documentView = doc
        locationScroll.hasVerticalScroller = true
        locationScroll.autohidesScrollers = true
        locationScroll.drawsBackground = false
        locationScroll.borderType = .noBorder
        locationScroll.translatesAutoresizingMaskIntoConstraints = false
        let clip = locationScroll.contentView
        NSLayoutConstraint.activate([
            locationRows.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            locationRows.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            locationRows.topAnchor.constraint(equalTo: doc.topAnchor),
            locationRows.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            locationScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 400),
        ])
        locationScrollHeight = locationScroll.heightAnchor.constraint(equalToConstant: 30)
        locationScrollHeight?.isActive = true
        let section = NSStackView(views: [heading, caption, locationScroll, add])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Theme.Space.s
        section.identifier = Self.stretches
        locationScroll.trailingAnchor.constraint(equalTo: section.trailingAnchor).isActive = true
        let pane = paneView(title: "Colours", rows: [
            labeledPicker(
                title: "Colour theme:",
                options: [("accent", "System accent"), ("location", "Location colours")],
                initial: Theme.settings.colourTheme,
                store: { self.colourThemePopup = $0 },
                action: #selector(changeColourTheme(_:))),
            section,
        ])
        refreshColours()
        return pane
    }

    /// The places to colour: the mounted volumes (from the sidebar), then every entry in settings.json's locationColours.
    private var locationEntries: [(key: String, title: String, colour: NSColor, custom: Bool, isVolume: Bool)] {
        let volumes = AppDelegate.shared.activeWindow?.sidebar?.volumeColours ?? []
        let overrides = Theme.settings.locationColours
        var out: [(key: String, title: String, colour: NSColor, custom: Bool, isVolume: Bool)] = []
        for v in volumes {
            let tint = Theme.paneTintIgnoringTheme(for: v.root, volumes: volumes)
            out.append((v.name, v.root == "/" ? "\(v.name) (this Mac)" : v.name, NSColor(tint.base), overrides[v.name] != nil, true))
        }
        let names = Set(volumes.map(\.name))
        for key in overrides.keys.sorted() where !names.contains(key) {
            guard let c = LocationColours.colour(overrides[key] ?? "") else { continue }
            out.append((key, key.hasPrefix("/") || key.hasPrefix("~") ? key : "\(key) (not mounted)", NSColor(c), true, false))
        }
        return out
    }

    /// Rebuilds the rows from settings.json and the mounted volumes: on show, and after every change.
    func refreshColours() {
        if let idx = colourThemeOptions.firstIndex(of: Theme.settings.colourTheme) { colourThemePopup?.selectItem(at: idx) }
        locationRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for e in locationEntries {
            let well = NSColorWell(style: .minimal)
            well.color = e.colour
            well.identifier = NSUserInterfaceItemIdentifier(e.key)
            well.target = self
            well.action = #selector(locationColourChanged(_:))
            well.toolTip = "Click to choose the colour for \(e.title)"
            well.setAccessibilityLabel("Colour for \(e.title)")
            well.translatesAutoresizingMaskIntoConstraints = false
            well.widthAnchor.constraint(equalToConstant: 44).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let name = NSTextField(labelWithString: e.title)
            name.lineBreakMode = .byTruncatingHead
            name.toolTip = e.title
            name.translatesAutoresizingMaskIntoConstraints = false
            name.widthAnchor.constraint(equalToConstant: 260).isActive = true
            var views: [NSView] = [well, name]
            if e.custom {
                let key = e.key
                let b = NSButton(title: e.isVolume ? "Reset" : "Remove", target: nil, action: nil)
                b.bezelStyle = .rounded
                b.controlSize = .small
                b.toolTip = e.isVolume ? "Back to the sidebar's colour for this volume" : "This folder takes its volume's colour again"
                b.identifier = NSUserInterfaceItemIdentifier(key)
                b.target = self
                b.action = #selector(removeLocationColour(_:))
                views.append(b)
            }
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.spacing = Theme.Space.s
            locationRows.addArrangedSubview(row)
        }
        locationRows.layoutSubtreeIfNeeded()
        locationScrollHeight?.constant = min(locationRows.fittingSize.height, locationRowsMaxHeight)
        // The rows only show in the Location theme: dimmed in the accent theme, still there to set up first.
        // Their heading, words and Add Folder… stay as they are: all of it works in both themes, so all of it reads.
        locationScroll.alphaValue = Theme.locationTheme ? 1 : Theme.fade
    }

    @objc private func changeColourTheme(_ sender: NSPopUpButton) {
        guard colourThemeOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.colourTheme = self.colourThemeOptions[sender.indexOfSelectedItem] }
        refreshColours()
    }

    /// The colour panel sends a change for every step of a drag: settings.json is written once it rests (0.3 s).
    private var pendingColours: [String: String] = [:]

    @objc private func locationColourChanged(_ sender: NSColorWell) {
        guard let key = sender.identifier?.rawValue, let rgb = sender.color.rgb else { return }
        pendingColours[key] = rgb.hex
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(commitColours), object: nil)
        perform(#selector(commitColours), with: nil, afterDelay: 0.3)
    }

    @objc private func commitColours() {
        let changes = pendingColours
        pendingColours = [:]
        guard !changes.isEmpty else { return }
        // The well still tied to the open colour panel: the rebuilt row's well takes over, so the panel keeps working.
        let activeKey = wells.first { $0.isActive }?.identifier?.rawValue
        AppDelegate.shared.updateSettings { s in
            for (k, v) in changes { s.locationColours[k] = v }
        }
        refreshColours()
        if let activeKey, let well = wells.first(where: { $0.identifier?.rawValue == activeKey }) { well.activate(true) }
    }

    /// Every colour well in the rows.
    private var wells: [NSColorWell] {
        func find(_ v: NSView) -> [NSColorWell] { (v as? NSColorWell).map { [$0] } ?? v.subviews.flatMap(find) }
        return find(locationRows)
    }

    @objc private func removeLocationColour(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        AppDelegate.shared.updateSettings { $0.locationColours[key] = nil }
        refreshColours()
    }

    @objc private func addLocationFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Choose a folder: it and everything inside it take the colour you give it."
        panel.directoryURL = URL(fileURLWithPath: AppDelegate.shared.activeWindow?.activePane.path ?? NSHomeDirectory())
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            self?.addLocationColour(path: url.path)
        }
    }

    /// A new folder entry, in the 1st tag colour no other entry uses (green first: the mock-up's client folder).
    func addLocationColour(path: String) {
        let key = canonicalFolder(path).abbreviatingHome
        let used = Set(Theme.settings.locationColours.values.map { $0.lowercased() })
        let pick = ["green", "purple", "teal", "pink", "orange", "red", "yellow", "grey"].first { !used.contains($0) } ?? "green"
        AppDelegate.shared.updateSettings { s in
            if s.locationColours[key] == nil { s.locationColours[key] = pick }
        }
        refreshColours()
    }

    // MARK: QA

    /// QA (qa.py): shows a pane without taking the focus (QA never activates Filee) and returns its view to draw.
    func qaShow(pane id: String) -> NSView? {
        guard panes[id] != nil, let window, let root = window.contentView else { return nil }
        refresh()
        showPane(id)
        window.orderFront(nil)
        root.layoutSubtreeIfNeeded()
        return root
    }

    /// QA: sets 1 control as a click would, and sends its action. False when the key is unknown.
    func qaSet(_ key: String, _ value: Any) -> Bool {
        let on = (value as? Bool) == true
        func flip(_ s: NSSwitch?) -> Bool {
            guard let s, let a = s.action else { return false }
            s.state = on ? .on : .off
            return NSApp.sendAction(a, to: self, from: s)
        }
        switch key {
        case "commandBar": return flip(commandBarSwitch)
        case "toolbarLabels": return flip(toolbarLabelsSwitch)
        case "sidebar": return flip(sidebarSwitch)
        case "preview": return flip(previewSwitch)
        case "pathBar": return flip(pathBarSwitch)
        case "transfers": return flip(transfersSwitch)
        case "dualPane": return flip(dualPaneSwitch)
        case "activePaneEdge": return flip(activePaneEdgeSwitch)
        case "sizeThreeDigits": return flip(sizeThreeDigitsSwitch)
        case "largeTypeFilter": return flip(largeTypeFilterSwitch)
        case "calmMotion": return flip(calmMotionSwitch)
        case "emptyFolderHelp": return flip(emptyFolderHelpSwitch)
        case "dividerGrip": return flip(dividerGripSwitch)
        case "gitStatus": return flip(gitStatusSwitch)
        case "menuIcons": return flip(menuIconsSwitch)
        case "driveBar": return flip(driveBarSwitch)
        case "pathFolderMenus": return flip(pathMenusSwitch)
        case "sidebarLocations": return flip(locationsSwitch)
        case "locationProviderIcons": return flip(providerIconsSwitch)
        case "sidebarRecent": return flip(recentSwitch)
        case "sidebarTags": return flip(tagsSwitch)
        case "sidebarWorkspaces": return flip(sidebarWorkspacesSwitch)
        case "cloudBadges": return flip(cloudBadgesSwitch)
        case "networkPreviews": return flip(networkPreviewsSwitch)
        case "comparePanes": return flip(comparePanesSwitch)
        case "compareSizes": return flip(compareSizesSwitch)
        case "compareDates": return flip(compareDatesSwitch)
        case "compareIgnoreCase": return flip(compareIgnoreCaseSwitch)
        case "compareDifferencesOnly": return flip(compareDifferencesOnlySwitch)
        case "cloudDownloads": return flip(cloudDownloadsSwitch)
        case "deleteImmediately": return flip(deleteNowSwitch)
        case "shareMenu": return flip(shareMenuSwitch)
        case "quickActions": return flip(quickActionsSwitch)
        case "connectToServer": return flip(connectServerSwitch)
        case "infoChecksums": return flip(infoChecksumsSwitch)
        case "infoEditPermissions": return flip(infoPermissionsSwitch)
        case "infoChecksumAlgorithm":
            guard let popup = infoChecksumPopup, let i = ChecksumAlgorithm.allCases.firstIndex(where: { $0.rawValue == value as? String }),
                  let a = popup.action else { return false }
            popup.selectItem(at: i)
            return NSApp.sendAction(a, to: self, from: popup)
        case "transferRecovery": return flip(transferRecoverySwitch)
        case "safeQuit": return flip(safeQuitSwitch)
        case "verifyCopies", "verifyAlgorithm":
            let popup = key == "verifyCopies" ? verifyCopiesPopup : verifyAlgorithmPopup
            let values = key == "verifyCopies" ? VerifyMode.allCases.map(\.rawValue) : ChecksumAlgorithm.allCases.map(\.rawValue)
            guard let popup, let i = values.firstIndex(of: value as? String ?? ""), let a = popup.action else { return false }
            popup.selectItem(at: i)
            return NSApp.sendAction(a, to: self, from: popup)
        case "clashSheetDetails": return flip(clashDetailsSwitch)
        case "transferQueue": return flip(transferQueueSwitch)
        case "transferHistory": return flip(transferHistorySwitch)
        case "menuBarTransfers": return flip(menuBarTransfersSwitch)
        case "sidebarWidth":
            guard let s = sidebarWidthSlider, let a = s.action, let n = value as? NSNumber else { return false }
            s.doubleValue = n.doubleValue
            return NSApp.sendAction(a, to: self, from: s)
        case "equalPanes": equalPanes(NSButton()); return true
        case "clearRecent": clearRecent(NSButton()); return true
        default:
            if key.hasPrefix("column."), let c = ListColumn(rawValue: String(key.dropFirst(7))), let b = columnChecks[c] {
                b.state = on ? .on : .off
                toggleListColumn(b)
                return true
            }
            if key == "favourites", let rows = value as? [[String]] { favouritesTable?.commit(rows); return true }
            if key == "jumps", let rows = value as? [[String]] { jumpsTable?.commit(rows); return true }
            if key == "workspaceRows", let rows = value as? [String], let t = workspacesTable {
                t.commit(rows.map { [$0, ""] })
                return true
            }
            if key == "accessRows", let rows = value as? [String], let t = accessTable { t.commit(rows.map { [$0.abbreviatingHome] }); return true }
            return false
        }
    }

    /// The Colours pane's controls, driven as a click would (QA): the theme popup, then a colour well.
    func qaPickColourTheme(_ theme: String) -> Bool {
        guard let popup = colourThemePopup, let i = colourThemeOptions.firstIndex(of: theme) else { return false }
        popup.selectItem(at: i)
        changeColourTheme(popup)
        return Theme.settings.colourTheme == theme
    }

    func qaSetLocationColour(key: String, hex: String) -> Bool {
        guard let well = wells.first(where: { $0.identifier?.rawValue == key }) else { return false }
        well.color = NSColor(hex: hex)
        locationColourChanged(well)
        commitColours()
        return Theme.settings.locationColours[key] == hex.lowercased()
    }

    var qaLocationTitles: [String] { locationEntries.map(\.title) }
    /// QA: the folders Settings > Folder Access lists, as paths.
    var qaAccessRows: [String] { accessTable?.rows.map { $0[0].expandingHome } ?? [] }

    // MARK: Sections

    /// Each pane: id, name, icon.
    private let paneInfo: [(String, String, String)] = [
        ("general", "General", "filee.mark"),
        ("window", "Window", "macwindow"),
        ("browser", "Browser", "safari"),
        ("sidebar", "Sidebar", "sidebar.left"),
        ("features", "Features", "wrench.and.screwdriver"),
        ("actions", "Actions", "bolt"),
        ("search", "Search", "magnifyingglass"),
        ("appearance", "Appearance", "paintbrush"),
        ("panes", "Panes", "rectangle.split.2x1"),
        ("compare", "Compare", "arrow.left.arrow.right"),
        ("navigation", "Navigation", "map"),
        ("cloud", "Cloud", "icloud"),
        ("icons", "Icons", "square.grid.2x2"),
        ("colours", "Colours", "paintpalette"),
        ("finder", "Finder", "folder"),
        ("access", "Folder Access", "lock.open"),
        ("workspaces", "Workspaces", "rectangle.split.2x1"),
    ]

    /// The list's headings and the panes under each, in order (a new pane joins one of these groups).
    private let sectionGroups: [(String, [String])] = [
        ("Filee", ["general", "window", "workspaces", "appearance", "access"]),
        ("Browsing", ["browser", "sidebar", "panes", "compare", "navigation", "cloud", "search"]),
        ("Look", ["icons", "colours"]),
        ("Power tools", ["features", "actions", "finder"]),
    ]

    private func paneName(_ id: String) -> String { paneInfo.first { $0.0 == id }?.1 ?? id }

    /// The window's content: the list (search field on top) on the left, the pane on the right.
    private func buildRoot() -> NSView {
        let size = Self.defaultSize
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        let side = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: size.height))
        side.material = .sidebar
        side.blendingMode = .behindWindow
        side.autoresizingMask = [.height, .maxXMargin]
        let top: CGFloat = 10
        searchField.frame = NSRect(x: 10, y: size.height - top - 28, width: Self.sidebarWidth - 20, height: 28)
        searchField.autoresizingMask = [.minYMargin]
        searchField.placeholderString = "Search settings"
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.setAccessibilityLabel("Search settings")
        side.addSubview(searchField)
        let col = NSTableColumn(identifier: .init("section"))
        col.resizingMask = .autoresizingMask
        col.width = Self.sidebarWidth
        sectionTable.addTableColumn(col)
        sectionTable.headerView = nil
        // Plain, with our own rounded selection (SettingsSectionRowView): the source list's selection material drew
        // as a black pill under cacheDisplay, and its group rows drew a line under the first heading.
        sectionTable.style = .plain
        sectionTable.intercellSpacing = NSSize(width: 0, height: 2)
        sectionTable.backgroundColor = .clear
        sectionTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        sectionTable.dataSource = self
        sectionTable.delegate = self
        sectionTable.setAccessibilityLabel("Settings sections")
        // A click shows the pane at once; ↑ and ↓ go through tableViewSelectionDidChange.
        sectionTable.target = self
        sectionTable.action = #selector(sectionClicked(_:))
        let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: size.height - top - 28 - 8))
        list.documentView = sectionTable
        sectionTable.sizeLastColumnToFit()
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        list.borderType = .noBorder
        list.autoresizingMask = [.height]
        side.addSubview(list)
        root.addSubview(side)
        let edge = NSBox(frame: NSRect(x: Self.sidebarWidth - 1, y: 0, width: 1, height: size.height))
        edge.boxType = .separator
        edge.autoresizingMask = [.height, .maxXMargin]
        root.addSubview(edge)
        detail.frame = NSRect(x: Self.sidebarWidth, y: 0, width: size.width - Self.sidebarWidth, height: size.height)
        detail.autoresizingMask = [.width, .height]
        root.addSubview(detail)
        return root
    }

    /// Shows a pane right of the list and selects its row.
    private func showPane(_ id: String) {
        guard let pane = panes[id] else { return }
        currentPane = id
        if pane.superview !== detail {
            detail.subviews.forEach { $0.removeFromSuperview() }
            pane.frame = detail.bounds
            pane.autoresizingMask = [.width, .height]
            detail.addSubview(pane)
        }
        window?.title = paneName(id)
        selectRow(of: id)
    }

    private func selectRow(of id: String) {
        if let row = sectionRows.firstIndex(of: .pane(id)) {
            if sectionTable.selectedRow != row { sectionTable.selectRowIndexes([row], byExtendingSelection: false) }
        } else {
            sectionTable.deselectAll(nil)
        }
    }

    /// Every pane's words, gathered once its rows exist: labels, captions, button titles and popup items.
    private func indexPanes() {
        func words(_ v: NSView) -> [String] {
            var out: [String] = []
            if let f = v as? NSTextField, !f.isEditable { out.append(f.stringValue) }
            else if let p = v as? NSPopUpButton { out += p.itemTitles }
            else if let b = v as? NSButton { out.append(b.title) }
            return out + v.subviews.flatMap(words)
        }
        for (id, pane) in panes {
            let group = sectionGroups.first { $0.1.contains(id) }?.0 ?? ""
            searchText[id] = Self.fold(([paneName(id), group] + words(pane)).joined(separator: " "))
        }
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// The panes whose words hold every word of `query`, in the list's order. An empty query lists them all.
    func panesMatching(_ query: String) -> [String] {
        let terms = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        return sectionGroups.flatMap(\.1).filter { id in
            panes[id] != nil && terms.allSatisfy { searchText[id]?.contains($0) == true }
        }
    }

    /// The list, with only the panes that match the search field (and their headings).
    private func reloadSections() {
        let shown = Set(panesMatching(searchField.stringValue))
        sectionRows = sectionGroups.flatMap { group -> [SectionRow] in
            let ids = group.1.filter { shown.contains($0) }
            return ids.isEmpty ? [] : [.heading(group.0)] + ids.map { .pane($0) }
        }
        sectionTable.reloadData()
        selectRow(of: currentPane)
    }

    /// Each keystroke narrows the list; when the pane shown drops out, the first match is shown instead.
    @objc private func searchChanged(_ sender: NSSearchField) {
        reloadSections()
        let matches = panesMatching(sender.stringValue)
        if !matches.contains(currentPane), let first = matches.first { showPane(first) }
    }

    /// The panes in the list now, in order.
    private var listedPanes: [String] {
        sectionRows.compactMap { row -> String? in
            if case .pane(let id) = row { return id }
            return nil
        }
    }

    /// QA: types a query into the search field as a user would; returns the panes listed and the pane shown.
    func qaSearch(_ query: String) -> (listed: [String], shown: String) {
        searchField.stringValue = query
        searchChanged(searchField)
        let listed = listedPanes
        return (listed, currentPane)
    }

    /// QA: picks a section as a click on its row does: the row selected, then the table's action sent.
    func qaClickSection(_ id: String) -> Bool {
        guard let row = sectionRows.firstIndex(of: .pane(id)) else { return false }
        sectionTable.selectRowIndexes([row], byExtendingSelection: false)
        showSection(at: row)
        return currentPane == id
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sectionRows.count }

    private func isHeading(_ row: Int) -> Bool {
        if case .heading = sectionRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !isHeading(row) }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { isHeading(row) ? 24 : 28 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SettingsSectionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch sectionRows[row] {
        case .heading(let title):
            let label = NSTextField(labelWithString: title)
            label.font = Theme.system(.caption, weight: .semibold)
            label.textColor = Theme.muted
            let cell = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Theme.Space.m),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -Theme.Space.xs),
            ])
            return cell
        case .pane(let id):
            let info = paneInfo.first { $0.0 == id }
            let cell = NSTableCellView()
            let icon = NSImageView(image: info.flatMap { Icons.feature($0.2, size: 16, line: .labelColor) ?? Icons.symbol($0.2, size: 16) } ?? NSImage())
            icon.contentTintColor = .controlAccentColor
            icon.skippedByVoiceOver()
            let label = NSTextField(labelWithString: info?.1 ?? id)
            label.lineBreakMode = .byTruncatingTail
            for v in [icon, label] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            cell.imageView = icon
            cell.textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Theme.Space.m),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Theme.Space.s),
                label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -Theme.Space.s),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    /// A click: the row under the mouse (clickedRow), whatever the selection says.
    @objc private func sectionClicked(_ sender: NSTableView) {
        showSection(at: sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow)
    }

    /// ↑ and ↓ in the list.
    func tableViewSelectionDidChange(_ notification: Notification) { showSection(at: sectionTable.selectedRow) }

    private func showSection(at row: Int) {
        guard row >= 0, row < sectionRows.count, case .pane(let id) = sectionRows[row], id != currentPane else { return }
        showPane(id)
    }

    /// QA: whether the Open zips in Filee switch is on, nil before the panes exist.
    var qaOpenZipsSwitchOn: Bool? { openZipsSwitch.map { $0.state == .on } }

    /// QA: the Settings > Actions switches as drawn (nil before the panes exist).
    var qaActionSwitches: [String: Bool] {
        var out: [String: Bool] = [:]
        for (k, s) in [("deleteImmediately", deleteNowSwitch), ("shareMenu", shareMenuSwitch), ("quickActions", quickActionsSwitch), ("connectToServer", connectServerSwitch),
                       ("transferRecovery", transferRecoverySwitch), ("safeQuit", safeQuitSwitch),
                       ("transferQueue", transferQueueSwitch), ("transferHistory", transferHistorySwitch),
                       ("menuBarTransfers", menuBarTransfersSwitch)] {
            if let s { out[k] = s.state == .on }
        }
        return out
    }

    /// QA: Settings > Actions' verification pickers as drawn: the chosen value of each, and whether "Verify with" is enabled.
    var qaVerifyPickers: [String: Any] {
        var out: [String: Any] = [:]
        if let p = verifyCopiesPopup, p.indexOfSelectedItem >= 0 { out["verifyCopies"] = VerifyMode.allCases[p.indexOfSelectedItem].rawValue }
        if let p = verifyAlgorithmPopup, p.indexOfSelectedItem >= 0 {
            out["verifyAlgorithm"] = ChecksumAlgorithm.allCases[p.indexOfSelectedItem].rawValue
            out["algorithmEnabled"] = p.isEnabled
        }
        return out
    }

    /// QA: a pane laid out off screen at the window's width, never shown (QA never brings Filee forward).
    func qaPane(_ id: String) -> NSView? {
        guard let pane = panes[id] as? SettingsPane, pane.window == nil else { return nil }
        refresh()
        pane.setFrameSize(NSSize(width: Self.paneMinWidth, height: pane.stack.fittingSize.height))
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    /// QA: for each pane at the window's current size, whether all of its content can be reached — it fits, or the
    /// pane scrolls to its last row — and nothing is drawn past the right edge.
    func qaPanesReachable() -> [String: Bool] {
        guard window != nil else { return [:] }
        detail.layoutSubtreeIfNeeded()
        let size = detail.bounds.size
        var out: [String: Bool] = [:]
        for (id, view) in panes {
            guard let pane = view as? SettingsPane else { continue }
            if pane.superview !== detail { pane.setFrameSize(size) }
            pane.layoutSubtreeIfNeeded()
            let need = pane.stack.fittingSize
            let doc = pane.scroll.documentView?.frame.size ?? .zero
            let visible = pane.scroll.contentView.bounds.size
            let tallEnough = doc.height + 0.5 >= need.height
            let scrollsOrFits = need.height <= visible.height + 0.5 || pane.scroll.hasVerticalScroller
            let wideEnough = need.width <= visible.width + 0.5
            out[id] = tallEnough && scrollsOrFits && wideEnough
        }
        return out
    }

    /// QA: the window's content size, set as a drag of its edge would (and remembered, as the drag's end is).
    func qaResize(to size: NSSize) {
        guard let window else { return }
        // A drag stops at the minimum; setContentSize alone doesn't.
        window.setContentSize(NSSize(width: max(size.width, Self.minSize.width), height: max(size.height, Self.minSize.height)))
        windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
    }

    var qaContentSize: NSSize? { window.map { $0.contentRect(forFrameRect: $0.frame).size } }

    /// QA: back to the size of a first launch.
    func qaForgetSize() { window?.setContentSize(Self.defaultSize) }

    /// QA: the widths of the Favourites and Jumps lists, laid out in the Sidebar pane at the window's width.
    var qaListWidths: [CGFloat] {
        guard window != nil, let pane = panes["sidebar"] else { return [] }
        detail.layoutSubtreeIfNeeded()
        if pane.superview !== detail { pane.setFrameSize(detail.bounds.size) }
        pane.layoutSubtreeIfNeeded()
        return [favouritesTable, jumpsTable].compactMap { $0?.frame.width }
    }
}

/// An editable 2-column list with + and − buttons (and ↑ ↓ when `reorderable`): Favourites, Jumps and Folder Access
/// (`editable` false: rows change only through + and −).
/// Every edit hands the whole list to `onChange`; + asks `onAdd` (a folder chooser).
final class SettingsListTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [[String]] = [] { didSet { if !editing { table.reloadData() } } }
    var onChange: (([[String]]) -> Void)?
    var onAdd: (() -> Void)?
    private let table = NSTableView()
    private var editing = false
    private let removeButton: NSButton
    private var moveButtons: [NSButton] = []

    init(title: String, columns: [(String, CGFloat)], reorderable: Bool, editable: Bool = true) {
        removeButton = NSButton(title: "−", target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let heading = NSTextField(labelWithString: title + ":")
        for (i, (name, width)) in columns.enumerated() {
            let c = NSTableColumn(identifier: .init("c\(i)"))
            c.title = name
            c.width = width
            c.isEditable = editable
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(title)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // At least 400 wide; in a pane it stretches with the window (`SettingsWindowController.stretches`).
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 120).isActive = true

        let add = NSButton(title: "+", target: self, action: #selector(addRow(_:)))
        add.toolTip = "Add a folder…"
        removeButton.target = self
        removeButton.action = #selector(removeRow(_:))
        removeButton.toolTip = "Remove the selected row"
        var buttons = [add, removeButton]
        if reorderable {
            let up = NSButton(title: "↑", target: self, action: #selector(moveRowUp(_:)))
            up.toolTip = "Move up"
            let down = NSButton(title: "↓", target: self, action: #selector(moveRowDown(_:)))
            down.toolTip = "Move down"
            moveButtons = [up, down]
            buttons += moveButtons
        }
        for b in buttons { b.bezelStyle = .rounded }
        let bar = NSStackView(views: buttons)
        bar.spacing = Theme.Space.xs
        let stack = NSStackView(views: [heading, scroll, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateButtons()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The selected row, if any.
    var selectedRow: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }

    /// Selects a row as a click would.
    func select(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        updateButtons()
    }

    /// The new list, as an edit would leave it.
    func commit(_ new: [[String]]) {
        rows = new
        onChange?(new)
    }

    private func updateButtons() {
        let r = table.selectedRow
        removeButton.isEnabled = r >= 0
        if moveButtons.count == 2 {
            moveButtons[0].isEnabled = r > 0
            moveButtons[1].isEnabled = r >= 0 && r < rows.count - 1
        }
    }

    @objc private func addRow(_ sender: NSButton) { onAdd?() }

    @objc private func removeRow(_ sender: NSButton) {
        let r = table.selectedRow
        guard rows.indices.contains(r) else { return }
        var new = rows
        new.remove(at: r)
        commit(new)
        updateButtons()
    }

    private func move(by step: Int) {
        let r = table.selectedRow, to = r + step
        guard rows.indices.contains(r), rows.indices.contains(to) else { return }
        var new = rows
        new.swapAt(r, to)
        commit(new)
        table.selectRowIndexes(IndexSet(integer: to), byExtendingSelection: false)
        updateButtons()
    }

    @objc private func moveRowUp(_ sender: NSButton) { move(by: -1) }
    @objc private func moveRowDown(_ sender: NSButton) { move(by: 1) }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let id = tableColumn?.identifier.rawValue, let i = Int(id.dropFirst()), rows.indices.contains(row) else { return nil }
        return rows[row].indices.contains(i) ? rows[row][i] : ""
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard let id = tableColumn?.identifier.rawValue, let i = Int(id.dropFirst()), rows.indices.contains(row) else { return }
        var new = rows
        new[row][i] = (object as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        editing = true
        commit(new)
        editing = false
        // The list the settings kept (a bad jump letter is dropped), after the edit ends.
        DispatchQueue.main.async { tableView.reloadData() }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
}

/// 1 Settings pane: its rows in a vertical stack, inside a scroll view that fills the window.
final class SettingsPane: NSView {
    let stack: NSStackView
    let scroll: NSScrollView

    init(stack: NSStackView, scroll: NSScrollView) {
        self.stack = stack
        self.scroll = scroll
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A row of Settings' sections list: a rounded selection in the accent colour (grey when the window isn't key), with
/// the row's label and icon in white on it.
final class SettingsSectionRowView: NSTableRowView {
    override var isSelected: Bool { didSet { tint() } }
    override var isEmphasized: Bool { didSet { tint() } }

    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? Theme.accentFill : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Theme.Space.xs, dy: 1), xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        tint()
    }

    private func tint() {
        guard let cell = subviews.lazy.compactMap({ $0 as? NSTableCellView }).first else { return }
        let onAccent = isSelected && isEmphasized
        cell.textField?.textColor = onAccent ? .alternateSelectedControlTextColor : .labelColor
        cell.imageView?.contentTintColor = onAccent ? .alternateSelectedControlTextColor : .controlAccentColor
    }
}
