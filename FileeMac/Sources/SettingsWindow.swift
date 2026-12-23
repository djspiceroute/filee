import AppKit
import FileeCore
import UniformTypeIdentifiers

/// The Settings window (⌘,): 8 sections down the left with a search field on top, and 1 scrolling page per section
/// (item 35). The pages come from FileeCore's `SettingsCatalog`, which holds every setting's place, name and sentence;
/// `buildControls` gives each one its control, by the same id. Every control writes the same key the menus, the toolbar
/// and settings.json use: settings.json keys go through `AppDelegate.updateSettings`, the window layout (state.json)
/// through the active window's own commands, so a menu item and its Settings control never disagree.
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    /// The window while it is open, and for `keepFor` after: opening it again soon is instant. Then the window, its pages and
    /// their controls are dropped, so Settings costs memory only around its use; the next open makes it again, on the
    /// page and at the size it was left.
    private static var live: SettingsWindowController?
    static var shared: SettingsWindowController {
        if let live { return live }
        let made = SettingsWindowController()
        live = made
        return made
    }
    /// Whether there is a window now: a change elsewhere (Workspaces, the keys) doesn't build it just to refresh it.
    static var created: Bool { live != nil }
    /// The section shown when the window was last closed.
    private static var lastPane = "general"
    /// How long a closed window waits before it's dropped. QA drops it at once, so other steps' memory doesn't include it,
    /// except where a step sets this.
    static var keepFor: TimeInterval = QAHarness.isRunning ? 0 : 60
    /// Whether the other sections' pages are made ahead while the window is open (`warmNext`). QA: only where a step asks.
    static var warms = !QAHarness.isRunning
    /// For QA: the Settings windows alive. Dropping must free it.
    private(set) static var alive = 0

    /// The sections' list down the left: wide enough for a search result's place.
    static let sidebarWidth: CGFloat = 220
    /// The narrowest a page can be: the sentences (408 wide) plus its margins; the lists start at 400.
    static let paneMinWidth: CGFloat = 480
    /// The widest a sentence runs before it wraps.
    private static let textWidth: CGFloat = 408
    /// The narrowest and shortest Settings can be: the list and the narrowest page. Both scroll past that.
    static let minSize = NSSize(width: sidebarWidth + paneMinWidth, height: 240)
    /// The size a first open starts at (it fits a 1024 x 768 screen).
    static let defaultSize = NSSize(width: 820, height: 560)

    /// What a setting is set with.
    private enum Control {
        /// `set` returns the state the switch ends in (a question can be cancelled).
        case toggle(get: () -> Bool, set: (Bool) -> Bool)
        case picker(values: [String], titles: [String], get: () -> String, set: (String) -> Void)
        /// Whole numbers; set when the mouse button is let go, not on every step of a drag. `live`: at every new number.
        case slider(ClosedRange<Double>, live: Bool = false, get: () -> Double, set: (Double) -> Void)
        /// A few steps with a word at each end, set live while it's dragged. `name`: a step in words, for VoiceOver.
        case steps(ClosedRange<Int>, ends: (String, String), name: (Int) -> String, get: () -> Int, set: (Int) -> Void)
        case field(Choose?, get: () -> String, set: (String) -> Void)
        case buttons([(String, Selector)])
        /// A view of its own under the name; a list stretches with the window.
        case view(() -> NSView, stretches: Bool, refresh: () -> Void)
    }

    private var controls: [String: Control] = [:]
    /// The pages made so far: each is made when it's first shown (`page(for:)`), so a visit to 1 doesn't cost the memory of 8.
    private var pages: [String: SettingsPane] = [:]
    private var rows: [String: SettingsRow] = [:]
    /// The control itself, by setting: a switch, a menu, a slider or a field.
    private var inputs: [String: NSControl] = [:]
    private var captions: [String: NSTextField] = [:]
    private var sliderValues: [String: NSTextField] = [:]

    /// The line under the Window corners menu on a macOS where Square isn't tested; nil where it is.
    private var windowCornersNote: NSTextField?
    /// The line under Glass sidebar that names the macOS switch that keeps the sidebar solid; hidden without one.
    private var glassNote: NSTextField?
    private var sortByPopup: NSPopUpButton?
    private var sortOrderPopup: NSPopUpButton?
    private var columnChecks: [ListColumn: NSButton] = [:]
    private var favouritesTable: SettingsListTable?
    private var jumpsTable: SettingsListTable?
    /// Folder access: the granted folders.
    private var accessTable: SettingsListTable?
    /// Workspaces: the names, and what each holds. The names the rows came from, to match an edit by position.
    private var workspacesTable: SettingsListTable?
    private var workspaceRowNames: [String] = []
    /// Custom actions (actions.json): rows, findings from the live check, Undo record and status line.
    private var actionsTable: SettingsListTable?
    private var actionEntries: [ActionsEditor.Entry] = []
    private var actionRowFindings: [Int: [ActionCheck.Finding]] = [:]
    private var actionCheckGeneration = 0
    private var actionsFileError: String?
    /// The last change to actions.json. Not the window's own: Undo is still there when Settings is closed and opened again.
    private static var lastActionUndo: (previousText: String, writtenText: String)?
    private var actionStatusMessage = ""
    private var actionStatusIsError = false
    private var reloadingActions = false
    private let editActionButton = NSButton(title: "Edit…", target: nil, action: nil)
    private let editActionsFileButton = NSButton(title: "Edit actions.json…", target: nil, action: nil)
    private let actionsStatusIcon = NSImageView()
    private let actionsStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let actionsUndoButton = NSButton(title: "Undo", target: nil, action: nil)
    private static let actionsCheckQueue = DispatchQueue(label: "filee.settings-actions-check", qos: .utility)
    private let locationRows = NSStackView()
    /// The rows scroll once they pass `locationRowsMaxHeight`: many volumes and folders still fit the window.
    private let locationScroll = NSScrollView()
    private var locationScrollHeight: NSLayoutConstraint?
    private let locationRowsMaxHeight: CGFloat = 260

    // The list down the left: the 8 sections, or what the search field finds.
    private enum ListRow: Equatable { case section(String), result(String), nothing }
    private var listRows: [ListRow] = []
    private let sectionTable = SettingsSectionsTable()
    private let searchField = NSSearchField()
    /// Where the current page sits, right of the list.
    private let detail = NSView()
    /// The section shown now.
    private(set) var currentPane = "general"
    /// The last setting search or a menu went to.
    private(set) var lastSetting: String?
    /// The list is being rebuilt: its selection changes aren't the user's.
    private var reloading = false
    /// The wait of a closed window; showing it again cancels it.
    private var dropWork: DispatchWorkItem?

    private init() {
        let window = SettingsPanel(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        // Resizable (DJ, 21st December 2026): the list and every page scroll instead of clipping. The size the user
        // leaves it at is kept in state.json (`panelSizes.settings`).
        window.contentMinSize = Self.minSize
        super.init(window: window)
        Self.alive += 1
        window.delegate = self
        window.contentView = buildRoot()
        if let saved = AppDelegate.shared.panelSize("settings", min: Self.minSize, window: window) {
            window.setContentSize(saved)
        }
        buildControls()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshEnabled),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        currentPane = Self.lastPane
        reloadList()
    }

    deinit { Self.alive -= 1 }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the window, bringing it forward if already open, with every control from the live settings and OS state
    /// (another app, or Terminal, may have changed it while the window was closed).
    func show() { open(on: currentPane) }

    /// A new window has no page yet: it starts on `pane`, so opening it on 1 setting makes 1 page, not 2.
    private func open(on pane: String) {
        dropWork?.cancel()
        // The new page comes with live values: only pages made earlier need them again.
        refresh()
        showProblem(AppDelegate.shared.settingsProblem)
        if detail.subviews.isEmpty { showPane(pane) }
        let wasVisible = window?.isVisible == true
        if QAHarness.isRunning {
            // QA never takes the front.
            window?.orderFront(nil)
        } else {
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        if !wasVisible { window?.center() }
        warmSoon()
    }

    /// Under the title while settings.json has a mistake in it: no change is saved until it's fixed.
    func showProblem(_ problem: String?) {
        window?.subtitle = problem == nil ? "" : "Changes aren’t saved: settings.json has a mistake"
    }

    /// Opens Settings on 1 setting, by its id in `SettingsCatalog`: its page, scrolled to it, tinted for a moment (item 76).
    func show(setting id: String) {
        guard let place = SettingsCatalog.place(id) else { return show() }
        open(on: place.section.id)
        searchField.stringValue = ""
        reloadList()
        goTo(setting: id, focus: true)
    }

    /// This window or its sheet has the keyboard. The menus act on the browser window behind it, so meanwhile
    /// they are held to `commandsWhileEditing` (and none while its sheet is open): ⌘⌫ must not trash files behind it.
    private static var qaHasKeyboard = false

    static var hasKeyboard: Bool {
        guard created, let window = shared.window, window.isVisible else { return false }
        if QAHarness.isRunning { return qaHasKeyboard }
        // The Choose… panel is a sheet on the action's sheet, which is one on this window.
        var key = NSApp.keyWindow
        while let w = key {
            if w === window { return true }
            key = w.sheetParent
        }
        return false
    }

    static func blocks(_ command: String) -> Bool {
        guard hasKeyboard else { return false }
        // Next Pane's key is ⇥, which moves between the controls here.
        return shared.window?.attachedSheet != nil || command == "switchPane" || !AppDelegate.commandsWhileEditing.contains(command)
    }

    static func qaWithKeyboard<T>(_ body: () -> T) -> T {
        qaHasKeyboard = true
        defer { qaHasKeyboard = false }
        return body()
    }

    var canUndoAction: Bool { Self.lastActionUndo != nil && window?.attachedSheet == nil }
    func undoActionFromMenu() { if canUndoAction { _ = performActionUndo() } }

    /// An action half made in its sheet is never lost with the window: Save or Cancel first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.attachedSheet == nil
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        AppDelegate.shared.rememberPanelSize("settings", window.contentRect(forFrameRect: window.frame).size)
    }

    /// Closing drops the window and everything in it. What was being changed is kept first: words typed in a field, a
    /// colour picked a moment ago. The colour and font panels go too: they would change a window that is no more.
    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(commitColours), object: nil)
        if wells.contains(where: \.isActive) {
            wells.forEach { $0.deactivate() }
            NSColorPanel.shared.close()
        }
        commitColours()
        if fontTarget != nil {
            fontTarget = nil
            NSFontManager.shared.target = nil
            if NSFontPanel.sharedFontPanelExists { NSFontPanel.shared.close() }
        }
        Self.lastPane = currentPane
        // The green button's size too: `windowDidEndLiveResize` only hears of a drag.
        if let window, !window.styleMask.contains(.fullScreen) {
            let size = window.contentRect(forFrameRect: window.frame).size
            if size != AppDelegate.shared.panelSize("settings", min: Self.minSize, window: window) ?? Self.defaultSize {
                AppDelegate.shared.rememberPanelSize("settings", size)
            }
        }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(warmNext), object: nil)
        dropWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, Self.live === self, self.window?.isVisible != true else { return }
            Self.live = nil
            AppDelegate.shared.scheduleMemoryRelief()
        }
        dropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepFor, execute: work)
    }

    /// Makes the other sections' pages, 1 at a time, once the window is up: a click on any of them is then as quick as a
    /// second visit. `perform` waits for a quiet moment: never during a drag, a scroll or an open menu.
    private func warmSoon() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(warmNext), object: nil)
        guard Self.warms, pages.count < SettingsCatalog.sections.count else { return }
        perform(#selector(warmNext), with: nil, afterDelay: 0.15)
    }

    @objc private func warmNext() {
        guard window?.isVisible == true, let next = SettingsCatalog.sections.first(where: { pages[$0.id] == nil }),
              let pane = page(for: next.id) else { return }
        pane.setFrameSize(detail.bounds.size)
        pane.layoutSubtreeIfNeeded()
        warmSoon()
    }

    /// Settings can change behind the window's back (a menu item, a toolbar button, a drag of the
    /// sidebar edge, settings.json in an editor): coming back to it shows the live values.
    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    // MARK: The controls

    /// Each setting's control, by its id in `SettingsCatalog`.
    private func buildControls() {
        // General
        text("newTabPath", \.newTabPath, choose: .folder)
        picker("defaultView", [(ViewMode.list.rawValue, "List"), (ViewMode.columns.rawValue, "Columns"), (ViewMode.thumbnails.rawValue, "Thumbnails")],
               get: { Theme.settings.defaultView.rawValue },
               set: { v in AppDelegate.shared.updateSettings { $0.defaultView = ViewMode(rawValue: v) ?? $0.defaultView } })
        picker("revealInNewTab", [("false", "Use the active pane"), ("true", "Open a new tab")],
               get: { String(Theme.settings.revealInNewTab) }, set: { v in AppDelegate.shared.updateSettings { $0.revealInNewTab = v == "true" } })
        controls["defaultFileBrowser"] = .toggle(get: { FinderIntegration.isDefaultFileViewer() },
                                                 set: { FinderIntegration.setDefaultFileViewer($0); return $0 })
        controls["hideDesktop"] = .toggle(get: { FinderIntegration.isDesktopHidden() }, set: { Self.hideDesktop($0) })
        controls["quitFinderOnLaunch"] = .toggle(get: { Theme.settings.quitFinderOnLaunch },
                                                 set: { AppDelegate.shared.setQuitFinderOnLaunch($0); return $0 })
        controls["folderGrants"] = .view({ [unowned self] in self.accessEditor() }, stretches: true, refresh: { [weak self] in
            self?.accessTable?.rows = FolderGrants.shared.paths.map { [$0.abbreviatingHome] }
        })
        controls["settingsFile"] = .buttons([("Edit settings.json…", #selector(editSettingsFile(_:))),
                                             ("Show Settings Folder", #selector(revealSettingsFolder(_:)))])
        // Window
        layout("toolbarVisible", \.toolbarVisible, on: "toggleToolbar")
        toggle("toolbarLabels", \.toolbarLabels)
        layout("pathBarVisible", \.pathBarVisible, on: "togglePathBar")
        layout("previewVisible", \.previewVisible, on: "togglePreview")
        layout("transfersVisible", \.transfersVisible, on: "toggleTransfers")
        toggle("hideSingleTabBar", \.hideSingleTabBar)
        layout("dualPane", \.dualPane, on: "dualPane", off: "singlePane")
        toggle("activePaneEdge", \.activePaneEdge)
        toggle("dividerButtons", \.dividerButtons)
        toggle("driveBar", \.driveBar)
        controls["workspaces"] = .view({ [unowned self] in self.workspacesEditor() }, stretches: true, refresh: { [weak self] in self?.fillWorkspacesTable() })
        // Sidebar
        // Not the command: in a narrow window that folds the sidebar to its strip, or opens it, and leaves this choice alone.
        controls["sidebarVisible"] = .toggle(get: { AppDelegate.shared.activeWindow?.sidebarVisible ?? false }, set: { wanted in
            guard let w = AppDelegate.shared.activeWindow else { return false }
            w.setSidebar(shown: wanted)
            return wanted
        })
        let widths = BrowserWindowController.sidebarWidths
        controls["sidebarWidth"] = .slider(Double(widths.lowerBound)...Double(widths.upperBound),
                                           get: { Double(AppDelegate.shared.activeWindow?.sidebarWidth ?? widths.lowerBound) },
                                           set: { AppDelegate.shared.activeWindow?.setSidebarWidth(CGFloat($0)) })
        controls["sidebarFontSize"] = .slider(10...24, live: true, get: { Theme.settings.sidebarFontSize }, set: { AppDelegate.shared.setSidebarSize($0) })
        for (id, key) in [("sidebarLocations", \Settings.sidebarLocations), ("locationProviderIcons", \.locationProviderIcons),
                          ("sidebarRecent", \.sidebarRecent), ("sidebarTags", \.sidebarTags), ("sidebarWorkspaces", \.sidebarWorkspaces)] {
            toggle(id, key)
        }
        controls["favourites"] = .view({ [unowned self] in self.favouritesEditor() }, stretches: true, refresh: { [weak self] in
            self?.favouritesTable?.rows = Theme.settings.favourites.map { [$0.name, $0.path] }
        })
        // Look
        picker("theme", [("system", "Same as macOS"), ("light", "Light"), ("dark", "Dark")],
               get: { AppDelegate.shared.state.theme }, set: { AppDelegate.shared.setTheme($0) })
        controls["accentColour"] = .buttons([("Open macOS Appearance…", #selector(openAppearanceSettings(_:)))])
        picker("colourTheme", [("accent", "Accent colour"), ("location", "Colour of the place")], \.colourTheme)
        controls["locationColours"] = .view({ [unowned self] in self.locationColoursEditor() }, stretches: true, refresh: { [weak self] in self?.refreshColours() })
        picker("windowCorners", [("rounded", "Rounded"), ("square", "Square")], \.windowCorners)
        slider("cornerRadius", 0...10, \.cornerRadius)
        toggle("calmMotion", \.calmMotion)
        controls["glassSidebar"] = .toggle(get: { Theme.settings.glassSidebar }, set: { on in
            AppDelegate.shared.updateGlass { $0.glassSidebar = on }
            return on
        })
        controls["glassStrength"] = .steps(SidebarGlass.notches, ends: ("More see-through", "More solid"), name: SidebarGlass.name,
                                           get: { Theme.settings.glassStrength },
                                           set: { n in AppDelegate.shared.updateGlass { $0.glassStrength = n } })
        text("fontName", \.fontName, choose: .font)
        // The size drawn, zoom included.
        controls["fontSize"] = .slider(9...28, live: true, get: { Double(Theme.listSize) }, set: { AppDelegate.shared.setListSize($0) })
        text("uiFontName", \.uiFontName, choose: .font)
        picker("sizeUnitBase1000", [("true", "1 GB = 1,000 MB"), ("false", "1 GB = 1,024 MB")],
               get: { String(Theme.settings.sizeUnitBase1000) }, set: { v in AppDelegate.shared.updateSettings { $0.sizeUnitBase1000 = v == "true" } })
        toggle("sizeThreeDigits", \.sizeThreeDigits)
        toggle("newTodayMarker", \.newTodayMarker)
        picker("iconSet", [("phosphor", "Filee's own"), ("system", "Apple's (SF Symbols)")], \.iconSet)
        picker("iconWeight", [("auto", "Bold when small, regular when large"), ("regular", "Regular"), ("bold", "Bold")], \.iconWeight)
        toggle("duotoneSymbols", \.duotoneSymbols)
        toggle("menuIcons", \.menuIcons)
        slider("thumbnailSize", 64...384, \.thumbnailSize)
        // Browsing
        toggle("showHidden", \.showHidden)
        controls["columns"] = .view({ [unowned self] in self.columnsGrid() }, stretches: false, refresh: { [weak self] in
            for (c, b) in self?.columnChecks ?? [:] { b.state = Theme.settings.columns.contains(c.rawValue) ? .on : .off }
        })
        controls["sortBy"] = .view({ [unowned self] in self.sortByMenus() }, stretches: false, refresh: { [weak self] in
            let sort = Theme.settings.defaultSort
            self?.sortByPopup?.selectItem(at: BrowserWindowController.sortTitles.firstIndex { $0.0 == sort.key } ?? 0)
            self?.sortOrderPopup?.selectItem(at: sort.ascending ? 0 : 1)
        })
        picker("groupBy", GroupBy.allCases.map { ($0.rawValue, $0.title) }, \.groupBy)
        toggle("springLoadedFolders", \.springLoadedFolders)
        toggle("networkPreviews", \.networkPreviews)
        toggle("gitStatus", \.gitStatus)
        picker("searchScope", [("mac", "The whole Mac (its own disks)"), ("home", "My home folder"), ("folder", "The folder I search from")], \.searchScope)
        picker("searchEngine", [("spotlight", "Spotlight"), ("walk", "A slower look through every folder")], \.searchEngine)
        let limits = [1000, 2000, 5000, 10000, 20000]
        picker("searchLimit", limits.map { (String($0), "\($0.formatted()) results") },
               get: { String(limits.last { $0 <= Theme.settings.searchLimit } ?? limits[0]) },
               set: { v in AppDelegate.shared.updateSettings { $0.searchLimit = Int(v) ?? $0.searchLimit } })
        toggle("cloudBadges", \.cloudBadges)
        // Copies and moves
        picker("defaultConflictChoice", [("", "Always Ask"), (ConflictChoice.keepBoth.rawValue, "Keep Both"), (ConflictChoice.replace.rawValue, "Replace"),
                                         (ConflictChoice.skip.rawValue, "Skip"), (ConflictChoice.keepNewer.rawValue, "Keep Newer (folders: Merge)")],
               get: { Theme.settings.defaultConflictChoice?.rawValue ?? "" },
               set: { v in AppDelegate.shared.updateSettings { $0.defaultConflictChoice = ConflictChoice(rawValue: v) } })
        picker("verifyCopies", VerifyMode.allCases.map { ($0.rawValue, $0.title) }, \.verifyCopies)
        toggle("transferQueue", \.transferQueue)
        toggle("menuBarTransfers", \.menuBarTransfers)
        // Files and menus
        toggle("quickActions", \.quickActions)
        toggle("deleteImmediately", \.deleteImmediately)
        controls["actionsFile"] = .view({ [unowned self] in self.actionsEditor() }, stretches: true, refresh: { [weak self] in
            self?.actionsChanged()
        })
        toggle("openZipsInFilee", \.openZipsInFilee)
        text("terminalApp", \.terminalApp, choose: .app)
        // Tools and keys
        toggle("compareDates", \.compareDates)
        toggle("compareIgnoreCase", \.compareIgnoreCase)
        toggle("compareDifferencesOnly", \.compareDifferencesOnly)
        toggle("sizeSkipPrivateFolders", \.sizeSkipPrivateFolders)
        controls["sizeSkipFolders"] = .field(.addFolder, get: { Self.foldersText(Theme.settings.sizeSkipFolders) },
                                             set: { v in AppDelegate.shared.updateSettings { $0.sizeSkipFolders = Self.folders(v) } })
        controls["keybindings"] = .buttons([("Keyboard Shortcuts…", #selector(openKeyboardShortcuts(_:))),
                                            ("Edit keybindings.json…", #selector(editKeybindings(_:)))])
        controls["jumps"] = .view({ [unowned self] in self.jumpsEditor() }, stretches: true, refresh: { [weak self] in
            self?.jumpsTable?.rows = Theme.settings.jumps.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        })
        toggle("vimKeys", \.vimKeys)
    }

    private func toggle(_ id: String, _ key: WritableKeyPath<Settings, Bool>) {
        controls[id] = .toggle(get: { Theme.settings[keyPath: key] }, set: { on in
            AppDelegate.shared.updateSettings { $0[keyPath: key] = on }
            // Not `on`: a settings.json with a mistake in it takes no change.
            return Theme.settings[keyPath: key]
        })
    }

    /// The active window's layout (state.json): the switch runs the window's own command, so the menus follow.
    private func layout(_ id: String, _ key: KeyPath<BrowserWindowController, Bool>, on: String, off: String? = nil) {
        controls[id] = .toggle(get: { AppDelegate.shared.activeWindow?[keyPath: key] ?? false }, set: { wanted in
            guard let w = AppDelegate.shared.activeWindow else { return false }
            if w[keyPath: key] != wanted { _ = w.perform(wanted ? on : off ?? on) }
            return wanted
        })
    }

    private func picker(_ id: String, _ choices: [(String, String)], _ key: WritableKeyPath<Settings, String>) {
        picker(id, choices, get: { Theme.settings[keyPath: key] }, set: { v in AppDelegate.shared.updateSettings { $0[keyPath: key] = v } })
    }

    private func picker(_ id: String, _ choices: [(String, String)], get: @escaping () -> String, set: @escaping (String) -> Void) {
        controls[id] = .picker(values: choices.map(\.0), titles: choices.map(\.1), get: get, set: set)
    }

    private func slider(_ id: String, _ range: ClosedRange<Double>, _ key: WritableKeyPath<Settings, Double>) {
        controls[id] = .slider(range, get: { Theme.settings[keyPath: key] }, set: { v in AppDelegate.shared.updateSettings { $0[keyPath: key] = v } })
    }

    private func text(_ id: String, _ key: WritableKeyPath<Settings, String>, choose: Choose) {
        controls[id] = .field(choose, get: { Theme.settings[keyPath: key] }, set: { v in AppDelegate.shared.updateSettings { $0[keyPath: key] = v } })
    }

    // MARK: Refresh

    /// Every control on the pages made so far, from the live settings, state and OS values.
    func refresh() {
        for id in rows.keys { refresh(id) }
        refreshEnabled()
    }

    private func refresh(_ id: String) {
        switch controls[id] {
        case .toggle(let get, _): (inputs[id] as? NSSwitch)?.state = get() ? .on : .off
        case .picker(let values, _, let get, _): (inputs[id] as? NSPopUpButton)?.selectItem(at: values.firstIndex(of: get()) ?? 0)
        case .slider(_, _, let get, _):
            inputs[id]?.doubleValue = get()
            sliderValues[id]?.stringValue = "\(Int(get().rounded()))"
        case .steps(_, _, let name, let get, _):
            inputs[id]?.integerValue = get()
            sliderValues[id]?.stringValue = name(get())
        case .field(_, let get, _):
            // Not while it's being typed in: a change elsewhere would take the words away.
            if let f = inputs[id], f.currentEditor() == nil { f.stringValue = get() }
        case .view(_, _, let refresh): refresh()
        case .buttons, nil: break
        }
    }

    /// Settings that only mean something with another one on.
    @objc private func refreshEnabled() {
        let own = Theme.settings.iconSet != "system"
        inputs["iconWeight"]?.isEnabled = own
        inputs["duotoneSymbols"]?.isEnabled = own
        inputs["locationProviderIcons"]?.isEnabled = Theme.settings.sidebarLocations
        let solid = SidebarPanel.macSolid, glass = Theme.settings.glassSidebar
        rows["glassStrength"]?.isHidden = !glass || solid != nil
        glassNote?.stringValue = solid.map { "The sidebar is solid now, because macOS's \($0) is on." } ?? ""
        glassNote?.isHidden = !glass || solid == nil
    }

    /// The keys changed (Keyboard Shortcuts, keybindings.json): the sentences name them as they are now.
    func keysChanged() {
        for (id, label) in captions {
            guard let item = SettingsCatalog.place(id)?.item else { continue }
            label.stringValue = Self.sentence(item)
            inputs[id]?.setAccessibilityHelp(label.stringValue)
        }
    }

    private static func sentence(_ item: SettingsCatalog.Item) -> String {
        SettingsCatalog.text(item.caption) { Keymap.shared.binding(for: $0)?.symbols }
    }

    /// The words of a control (a menu's choices, a button's title), for search: its page may not be made yet.
    private func words(of id: String) -> String {
        switch controls[id] {
        case .picker(_, let titles, _, _): return titles.joined(separator: " ")
        case .buttons(let list): return list.map(\.0).joined(separator: " ")
        case .view where id == "actionsFile": return "Add Edit Remove"
        case .view where id == "columns": return ListColumn.allCases.map(\.title).joined(separator: " ")
        case .view where id == "sortBy": return (BrowserWindowController.sortTitles.map(\.1) + Self.sortDirections).joined(separator: " ")
        default: return ""
        }
    }

    // MARK: Pages

    /// A section's page, made the first time it's asked for, with the live values in its controls.
    private func page(for id: String) -> SettingsPane? {
        if let made = pages[id] { return made }
        guard let section = SettingsCatalog.sections.first(where: { $0.id == id }) else { return nil }
        let new = page(section)
        pages[id] = new
        for item in section.groups.flatMap(\.items) { refresh(item.id) }
        refreshEnabled()
        return new
    }

    /// 1 section's page: its name, then each group's heading and settings.
    private func page(_ section: SettingsCatalog.Section) -> SettingsPane {
        let heading = NSTextField(labelWithString: section.title)
        heading.font = Theme.system(.title, weight: .bold)
        let stack = NSStackView(views: [heading])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.l
        stack.edgeInsets = NSEdgeInsets(top: Theme.Space.xl, left: Theme.Space.xl, bottom: Theme.Space.xl, right: Theme.Space.xl)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, group) in section.groups.enumerated() {
            // More room above a group's heading than between its settings.
            if i > 0, let last = stack.arrangedSubviews.last { stack.setCustomSpacing(Theme.Space.xl + Theme.Space.s, after: last) }
            let title = NSTextField(labelWithString: group.title)
            title.font = Theme.system(.control, weight: .bold)
            stack.addArrangedSubview(title)
            stack.setCustomSpacing(Theme.Space.m, after: title)
            for item in group.items {
                guard let control = controls[item.id] else { continue }
                let row = settingRow(item, control)
                rows[item.id] = row
                stack.addArrangedSubview(row)
                // Lists stretch with the window; the rest keeps its width.
                if case .view(_, true, _) = control {
                    row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
                }
            }
        }
        // The page scrolls when the window is shorter than it: nothing is ever cut off.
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

    /// 1 setting: its name and control, and its sentence under them.
    private func settingRow(_ item: SettingsCatalog.Item, _ control: Control) -> SettingsRow {
        let id = NSUserInterfaceItemIdentifier(item.id)
        let caption = captionLabel(Self.sentence(item))
        captions[item.id] = caption
        func line(_ views: [NSView]) -> NSStackView {
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.spacing = Theme.Space.s
            return row
        }
        func input(_ c: NSControl, _ action: Selector) {
            c.identifier = id
            c.target = self
            c.action = action
            c.setAccessibilityLabel(item.title)
            c.setAccessibilityHelp(caption.stringValue)
            inputs[item.id] = c
        }
        let name = NSTextField(labelWithString: item.title)
        let named = NSTextField(labelWithString: item.title + ":")
        var views: [NSView]
        var stretched: NSView?
        switch control {
        case .toggle:
            let s = NSSwitch()
            input(s, #selector(switched(_:)))
            views = [line([s, name]), caption]
            if item.id == "glassSidebar" {
                let note = captionLabel("")
                glassNote = note
                views.append(note)
            }
        case .picker(_, let titles, _, _):
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.addItems(withTitles: titles)
            input(p, #selector(picked(_:)))
            views = [line([named, p]), caption]
            if item.id == "windowCorners", let note = greyOutSquare(p) { views.append(note) }
        case .slider(let range, let live, let get, _):
            let s = NSSlider(value: get(), minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
            s.isContinuous = live
            s.translatesAutoresizingMaskIntoConstraints = false
            s.widthAnchor.constraint(equalToConstant: 180).isActive = true
            input(s, #selector(slid(_:)))
            let value = NSTextField(labelWithString: "")
            value.translatesAutoresizingMaskIntoConstraints = false
            value.widthAnchor.constraint(equalToConstant: 32).isActive = true
            sliderValues[item.id] = value
            views = [line([named, s, value]), caption]
        case .steps(let range, let ends, let name, let get, _):
            let s = StepSlider(value: Double(get()), minValue: Double(range.lowerBound), maxValue: Double(range.upperBound), target: nil, action: nil)
            s.name = name
            s.numberOfTickMarks = range.count
            s.allowsTickMarkValuesOnly = true
            s.isContinuous = true
            s.translatesAutoresizingMaskIntoConstraints = false
            s.widthAnchor.constraint(equalToConstant: 180).isActive = true
            input(s, #selector(stepped(_:)))
            // The step in words, on the name's line: it can't move the slider or widen the row. VoiceOver has it from the slider.
            let step = NSTextField(labelWithString: name(get()))
            step.textColor = Theme.fg2
            step.setAccessibilityElement(false)
            sliderValues[item.id] = step
            // The slider with its 2 ends under the name: beside it they wouldn't fit the smallest window.
            views = [line([named, step]), line([captionLabel(ends.0), s, captionLabel(ends.1)]), caption]
        case .field(let kind, _, _):
            let f = NSTextField(string: "")
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: 180).isActive = true
            input(f, #selector(typed(_:)))
            var parts: [NSView] = [named, f]
            if let kind {
                let b = ClosureButton(symbol: "ellipsis", tip: "Choose…") { [weak self, weak f] in
                    if let self, let f { self.choose(kind, for: f) }
                }
                b.title = "Choose…"
                b.setAccessibilityLabel("Choose " + item.title)
                b.imagePosition = .noImage
                b.isBordered = true
                b.bezelStyle = .rounded
                parts.append(b)
            }
            views = [line(parts), caption]
        case .buttons(let list):
            let buttons = list.map { title, action -> NSButton in
                let b = NSButton(title: title, target: self, action: action)
                b.bezelStyle = .rounded
                return b
            }
            views = [name, caption, line(buttons)]
        case .view(let make, let stretches, _):
            let v = make()
            views = [name, caption, v]
            if stretches { stretched = v }
        }
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Theme.Space.xs
        // Room between the sentence and what sits under it.
        if views.last !== caption, !["windowCorners", "glassSidebar"].contains(item.id) { column.setCustomSpacing(Theme.Space.s, after: caption) }
        if let stretched { stretched.trailingAnchor.constraint(equalTo: column.trailingAnchor).isActive = true }
        return SettingsRow(column)
    }

    private func captionLabel(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.textColor = Theme.muted
        l.font = Theme.system(.caption)
        l.preferredMaxLayoutWidth = Self.textWidth
        // Not selectable: a sentence isn't a stop for the Tab key.
        l.isSelectable = false
        return l
    }

    /// On a macOS the square-corner override isn't tested on (or can't work on), Square is greyed and a line under the
    /// menu says why; the setting itself is kept for a Mac where it works.
    private func greyOutSquare(_ popup: NSPopUpButton) -> NSView? {
        guard let note = WindowCorners.unavailableNote else { return nil }
        popup.autoenablesItems = false
        popup.item(at: 1)?.isEnabled = false
        popup.item(at: 1)?.toolTip = note
        popup.toolTip = note
        let line = captionLabel(note)
        windowCornersNote = line
        return line
    }

    // MARK: A control changed

    @objc private func switched(_ sender: NSSwitch) {
        guard let id = sender.identifier?.rawValue, case .toggle(_, let set)? = controls[id] else { return }
        sender.state = set(sender.state == .on) ? .on : .off
        refreshEnabled()
    }

    @objc private func picked(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue, case .picker(let values, _, _, let set)? = controls[id],
              values.indices.contains(sender.indexOfSelectedItem) else { return }
        set(values[sender.indexOfSelectedItem])
        refreshEnabled()
        if id == "colourTheme" { refreshColours() }
    }

    /// ⌘+, ⌘- or ⌘0 while Settings is open.
    func listSizeChanged() { refresh("fontSize") }

    /// The number a live slider was moved to last, until it is set.
    private var moved: [String: Double] = [:]

    /// Sent for every move of a drag: only a new number counts. It shows at once; the change itself comes right after, for the
    /// newest number, so a change slower than the mouse skips numbers and never lags behind.
    private func slidLive(_ sender: NSSlider, _ id: String, _ get: @escaping () -> Double, _ set: @escaping (Double) -> Void) {
        let n = sender.doubleValue.rounded()
        // A zoomed size can be past the slider's end: a click on the knob there isn't a new number.
        let now = moved[id] ?? min(max(get().rounded(), sender.minValue), sender.maxValue)
        sender.doubleValue = n
        guard n != now else { return }
        let waiting = moved[id] != nil
        moved[id] = n
        sliderValues[id]?.stringValue = "\(Int(n))"
        sliderValues[id]?.displayIfNeeded()
        CATransaction.flush()
        guard !waiting else { return }
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            if let last = self?.moved.removeValue(forKey: id) { set(last) }
        }, forMode: .common)
    }

    @objc private func slid(_ sender: NSSlider) {
        guard let id = sender.identifier?.rawValue, case .slider(_, let live, let get, let set)? = controls[id] else { return }
        if live { return slidLive(sender, id, get, set) }
        sender.doubleValue = sender.doubleValue.rounded()
        sliderValues[id]?.stringValue = "\(Int(sender.doubleValue))"
        set(sender.doubleValue)
    }

    /// Sent for every move of a drag: only a new step counts.
    @objc private func stepped(_ sender: NSSlider) {
        guard let id = sender.identifier?.rawValue, case .steps(_, _, let name, let get, let set)? = controls[id] else { return }
        let step = Int(sender.doubleValue.rounded())
        sliderValues[id]?.stringValue = name(step)
        if step != get() { set(step) }
    }

    /// ↩, or the focus leaving the field: a field left as it was writes nothing.
    @objc private func typed(_ sender: NSTextField) {
        guard let id = sender.identifier?.rawValue, case .field(_, let get, let set)? = controls[id] else { return }
        if sender.stringValue != get() { set(sender.stringValue) }
        sender.stringValue = get()
    }

    private static func hideDesktop(_ on: Bool) -> Bool {
        if on {
            let alert = NSAlert()
            alert.messageText = "Hide Finder's desktop icons?"
            alert.informativeText = "This quits and reopens Finder. Any open Finder windows will close."
            alert.addButton(withTitle: "Hide Desktop")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        FinderIntegration.setDesktopHidden(on)
        return on
    }

    @objc private func editSettingsFile(_ sender: Any?) { AppDelegate.shared.openConfig(AppDelegate.shared.config.settingsURL) }
    @objc private func revealSettingsFolder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([AppDelegate.shared.config.settingsURL])
    }
    @objc private func editActions(_ sender: Any?) { AppDelegate.shared.openConfig(AppDelegate.shared.config.actionsURL) }
    @objc private func editKeybindings(_ sender: Any?) { AppDelegate.shared.openConfig(AppDelegate.shared.config.keybindingsURL) }
    @objc private func openKeyboardShortcuts(_ sender: Any?) { KeyboardShortcutsWindowController.shared.show() }
    @objc private func openPrivacySettings(_ sender: Any?) { FolderGrants.openPrivacySettings() }
    @objc private func openAppearanceSettings(_ sender: Any?) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension") { NSWorkspace.shared.open(u) }
    }

    /// The skip list in 1 field: folders apart by ";" (a path can hold a comma; ";" is rare in names).
    static func folders(_ text: String) -> [String] {
        text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func foldersText(_ list: [String]) -> String { list.joined(separator: "; ") }

    // MARK: Columns and sort

    /// The list view's columns (settings.json `columns`), as checkboxes: the same list the header's
    /// right-click menu shows. Name always shows.
    private func columnsGrid() -> NSView {
        let grid = NSGridView(numberOfColumns: 4, rows: 0)
        grid.rowSpacing = 6
        grid.columnSpacing = 14
        var row: [NSView] = []
        for c in ListColumn.allCases where c != .name {
            let b = NSButton(checkboxWithTitle: c.title, target: self, action: #selector(toggleListColumn(_:)))
            b.identifier = NSUserInterfaceItemIdentifier("column." + c.rawValue)
            columnChecks[c] = b
            row.append(b)
            if row.count == 4 { grid.addRow(with: row); row = [] }
        }
        if !row.isEmpty { grid.addRow(with: row + Array(repeating: NSGridCell.emptyContentView, count: 4 - row.count)) }
        // Each column as wide as its widest box: the row's sentence is wider than the grid, and the grid gave that room to any column.
        for i in 0..<grid.numberOfColumns {
            let column = grid.column(at: i)
            column.width = (0..<column.numberOfCells).compactMap { column.cell(at: $0).contentView?.fittingSize.width }.max() ?? 0
        }
        return grid
    }

    @objc private func toggleListColumn(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "column.", with: "") else { return }
        var cols = Theme.settings.columns
        if sender.state == .on { if !cols.contains(id) { cols.append(id) } } else { cols.removeAll { $0 == id } }
        AppDelegate.shared.saveColumns(cols)
    }

    private static let sortDirections = ["Ascending", "Descending"]

    /// Sort folders by: a key and its direction (roadmap item 39).
    private func sortByMenus() -> NSView {
        let key = NSPopUpButton(frame: .zero, pullsDown: false)
        for (_, title) in BrowserWindowController.sortTitles { key.addItem(withTitle: title) }
        key.target = self
        key.action = #selector(changeSortKey(_:))
        let order = NSPopUpButton(frame: .zero, pullsDown: false)
        order.addItems(withTitles: Self.sortDirections)
        order.target = self
        order.action = #selector(changeSortOrder(_:))
        key.setAccessibilityLabel("Sort folders by")
        order.setAccessibilityLabel("Sort direction")
        sortByPopup = key
        sortOrderPopup = order
        let row = NSStackView(views: [key, order])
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

    // MARK: Lists

    private func favouritesEditor() -> NSView {
        let t = SettingsListTable(title: "Favourites", columns: [("Name", 130), ("Folder", 260)], reorderable: true)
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
        return t
    }

    private func jumpsEditor() -> NSView {
        let t = SettingsListTable(title: "Jumps", columns: [("Letter", 60), ("Folder", 330)], reorderable: false)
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
        jumpsTable = t
        return t
    }

    /// Folder Access: the folders granted with Grant Access… (FolderGrants), 1 per row, not edited in place.
    private func accessEditor() -> NSView {
        let t = SettingsListTable(title: "Folders Filee may open", columns: [("Folder", 400)], reorderable: false, editable: false)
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
        return withButton(t, "Open Privacy Settings", #selector(openPrivacySettings(_:)))
    }

    /// Workspaces: name (renamed in place) and what it holds; + saves the front window, ↑ ↓ order, − deletes.
    private func workspacesEditor() -> NSView {
        let t = SettingsListTable(title: "Saved workspaces", columns: [("Name", 220), ("Holds", 180)], reorderable: true, readOnlyColumns: [1])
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
        workspacesTable = t
        return withButton(t, "Open Selected Workspace", #selector(openSelectedWorkspace(_:)))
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

    /// A list with 1 button under it; the list keeps stretching.
    private func withButton(_ list: SettingsListTable, _ title: String, _ action: Selector) -> NSView {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        let stack = NSStackView(views: [list, b])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.s
        list.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        return stack
    }

    /// QA: the names Settings lists.
    var qaWorkspaceRows: [String] {
        qaMake("workspaces")
        return workspacesTable?.rows.map { $0.first ?? "" } ?? []
    }
    /// QA: the line under the Window corners menu.
    var qaCornersLine: String? {
        qaMake("windowCorners")
        return windowCornersNote?.stringValue
    }
    /// QA: a row selected as a click would, then Open Selected Workspace.
    func qaOpenWorkspaceRow(_ index: Int) -> Bool {
        guard let t = workspacesTable, workspaceRowNames.indices.contains(index) else { return false }
        t.select(index)
        openSelectedWorkspace(nil)
        return true
    }
    /// QA: + as a click.
    func qaAddWorkspace() { workspacesTable?.onAdd?() }

    // MARK: Custom actions (actions.json)

    private func actionsEditor() -> NSView {
        let t = SettingsListTable(
            title: "Your own actions",
            columns: [("Name", 160), ("Shows for", 150), ("Key", 80)],
            reorderable: false,
            editable: false,
            addToolTip: "Add an action…"
        )
        t.onAdd = { [weak self] in self?.addActionClicked() }
        t.onOpen = { [weak self] in self?.editSelectedAction() }
        t.onRemove = { [weak self] row in self?.removeAction(at: row) }
        t.onSelectionChange = { [weak self] _ in
            guard let self, !self.reloadingActions else { return }
            self.actionStatusMessage = ""
            self.actionStatusIsError = false
            self.updateActionsStatus()
        }
        t.rowToolTip = { [weak self] row in self?.actionToolTip(for: row) }
        actionsTable = t

        editActionButton.target = self
        editActionButton.action = #selector(editSelectedActionClicked(_:))
        editActionButton.bezelStyle = .rounded
        editActionButton.setAccessibilityLabel("Edit selected action")

        editActionsFileButton.target = self
        editActionsFileButton.action = #selector(editActions(_:))
        editActionsFileButton.bezelStyle = .rounded
        editActionsFileButton.setAccessibilityLabel("Edit actions.json")

        let buttons = NSStackView(views: [editActionButton, editActionsFileButton])
        buttons.orientation = .horizontal
        buttons.spacing = Theme.Space.s

        actionsStatusIcon.skippedByVoiceOver()
        actionsStatusIcon.translatesAutoresizingMaskIntoConstraints = false
        actionsStatusIcon.widthAnchor.constraint(equalToConstant: 13).isActive = true
        actionsStatusIcon.heightAnchor.constraint(equalToConstant: 13).isActive = true
        actionsStatusIcon.isHidden = true

        actionsStatusLabel.font = Theme.system(.caption)
        actionsStatusLabel.textColor = Theme.muted
        actionsStatusLabel.isSelectable = false
        actionsStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionsUndoButton.target = self
        actionsUndoButton.action = #selector(undoActionClicked(_:))
        actionsUndoButton.bezelStyle = .rounded
        actionsUndoButton.controlSize = .small
        actionsUndoButton.isHidden = true
        actionsUndoButton.setAccessibilityLabel("Undo action change")

        let statusRow = NSStackView(views: [actionsStatusIcon, actionsStatusLabel, NSView(), actionsUndoButton])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = Theme.Space.xs

        let stack = NSStackView(views: [t, buttons, statusRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.s
        t.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        statusRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        return stack
    }

    func actionsChanged() {
        // Its page isn't made yet: it reads the file when it is.
        guard actionsTable != nil else { return }
        reloadingActions = true
        defer { reloadingActions = false }
        guard let text = try? ActionsFile.read() else {
            actionEntries = []
            actionRowFindings = [:]
            actionsFileError = "actions.json can't be read."
            actionsTable?.rows = []
            updateActionsStatus()
            return
        }

        let previousSelectedName = actionsTable?.selectedRow.flatMap {
            actionEntries.indices.contains($0) ? actionEntries[$0].action.name : nil
        }

        do {
            actionEntries = try ActionsEditor.load(text)
            actionsFileError = nil
        } catch {
            actionEntries = []
            actionRowFindings = [:]
            actionsFileError = error.localizedDescription
            actionsTable?.rows = []
            updateActionsStatus()
            return
        }

        let rows = actionEntries.map { entry -> [String] in
            let a = entry.action
            let showsFor: String
            if a.extensions.isEmpty {
                showsFor = "All files and folders"
            } else if a.extensions == ["/"] {
                showsFor = "Folders"
            } else {
                showsFor = a.extensions.map { $0 == "/" ? "Folders" : $0 }.joined(separator: ", ")
            }
            let keyText = a.keyPresses?.map(\.symbols).joined(separator: " ") ?? a.key ?? ""
            return [a.name, showsFor, keyText]
        }
        actionsTable?.rows = rows
        if let previousSelectedName, let i = actionEntries.firstIndex(where: { $0.action.name == previousSelectedName }) {
            actionsTable?.select(i)
        }
        updateActionsStatus()
        checkActionRowsInBackground(actionEntries)
    }

    private func checkActionRowsInBackground(_ entries: [ActionsEditor.Entry]) {
        actionCheckGeneration += 1
        let gen = actionCheckGeneration
        let all = entries.map(\.action)
        let bindings = Keymap.shared.bindings
        let defaults = CommandCatalog.defaultBindings
        Self.actionsCheckQueue.async { [weak self] in
            var found: [Int: [ActionCheck.Finding]] = [:]
            for (i, entry) in entries.enumerated() {
                let others = all.enumerated().compactMap { $0.offset == i ? nil : $0.element }
                let draft = ActionCheck.draft(from: entry.action)
                let res = ActionCheck.check(
                    draft: draft,
                    original: entry.action,
                    otherActions: others,
                    bindings: bindings,
                    defaults: defaults,
                    commandTitle: { CommandCatalog.title($0.command, args: $0.args) },
                    fileInfo: ActionCheck.defaultFileInfo,
                    find: ActionCheck.defaultFind
                )
                if !res.findings.isEmpty { found[i] = res.findings }
            }
            DispatchQueue.main.async {
                guard let self, self.actionCheckGeneration == gen else { return }
                self.actionRowFindings = found
                self.updateActionsStatus()
            }
        }
    }

    private func actionToolTip(for row: Int) -> String? {
        guard let findings = actionRowFindings[row], !findings.isEmpty else { return nil }
        return findings.map { ($0.level == .error ? "Error: " : "Warning: ") + $0.text }.joined(separator: "\n")
    }

    private func setActionStatus(_ text: String, error: Bool = false) {
        actionStatusMessage = text
        actionStatusIsError = error
        updateActionsStatus()
    }

    private func updateActionsStatus() {
        let invalid = actionsFileError != nil
        actionsTable?.addEnabled = !invalid
        let sel = actionsTable?.selectedRow
        let hasSel = sel.map { actionEntries.indices.contains($0) } ?? false
        editActionButton.isEnabled = !invalid && hasSel
        actionsUndoButton.isHidden = Self.lastActionUndo == nil

        if let err = actionsFileError {
            actionsStatusIcon.image = Icons.symbol("xmark.circle", size: 13)
            actionsStatusIcon.contentTintColor = Theme.dangerText
            actionsStatusIcon.isHidden = false
            actionsStatusLabel.stringValue = err
            actionsStatusLabel.textColor = Theme.dangerText
        } else if !actionStatusMessage.isEmpty {
            actionsStatusIcon.image = actionStatusIsError ? Icons.symbol("xmark.circle", size: 13) : nil
            actionsStatusIcon.contentTintColor = Theme.dangerText
            actionsStatusIcon.isHidden = !actionStatusIsError
            actionsStatusLabel.stringValue = actionStatusMessage
            actionsStatusLabel.textColor = actionStatusIsError ? Theme.dangerText : Theme.fg2
        } else if let sel, let first = actionRowFindings[sel]?.first {
            let isError = first.level == .error
            actionsStatusIcon.image = Icons.symbol(isError ? "xmark.circle" : "exclamationmark.triangle", size: 13)
            actionsStatusIcon.contentTintColor = isError ? Theme.dangerText : Theme.muted
            actionsStatusIcon.isHidden = false
            actionsStatusLabel.stringValue = (isError ? "Error: " : "Warning: ") + first.text
            actionsStatusLabel.textColor = isError ? Theme.dangerText : Theme.muted
        } else {
            actionsStatusIcon.isHidden = true
            actionsStatusLabel.stringValue = ""
        }
    }

    @objc private func editSelectedActionClicked(_ sender: Any?) { editSelectedAction() }

    private func addActionClicked() {
        actionsChanged()
        openActionSheet(nil)
    }

    private func editSelectedAction() {
        guard let row = actionsTable?.selectedRow, actionEntries.indices.contains(row) else { return }
        openActionSheet(actionEntries[row])
    }

    /// The sheet for 1 action, or for a new one. Its Save selects the action here and arms Undo.
    private func openActionSheet(_ entry: ActionsEditor.Entry?) {
        guard actionsFileError == nil, let window else { return }
        ActionSheet.show(on: window, index: entry?.index, original: entry?.action,
                         allActions: actionEntries.map(\.action)) { [weak self] name, message, previous, written in
            guard let self else { return }
            Self.lastActionUndo = (previousText: previous, writtenText: written)
            if let row = self.actionEntries.firstIndex(where: { $0.action.name == name }) { self.actionsTable?.select(row) }
            self.setActionStatus(message)
        }
    }

    /// Opens Settings at `actionsFile` and presents the edit sheet for the named action (from Keyboard Shortcuts).
    func editAction(named name: String) {
        show(setting: "actionsFile")
        actionsChanged()
        guard actionsFileError == nil,
              let row = actionEntries.firstIndex(where: { $0.action.name == name }) else { return }
        actionsTable?.select(row)
        editSelectedAction()
    }

    private func removeAction(at row: Int) {
        guard actionsFileError == nil, actionEntries.indices.contains(row) else { return }
        let entry = actionEntries[row]
        do {
            guard !OperationCenter.shared.readOnly else { throw ActionsFile.Problem.readOnly }
            let previous = try ActionsFile.read()
            let new = try ActionsEditor.remove(at: entry.index, original: entry.action, in: previous)
            try ActionsFile.write(new, over: previous)
            Self.lastActionUndo = (previousText: previous, writtenText: new)
            setActionStatus("Removed “\(entry.action.name)”")
        } catch {
            setActionStatus(error.localizedDescription, error: true)
            NSSound.beep()
        }
    }

    @objc private func undoActionClicked(_ sender: Any?) {
        performActionUndo()
    }

    @discardableResult
    private func performActionUndo() -> Bool {
        guard let u = Self.lastActionUndo else { return false }
        do {
            guard try ActionsFile.read() == u.writtenText else {
                Self.lastActionUndo = nil
                setActionStatus("Can't undo: actions.json changed outside this window.", error: true)
                return false
            }
            try ActionsFile.write(u.previousText, over: u.writtenText)
        } catch {
            setActionStatus(error.localizedDescription, error: true)
            NSSound.beep()
            return false
        }
        Self.lastActionUndo = nil
        setActionStatus("Undid the last action change.")
        return true
    }

    // QA helpers for custom actions
    var qaActionRows: [[String]] {
        qaMake("actionsFile")
        return actionsTable?.rows ?? []
    }
    var qaActionStatus: String { actionsStatusLabel.stringValue }
    var qaActionAddEnabled: Bool { actionsTable?.addEnabled ?? false }
    var qaActionEditEnabled: Bool { editActionButton.isEnabled }
    var qaActionCanUndo: Bool { Self.lastActionUndo != nil }

    /// As +, or as Edit… on the action's row; `viaShortcuts` as Edit Action… in Keyboard Shortcuts.
    func qaOpenActionSheet(named name: String?, viaShortcuts: Bool = false) -> Bool {
        guard qaShow(pane: "files/actionsFile") != nil else { return false }
        if viaShortcuts, let name {
            editAction(named: name)
        } else if let name {
            actionsChanged()
            guard let row = actionEntries.firstIndex(where: { $0.action.name == name }) else { return false }
            actionsTable?.select(row)
            editSelectedAction()
        } else {
            actionsTable?.onAdd?()
        }
        return ActionSheet.current != nil
    }

    func qaRemoveAction(named name: String) -> Bool {
        qaMake("actionsFile")
        actionsChanged()
        guard let row = actionEntries.firstIndex(where: { $0.action.name == name }) else { return false }
        removeAction(at: row)
        return true
    }

    func qaUndoAction() -> Bool { performActionUndo() }

    func qaSendKey(_ event: NSEvent) -> String {
        guard let window else { return "" }
        let target = window.attachedSheet ?? window
        return Self.qaWithKeyboard {
            if Keymap.shared.handle(event, in: target) { return "keymap" }
            if target.performKeyEquivalent(with: event) { return "window" }
            let menuEvent: NSEvent
            if event.keyCode == 51 {
                menuEvent = NSEvent.keyEvent(
                    with: event.type, location: .zero, modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                    characters: "\u{8}", charactersIgnoringModifiers: "\u{8}",
                    isARepeat: false, keyCode: event.keyCode
                ) ?? event
            } else {
                menuEvent = event
            }
            if NSApp.mainMenu?.performKeyEquivalent(with: menuEvent) == true { return "menu" }
            target.sendEvent(event)
            return "view"
        }
    }

    /// What a field's Choose… button picks, so a path, an app or a font is never typed by hand.
    /// `addFolder`: the chosen folder joins the list in the field ("; " between folders).
    enum Choose { case folder, addFolder, app, font }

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

    // MARK: Location colours (SPEC 3)

    private func locationColoursEditor() -> NSView {
        locationRows.orientation = .vertical
        locationRows.alignment = .leading
        locationRows.spacing = Theme.Space.s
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
        let section = NSStackView(views: [locationScroll, add])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Theme.Space.s
        locationScroll.trailingAnchor.constraint(equalTo: section.trailingAnchor).isActive = true
        return section
    }

    /// The places to colour: the mounted volumes (from the sidebar), then every entry in settings.json's locationColours.
    private static var locationEntries: [(key: String, title: String, colour: NSColor, custom: Bool, isVolume: Bool)] {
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

    /// The rows follow settings.json and the mounted volumes: on show, and after every change. A place keeps its row, so
    /// a well keeps its colour grid or the colour panel while its colour is picked: a new well could only get it back with
    /// `activate`, which opens the colour panel.
    func refreshColours() {
        let entries = Self.locationEntries
        let old = locationRows.arrangedSubviews.compactMap { $0 as? LocationColourRow }
        for row in old where !entries.contains(where: { $0.key == row.key }) {
            if row.well.isActive {
                row.well.deactivate()
                if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
            }
            row.removeFromSuperview()
        }
        for (i, e) in entries.enumerated() {
            let row = old.first { $0.key == e.key } ?? LocationColourRow(
                key: e.key, target: self, colourAction: #selector(locationColourChanged(_:)), resetAction: #selector(removeLocationColour(_:)))
            row.show(title: e.title, custom: e.custom, isVolume: e.isVolume)
            // A colour picked a moment ago isn't in settings.json yet: the well is right.
            if pendingColours[e.key] == nil, row.well.color.rgb?.hex != e.colour.rgb?.hex { row.well.color = e.colour }
            let shown = locationRows.arrangedSubviews
            if i >= shown.count || shown[i] !== row { locationRows.insertArrangedSubview(row, at: i) }
        }
        locationRows.layoutSubtreeIfNeeded()
        locationScrollHeight?.constant = min(locationRows.fittingSize.height, locationRowsMaxHeight)
        // The rows only show in the Location theme: dimmed in the accent theme, still there to set up first.
        // Their heading, words and Add Folder… stay as they are: all of it works in both themes, so all of it reads.
        locationScroll.alphaValue = Theme.locationTheme ? 1 : Theme.fade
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
        AppDelegate.shared.updateSettings { s in
            for (k, v) in changes { s.locationColours[k] = v }
        }
        refreshColours()
    }

    /// Every colour well in the rows.
    private var wells: [NSColorWell] { locationRows.arrangedSubviews.compactMap { ($0 as? LocationColourRow)?.well } }

    @objc private func removeLocationColour(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        pendingColours[key] = nil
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

    // MARK: The window

    /// The window's content: the list (search field on top) on the left, the page on the right.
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
        searchField.delegate = self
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
        // A click shows the page at once; ↑ and ↓ go through tableViewSelectionDidChange.
        sectionTable.target = self
        sectionTable.action = #selector(sectionClicked(_:))
        sectionTable.onReturn = { [weak self] in
            guard let self, case .result(let id)? = self.listRow(at: self.sectionTable.selectedRow) else { return false }
            self.goTo(setting: id, focus: true)
            return true
        }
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

    /// Shows a section's page right of the list and selects its row.
    private func showPane(_ id: String) {
        guard let pane = page(for: id), let section = SettingsCatalog.sections.first(where: { $0.id == id }) else { return }
        currentPane = id
        if pane.superview !== detail {
            detail.subviews.forEach { $0.removeFromSuperview() }
            pane.frame = detail.bounds
            pane.autoresizingMask = [.width, .height]
            detail.addSubview(pane)
        }
        window?.title = section.title
        if !searching { selectRow(.section(id)) }
    }

    /// A setting's page, scrolled so the setting stands clear of the top, and the tint that points at it. `focus` hands
    /// its control the keyboard (from a menu, or ↩), so it can be changed at once.
    private func goTo(setting wanted: String, focus: Bool = false) {
        // Glass strength is only there while the glass is: its switch says why.
        let id = wanted == "glassStrength" && (!Theme.settings.glassSidebar || SidebarPanel.macSolid != nil) ? "glassSidebar" : wanted
        guard let place = SettingsCatalog.place(id), let pane = page(for: place.section.id), let row = rows[id] else { return }
        showPane(place.section.id)
        lastSetting = id
        detail.layoutSubtreeIfNeeded()
        pane.layoutSubtreeIfNeeded()
        if let doc = pane.scroll.documentView {
            let at = row.convert(row.bounds, to: doc)
            let clip = pane.scroll.contentView
            let end = max(0, doc.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: min(end, max(0, at.minY - Theme.Space.xl * 2))))
            pane.scroll.reflectScrolledClipView(clip)
        }
        for r in rows.values where r.isGlowing && r !== row { r.stopGlow() }
        row.startGlow()
        if focus, let input = inputs[id], input.acceptsFirstResponder { window?.makeFirstResponder(input) }
        NSAccessibility.post(element: inputs[id] ?? row, notification: .layoutChanged)
    }

    // MARK: The list and its search

    private var searching: Bool { !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }

    private func listRow(at row: Int) -> ListRow? { listRows.indices.contains(row) ? listRows[row] : nil }

    private func selectRow(_ row: ListRow) {
        guard let i = listRows.firstIndex(of: row) else { return sectionTable.deselectAll(nil) }
        if sectionTable.selectedRow != i { sectionTable.selectRowIndexes([i], byExtendingSelection: false) }
        sectionTable.scrollRowToVisible(i)
    }

    /// The 8 sections; while the search field holds words, the settings they find, best first.
    private func reloadList() {
        reloading = true
        defer { reloading = false }
        if searching {
            let found = SettingsCatalog.search(searchField.stringValue) { self.words(of: $0) }
            listRows = found.isEmpty ? [.nothing] : found.map { .result($0.item.id) }
        } else {
            listRows = SettingsCatalog.sections.map { .section($0.id) }
        }
        sectionTable.deselectAll(nil)
        sectionTable.reloadData()
        sectionTable.setAccessibilityLabel(searching ? "Settings found" : "Settings sections")
        if !searching { selectRow(.section(currentPane)) }
    }

    @objc private func searchChanged(_ sender: NSSearchField) { reloadList() }

    /// In the search field: ↩ opens the first setting found, ↓ goes into the list.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // The field sends its words a moment after the last key: the list must be what is typed now.
            reloadList()
            guard searching, case .result(let id)? = listRows.first else { return false }
            reloading = true
            selectRow(.result(id))
            reloading = false
            goTo(setting: id, focus: true)
            return true
        case #selector(NSResponder.moveDown(_:)):
            window?.makeFirstResponder(sectionTable)
            if sectionTable.selectedRow < 0, case .result? = listRows.first {
                sectionTable.selectRowIndexes([0], byExtendingSelection: false)
            }
            return true
        default: return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { listRows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { listRow(at: row) != .nothing }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .result? = listRow(at: row) { return 42 }
        return 28
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SettingsSectionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch listRow(at: row) {
        case .result(let id)?: return SettingsCatalog.place(id).map { SettingsResultCell($0) }
        case .section(let id)?: return SettingsCatalog.sections.first { $0.id == id }.map(sectionCell)
        case .nothing?:
            let label = NSTextField(labelWithString: "No settings match")
            label.textColor = Theme.muted
            let cell = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Theme.Space.m),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        case nil: return nil
        }
    }

    private func sectionCell(_ section: SettingsCatalog.Section) -> NSView {
        let cell = NSTableCellView()
        let icon = NSImageView(image: Icons.feature(section.icon, size: 16, line: .labelColor) ?? Icons.symbol(section.icon, size: 16) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        icon.skippedByVoiceOver()
        let label = NSTextField(labelWithString: section.title)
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

    /// A click: the row under the mouse (clickedRow), whatever the selection says.
    @objc private func sectionClicked(_ sender: NSTableView) { open(row: sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow) }

    /// ↑ and ↓ in the list.
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !reloading { open(row: sectionTable.selectedRow) }
    }

    private func open(row: Int) {
        switch listRow(at: row) {
        case .section(let id)?: if id != currentPane { showPane(id) }
        case .result(let id)?: goTo(setting: id)
        case .nothing?, nil: break
        }
    }

    // MARK: QA

    /// QA (qa.py): shows a page, or "page/setting", without taking the focus (QA never activates Filee); returns the view to draw.
    func qaShow(pane id: String) -> NSView? {
        let parts = id.split(separator: "/").map(String.init)
        guard let page = parts.first, self.page(for: page) != nil, let window, let root = window.contentView else { return nil }
        dropWork?.cancel()
        refresh()
        window.orderFront(nil)
        showPane(page)
        if parts.count > 1 {
            guard SettingsCatalog.place(parts[1])?.section.id == page else { return nil }
            goTo(setting: parts[1])
        }
        root.layoutSubtreeIfNeeded()
        return root
    }

    /// QA: makes the page a setting is on, as opening it does.
    private func qaMake(_ setting: String) {
        if let place = SettingsCatalog.place(setting) { _ = page(for: place.section.id) }
    }

    /// QA: which columns of the workspaces table can be typed in.
    var qaWorkspaceColumnsEditable: [Bool] {
        qaMake("workspaces")
        return workspacesTable?.qaEditable ?? []
    }

    /// QA: sets 1 control as a click would, and sends its action. False when there's no such setting, value, or it's greyed.
    func qaSet(_ key: String, _ value: Any) -> Bool {
        qaMake(key.hasPrefix("column.") ? "columns" : ["workspaceRows": "workspaces", "accessRows": "folderGrants"][key] ?? key)
        if let control = controls[key], let input = inputs[key], let action = input.action {
            guard input.isEnabled, rows[key]?.isHidden != true else { return false }
            switch control {
            case .toggle: (input as? NSSwitch)?.state = (value as? Bool) == true ? .on : .off
            case .picker(let values, _, _, _):
                let wanted = (value as? String) ?? (values.contains("true") ? String((value as? Bool) == true) : "\(value)")
                guard let i = values.firstIndex(of: wanted) else { return false }
                (input as? NSPopUpButton)?.selectItem(at: i)
            case .slider:
                guard let n = value as? NSNumber else { return false }
                input.doubleValue = n.doubleValue
            case .steps:
                guard let n = value as? NSNumber else { return false }
                input.integerValue = n.intValue
            case .field: input.stringValue = value as? String ?? ""
            case .buttons, .view: return false
            }
            return NSApp.sendAction(action, to: self, from: input)
        }
        if key.hasPrefix("column."), let c = ListColumn(rawValue: String(key.dropFirst(7))), let b = columnChecks[c] {
            b.state = (value as? Bool) == true ? .on : .off
            toggleListColumn(b)
            return true
        }
        if let rows = value as? [[String]], let t = key == "favourites" ? favouritesTable : key == "jumps" ? jumpsTable : nil {
            t.commit(rows)
            return true
        }
        if let rows = value as? [String], key == "workspaceRows", let t = workspacesTable { t.commit(rows.map { [$0, ""] }); return true }
        if let rows = value as? [String], key == "accessRows", let t = accessTable { t.commit(rows.map { [$0.abbreviatingHome] }); return true }
        return false
    }

    /// QA: words typed in a field, with no ↩ after them.
    func qaType(_ id: String, _ words: String) -> Bool {
        guard let place = SettingsCatalog.place(id), let window else { return false }
        showPane(place.section.id)
        guard let field = inputs[id] as? NSTextField, window.makeFirstResponder(field), let editor = field.currentEditor() else { return false }
        editor.selectAll(nil)
        editor.insertText(words)
        return true
    }

    /// QA: a control as drawn: a switch's state, a menu's value, a slider's number, a field's text.
    func qaValue(_ id: String) -> Any? {
        qaMake(id)
        guard let control = controls[id], let input = inputs[id] else { return nil }
        switch control {
        case .toggle: return (input as? NSSwitch)?.state == .on
        case .picker(let values, _, _, _): return (input as? NSPopUpButton).flatMap { values.indices.contains($0.indexOfSelectedItem) ? values[$0.indexOfSelectedItem] : nil }
        case .slider: return input.doubleValue
        case .steps: return input.integerValue
        case .field: return input.stringValue
        case .buttons, .view: return nil
        }
    }

    /// QA: a setting's control, to move with mouse events, and a stepped slider's words beside its name.
    func qaInput(_ id: String) -> NSControl? {
        qaMake(id)
        return inputs[id]
    }
    func qaStepName(_ id: String) -> String { sliderValues[id]?.stringValue ?? "" }

    /// QA: whether a setting's row is hidden, what its control tells VoiceOver, and the line on why the sidebar is solid.
    func qaHidden(_ id: String) -> Bool {
        qaMake(id)
        return rows[id]?.isHidden != false
    }
    func qaSpoken(_ id: String) -> [String] {
        qaMake(id)
        return [inputs[id]?.accessibilityLabel() ?? "", inputs[id]?.accessibilityValueDescription() ?? ""]
    }
    var qaGlassNote: String { glassNote.map { $0.isHidden ? "" : $0.stringValue } ?? "" }

    /// QA: what is wrong with the list of settings: a setting with no control or no row on its page, a control that isn't in
    /// the list, a sentence that names a command that doesn't exist, 2 controls that share a view.
    func qaProblems() -> [String] {
        var out: [String] = []
        let listed = Set(SettingsCatalog.places.map(\.item.id))
        out += listed.subtracting(controls.keys).sorted().map { "\($0): no control" }
        out += Set(controls.keys).subtracting(listed).sorted().map { "\($0): not in SettingsCatalog" }
        let commands = Set(CommandCatalog.all.map(\.id))
        for p in SettingsCatalog.places {
            if let page = self.page(for: p.section.id), rows[p.item.id]?.isDescendant(of: page) != true { out.append("\(p.item.id): not on its page") }
            for c in SettingsCatalog.commands(in: p.item.caption) where !commands.contains(c) { out.append("\(p.item.id): no command \(c)") }
            let shown = captions[p.item.id]?.stringValue ?? ""
            if shown.isEmpty || shown.contains("[") { out.append("\(p.item.id): sentence \"\(shown)\"") }
        }
        return out
    }

    /// QA: a setting's sentence as drawn.
    func qaCaption(_ id: String) -> String? {
        qaMake(id)
        return captions[id]?.stringValue
    }

    /// QA: whether a setting is on screen in the page shown, and tinted.
    func qaPointsAt(_ id: String) -> (visible: Bool, glowing: Bool) {
        guard let row = rows[id], let page = pages[currentPane], row.isDescendant(of: page), page.superview === detail else { return (false, false) }
        let clip = page.scroll.contentView
        let at = row.convert(row.bounds, to: clip)
        // A list taller than the window counts once its name is in view.
        let top = NSRect(x: at.minX, y: at.minY, width: at.width, height: min(at.height, 40))
        return (clip.bounds.insetBy(dx: -1, dy: -1).contains(top), row.isGlowing)
    }

    /// QA: types into the search field as a user would; returns the rows of the list (a section's or a setting's id).
    func qaSearch(_ query: String) -> [String] {
        searchField.stringValue = query
        searchChanged(searchField)
        return listRows.compactMap {
            switch $0 {
            case .section(let id), .result(let id): return id
            case .nothing: return nil
            }
        }
    }

    /// QA: the second line of a search result, as drawn.
    func qaResultPlace(_ id: String) -> String? {
        guard let i = listRows.firstIndex(of: .result(id)) else { return nil }
        return (sectionTable.view(atColumn: 0, row: i, makeIfNecessary: true) as? SettingsResultCell)?.place.stringValue
    }

    /// QA: ↩ in the search field.
    func qaReturn() -> Bool { control(searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))) }

    /// QA: picks a row (a section, or a setting found) as a click on it does: the row selected, then opened.
    func qaClickRow(_ id: String) -> Bool {
        guard let row = listRows.firstIndex(where: { $0 == .section(id) || $0 == .result(id) }) else { return false }
        reloading = true
        sectionTable.selectRowIndexes([row], byExtendingSelection: false)
        reloading = false
        open(row: row)
        return currentPane == id || lastSetting == id
    }

    /// QA: whether every section is in the list (the search field empty) and every row can be reached: it fits, or
    /// the list scrolls to it.
    var qaSectionsAllListed: Bool {
        guard listRows == SettingsCatalog.sections.map({ .section($0.id) }), let scroll = sectionTable.enclosingScrollView else { return false }
        sectionTable.layoutSubtreeIfNeeded()
        return sectionTable.frame.height <= scroll.contentView.bounds.height + 0.5 || scroll.hasVerticalScroller
    }

    /// QA: Sort folders by, picked as a click does (key index, then 0 ascending / 1 descending).
    func qaPickSortBy(key: Int?, order: Int?) -> Bool {
        qaMake("sortBy")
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

    func qaSetLocationColour(key: String, hex: String) -> Bool {
        qaMake("locationColours")
        guard let well = wells.first(where: { $0.identifier?.rawValue == key }) else { return false }
        well.color = NSColor(hex: hex)
        locationColourChanged(well)
        commitColours()
        return Theme.settings.locationColours[key] == hex.lowercased()
    }

    /// QA: a click on a well, a colour from its grid, and what is open once settings.json has it: the same well, never the
    /// colour panel.
    func qaPickLocationColour(key: String, hex: String, done: @escaping (Bool, [String: Any]) -> Void) {
        qaMake("locationColours")
        guard let well = wells.first(where: { $0.identifier?.rawValue == key }) else { return done(false, [:]) }
        func after(_ delay: TimeInterval, _ work: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
        well.performClick(nil)
        after(0.5) { [self] in
            let active = well.isActive
            well.color = NSColor(hex: hex)
            locationColourChanged(well)
            after(0.8) { [self] in
                let saved = Theme.settings.locationColours[key] == hex.lowercased()
                let same = wells.contains { $0 === well }
                let panel = NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible
                well.deactivate()
                for child in well.window?.childWindows ?? [] { child.close() }
                if panel { NSColorPanel.shared.close() }
                done(active && saved && same && !panel, ["gridOpened": active, "saved": saved, "sameWell": same, "colourPanel": panel])
            }
        }
    }

    /// QA: the colour a place's well shows, on the page as it is now.
    func qaWellHex(_ key: String) -> String? { wells.first { $0.identifier?.rawValue == key }?.color.rgb?.hex }

    /// QA: the places Look > Colours lists. No window is made for it: every QA step reads this.
    static var qaLocationTitles: [String] { locationEntries.map(\.title) }
    /// QA: the folders Folder access lists, as paths.
    var qaAccessRows: [String] {
        qaMake("folderGrants")
        return accessTable?.rows.map { $0[0].expandingHome } ?? []
    }

    /// QA: a whole page laid out off screen, as tall as its content (QA never brings Filee forward). `qaPaneDone` puts
    /// the window's page back.
    func qaPane(_ id: String) -> SettingsPane? {
        guard let pane = page(for: id) else { return nil }
        refresh()
        pane.removeFromSuperview()
        pane.autoresizingMask = []
        pane.setFrameSize(NSSize(width: Self.defaultSize.width - Self.sidebarWidth, height: pane.stack.fittingSize.height))
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    func qaPaneDone() { showPane(currentPane) }

    /// QA: for each pane at the window's current size, whether all of its content can be reached — it fits, or the
    /// pane scrolls to its last row — and nothing is drawn past the right edge.
    func qaPanesReachable() -> [String: Bool] {
        guard window != nil else { return [:] }
        detail.layoutSubtreeIfNeeded()
        let size = detail.bounds.size
        var out: [String: Bool] = [:]
        for id in SettingsCatalog.sections.map(\.id) {
            guard let pane = page(for: id) else { continue }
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

    /// QA: the widths of the Favourites and Jumps lists, laid out in their pages at the window's width.
    var qaListWidths: [CGFloat] {
        guard window != nil else { return [] }
        detail.layoutSubtreeIfNeeded()
        for id in ["sidebar", "tools"] {
            guard let pane = page(for: id) else { continue }
            if pane.superview !== detail { pane.setFrameSize(detail.bounds.size) }
            pane.layoutSubtreeIfNeeded()
        }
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
    var onOpen: (() -> Void)?
    var onRemove: ((Int) -> Void)?
    var onSelectionChange: ((Int?) -> Void)?
    var rowToolTip: ((Int) -> String?)?
    private let table = SettingsListTableView()
    private var editing = false
    private let addButton: NSButton
    private let removeButton: NSButton
    private var moveButtons: [NSButton] = []

    var addEnabled: Bool {
        get { addButton.isEnabled }
        set { addButton.isEnabled = newValue }
    }

    init(title: String, columns: [(String, CGFloat)], reorderable: Bool, editable: Bool = true, readOnlyColumns: Set<Int> = [], addToolTip: String = "Add a folder…") {
        addButton = NSButton(title: "+", target: nil, action: nil)
        removeButton = NSButton(title: "−", target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for (i, (name, width)) in columns.enumerated() {
            let c = NSTableColumn(identifier: .init("c\(i)"))
            c.title = name
            c.width = width
            c.isEditable = editable && !readOnlyColumns.contains(i)
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openRow(_:))
        table.onReturn = { [weak self] in
            guard let self, self.selectedRow != nil, let onOpen = self.onOpen else { return false }
            onOpen()
            return true
        }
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

        addButton.target = self
        addButton.action = #selector(addRow(_:))
        addButton.toolTip = addToolTip
        addButton.setAccessibilityLabel(addToolTip.trimmingCharacters(in: CharacterSet(charactersIn: "…")))
        removeButton.target = self
        removeButton.action = #selector(removeRow(_:))
        removeButton.toolTip = "Remove the selected row"
        removeButton.setAccessibilityLabel("Remove the selected row")
        var buttons = [addButton, removeButton]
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
        let stack = NSStackView(views: [scroll, bar])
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

    /// QA: which columns can be typed in.
    var qaEditable: [Bool] { table.tableColumns.map(\.isEditable) }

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

    @objc private func openRow(_ sender: Any?) {
        guard table.clickedRow >= 0, rows.indices.contains(table.clickedRow) else { return }
        onOpen?()
    }

    @objc private func removeRow(_ sender: NSButton) {
        let r = table.selectedRow
        guard rows.indices.contains(r) else { return }
        if let onRemove {
            onRemove(r)
            updateButtons()
            return
        }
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

    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
        rowToolTip?(row) ?? ""
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
        onSelectionChange?(selectedRow)
    }
}

private final class SettingsListTableView: NSTableView {
    var onReturn: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty, [36, 76].contains(event.keyCode), onReturn?() == true { return }
        super.keyDown(with: event)
    }
}

/// ⌘W closes Settings: in the menu it is Close Tab, which acts on the browser window behind.
private final class SettingsPanel: FileeWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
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
        (cell as? SettingsResultCell)?.place.textColor = onAccent ? .alternateSelectedControlTextColor : Theme.muted
    }
}

/// A search result in Settings' list: the setting's name, and under it where it lives ("Copies and moves › Safety").
final class SettingsResultCell: NSTableCellView {
    let place = NSTextField(labelWithString: "")

    init(_ found: SettingsCatalog.Place) {
        super.init(frame: .zero)
        let name = NSTextField(labelWithString: found.item.title)
        textField = name
        place.stringValue = found.path
        place.font = Theme.system(.caption)
        place.textColor = Theme.muted
        for l in [name, place] {
            l.lineBreakMode = .byTruncatingTail
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
                l.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Theme.Space.s),
            ])
        }
        NSLayoutConstraint.activate([
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            place.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
        toolTip = found.item.title + "\n" + found.path
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The sections' list: ↩ on a search result goes on to the setting's own control.
final class SettingsSectionsTable: NSTableView {
    var onReturn: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r", onReturn?() == true { return }
        super.keyDown(with: event)
    }
}

/// A slider with a few steps that says each in words to VoiceOver.
final class StepSlider: NSSlider {
    var name: ((Int) -> String)?

    override func accessibilityValueDescription() -> String? { name?(integerValue) }
}

/// 1 setting on a page: its control, its sentence, and the tint behind it when search or a menu brought the user here.
final class SettingsRow: NSView {
    /// Made the first time it's lit. Hidden, not just clear, while it isn't: a clear view keeps its bitmap, 4 MB for 1
    /// page's settings.
    private var glow: SettingsGlow?
    /// Counts the glows: only the last one's timer ends it.
    private var turn = 0
    private(set) var isGlowing = false

    init(_ column: NSStackView) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func makeGlow() -> SettingsGlow {
        if let glow { return glow }
        let new = SettingsGlow()
        new.translatesAutoresizingMaskIntoConstraints = false
        addSubview(new, positioned: .below, relativeTo: nil)
        let out = Theme.Space.s
        NSLayoutConstraint.activate([
            new.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -out),
            new.trailingAnchor.constraint(equalTo: trailingAnchor, constant: out),
            new.topAnchor.constraint(equalTo: topAnchor, constant: -out),
            new.bottomAnchor.constraint(equalTo: bottomAnchor, constant: out),
        ])
        glow = new
        return new
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// How long the tint stays before it fades (under Reduce Motion it goes at once).
    static let glowTime: TimeInterval = 1.2

    func stopGlow() {
        turn += 1
        isGlowing = false
        glow?.isHidden = true
    }

    func startGlow() {
        turn += 1
        let mine = turn
        isGlowing = true
        let glow = makeGlow()
        glow.isHidden = false
        glow.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.glowTime) { [weak self] in
            guard let self, self.turn == mine else { return }
            self.isGlowing = false
            Theme.animate(.panel, { glow.animator().alphaValue = 0 }, done: { [weak self] in
                guard let self, self.turn == mine else { return }
                glow.isHidden = true
            })
        }
    }
}

/// The accent tint behind a setting. It draws nothing the mouse can hit.
private final class SettingsGlow: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.radius(.medium), yRadius: Theme.radius(.medium)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A place in Look > Location colours: its colour well, its name and, once it has a colour of its own, Reset or Remove.
private final class LocationColourRow: NSStackView {
    let key: String
    let well = NSColorWell(style: .minimal)
    private let name = NSTextField(labelWithString: "")
    private let reset = NSButton(title: "Reset", target: nil, action: nil)

    init(key: String, target: AnyObject, colourAction: Selector, resetAction: Selector) {
        self.key = key
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = Theme.Space.s
        well.identifier = NSUserInterfaceItemIdentifier(key)
        well.target = target
        well.action = colourAction
        name.lineBreakMode = .byTruncatingHead
        reset.bezelStyle = .rounded
        reset.controlSize = .small
        reset.identifier = NSUserInterfaceItemIdentifier(key)
        reset.target = target
        reset.action = resetAction
        for v in [well, name, reset] { addArrangedSubview(v) }
        well.translatesAutoresizingMaskIntoConstraints = false
        name.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 44),
            well.heightAnchor.constraint(equalToConstant: 24),
            name.widthAnchor.constraint(equalToConstant: 260),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title: String, custom: Bool, isVolume: Bool) {
        well.toolTip = "Click to choose the colour for \(title)"
        well.setAccessibilityLabel("Colour for \(title)")
        name.stringValue = title
        name.toolTip = title
        reset.title = isVolume ? "Reset" : "Remove"
        reset.toolTip = isVolume ? "Back to the sidebar's colour for this volume" : "This folder takes its volume's colour again"
        reset.isHidden = !custom
    }
}
