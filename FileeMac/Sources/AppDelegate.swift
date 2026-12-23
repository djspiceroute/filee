import AppKit
import FileeCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!

    let config = ConfigStore()
    private(set) var state = AppState()
    private(set) var windows: [BrowserWindowController] = []
    private weak var lastKey: BrowserWindowController?
    private var saveWork: DispatchWorkItem?
    private var configWatch: UUID?
    private var midnightTimer: Timer?
    private var pendingOpen: [URL] = []
    private var pendingActions: [URL] = []
    private var launched = false
    let launchStart = ProcessInfo.processInfo.systemUptime
    private(set) var launchMilliseconds = 0
    /// Set once the transfers a quit waited for have stopped: the next quit goes through (SPEC 5.6).
    var quitWhenIdle = false
    /// QA: a quit that waited would have gone through now.
    var qaWouldQuit = false

    var activeWindow: BrowserWindowController? { lastKey ?? windows.first }

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        // Before any window or menu exists: the square-corner override (tested macOS only) and the menu image rule.
        WindowCorners.install()
        MenuImages.start()
        var t = Profile.mark("launch: main → willFinish", launchStart)
        config.ensureDefaults(keybindingsText: CommandCatalog.defaultFileText)
        loadConfig(initial: true)
        state = config.loadState()
        Theme.zoomSteps = min(max(state.zoomSteps, Theme.zoomRange.lowerBound), Theme.zoomRange.upperBound)
        applyTheme()
        // What the window waits for on the disk starts now, on other threads, while the menus and the window are made.
        Icons.warm(TopBarLayout.defaultOrder.compactMap { TopBarLayout.group($0) }.flatMap { $0.items.map(\.symbol) }, size: 16)
        Icons.lookUpFolderIcons(Theme.settings.favourites.map { $0.path.expandingHome })
        t = Profile.mark("launch: config", t)
        buildMenus()
        Profile.mark("launch: menus", t)
        // "Reveal in Finder" from other apps, once Filee is the default file viewer (SPEC 11, item 3).
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                                                     forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
        // filee:// URLs for agents (agent interface). Its own handler, so they never reach application(_:open:).
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        var t = Profile.mark("launch: willFinish → didFinish", launchStart)
        // Folders granted with Grant Access… open again before any pane lists them.
        FolderGrants.shared.restore()
        DefaultApps.install()
        let w = BrowserWindowController(state: state)
        t = Profile.mark("launch: window", t)
        windows.append(w)
        let qa = ProcessInfo.processInfo.environment["FILEE_QA"] != nil
        if qa {
            // The glass suite's pictures need the window on screen, also under Stage Manager and in another app's full screen
            // space: a window takes this up only when it's first ordered in, and only an app without a Dock icon may join that space.
            if ProcessInfo.processInfo.environment["FILEE_QA_EVERY_SPACE"] == "1" {
                NSApp.setActivationPolicy(.accessory)
                w.window?.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary, .fullScreenAuxiliary]
            }
            // QA runs behind Nic's work: never take the keyboard.
            w.window?.orderBack(nil)
        } else {
            w.showWindow(nil)
            w.window?.makeKeyAndOrderFront(nil)
        }
        if !qa && Theme.settings.quitFinderOnLaunch { FinderIntegration.quitFinder() }
        w.activePane.focusContent()
        lastKey = w
        Profile.mark("launch: on screen", t)
        launchMilliseconds = Int((ProcessInfo.processInfo.systemUptime - launchStart) * 1000)
        launched = true
        revealAll(pendingOpen)
        pendingOpen = []
        for url in pendingActions { route(url) }
        pendingActions = []
        configWatch = FolderWatch.shared.subscribe(config.home.path) { [weak self] in self?.loadConfig(initial: false) }
        GlobalHotKey.shared.action = { [weak self] in self?.summon() }
        GlobalHotKey.shared.register()
        scheduleMidnight()
        if !qa { NSApp.activate(ignoringOtherApps: true) }
        OperationCenter.shared.offerRecovery(in: w)
        if let p = settingsProblem {
            w.showMessage("❌ settings.json has a mistake: Filee uses its default settings until it's fixed", detail: p, error: true)
        }
        QAHarness.startIfRequested()
        LiveState.publish()
        DispatchQueue.global(qos: .background).async { ArchiveCache.shared.removeOldSessions() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // QA ends its own runs: the question is checked through quitDecision(qaAnswer:), never shown.
        if ProcessInfo.processInfo.environment["FILEE_QA"] != nil { return .terminateNow }
        return quitDecision()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow() }
        return true
    }

    func applicationWillResignActive(_ notification: Notification) {
        malloc_zone_pressure_relief(nil, 0)
    }

    func applicationWillTerminate(_ notification: Notification) {
        for window in windows { for pane in window.panes { for tab in pane.tabs { tab.archiveOpening?.cancel() } } }
        saveState()
        ArchiveCache.shared.cleanUp()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else {
            pendingOpen += urls
            return
        }
        revealAll(urls)
    }

    @objc private func handleReveal(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        var urls: [URL] = []
        let count = list.numberOfItems
        if count == 0, let u = list.fileURLValue { urls.append(u) }
        if count > 0 {
            for i in 1...count { if let u = list.atIndex(i)?.coerce(toDescriptorType: typeFileURL)?.fileURLValue { urls.append(u) } }
        }
        revealAll(urls)
        summon()
    }

    /// A folder opens in the active pane; a file opens its folder with the file selected.
    /// `front: false` (an agent's background URL) leaves the window where it is.
    /// `respectTabPreference: false` (the agent CLI's `filee reveal`, via `route(_:)`) always uses the
    /// active pane, regardless of `Settings.revealInNewTab` — its documented contract doesn't change.
    func reveal(_ url: URL, front: Bool = true, respectTabPreference: Bool = true) {
        guard let w = activeWindow else { return }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let isFolder = isDir.boolValue && !DirectoryLister.packageExtensions.contains(url.pathExtension.lowercased())
        let newTab = respectTabPreference && Theme.settings.revealInNewTab
        if isFolder {
            if newTab { w.activePane.newTab(path: url.path) } else { w.activePane.navigate(to: url.path) }
        } else {
            let folder = url.deletingLastPathComponent().path
            if newTab { w.activePane.newTab(path: folder, select: [url.path]) } else { w.activePane.navigate(to: folder, select: [url.path]) }
        }
        if front { w.window?.makeKeyAndOrderFront(nil) }
    }

    /// Several paths at once (Finder/an app's "Reveal in Filee" on a multi-file selection, or an
    /// Apple Event with several items): files that share a parent folder open together, in 1 tab/pane
    /// with every sibling selected — not 1 tab per file, which `reveal(_:)` called in a loop would do
    /// whenever "reveal in new tab" is on.
    func revealAll(_ urls: [URL], front: Bool = true) {
        guard !urls.isEmpty else { return }
        guard urls.count > 1 else { reveal(urls[0], front: front); return }
        guard let w = activeWindow else { return }
        // In the order given: the first folder is the one on screen.
        var folders: [String] = []
        var filesByParent: [String: [String]] = [:]
        func add(_ folder: String, _ file: String? = nil) {
            if filesByParent[folder] == nil { folders.append(folder) }
            filesByParent[folder, default: []] += file.map { [$0] } ?? []
        }
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let isFolder = isDir.boolValue && !DirectoryLister.packageExtensions.contains(url.pathExtension.lowercased())
            if isFolder {
                add(url.path)
            } else {
                add(url.deletingLastPathComponent().path, url.path)
            }
        }
        // Each folder gets its own tab, after the one before it; the first takes the current tab unless Settings says a new one.
        let pane = w.activePane
        var first = pane.tab
        for (i, folder) in folders.enumerated() {
            let files = filesByParent[folder] ?? []
            if i > 0 || Theme.settings.revealInNewTab { pane.newTab(path: folder, select: files) } else { pane.navigate(to: folder, select: files) }
            if i == 0 { first = pane.tab }
        }
        if let i = pane.tabs.firstIndex(where: { $0 === first }), i != pane.activeTab { pane.showTab(i) }
        if front { w.window?.makeKeyAndOrderFront(nil) }
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s) else { return }
        if launched { route(url) } else { pendingActions.append(url) }
    }

    /// Agent interface: `filee://reveal?path=`, `filee://new-tab?path=`, `filee://stack-add?path=` (repeatable),
    /// `filee://stack-clear`, `filee://show`. Each takes a request id (`rid`) that live.json echoes. Nothing comes to
    /// the front unless the URL has `show=1` (or is `show`).
    func route(_ url: URL) {
        guard url.scheme == "filee" else { return }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let paths = q.filter { $0.name == "path" }.compactMap { $0.value?.expandingHome }
        let exists = !paths.isEmpty && paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
        var front = q.contains { $0.name == "show" && $0.value == "1" }
        let action = url.host ?? ""
        var ok = true
        switch action {
        case "reveal":
            ok = exists && activeWindow != nil
            if ok { reveal(URL(fileURLWithPath: paths[0]), front: front, respectTabPreference: false) }
        case "new-tab":
            var isDir: ObjCBool = false
            let folder = paths.first.map { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue } ?? true
            ok = folder && activeWindow != nil
            if ok { activeWindow?.activePane.newTab(path: paths.first) }
        case "stack-add":
            ok = exists
            if ok { addToStack(paths) }
        case "stack-clear": clearStack()
        case "show": front = true
        default: ok = false
        }
        LiveState.record(action: action, rid: q.first { $0.name == "rid" }?.value, ok: ok)
        if front { summon() }
    }

    func summon() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = activeWindow {
            w.window?.makeKeyAndOrderFront(nil)
        } else {
            newWindow()
        }
    }

    func newWindow() {
        var s = state
        s.frame = nil
        let w = BrowserWindowController(state: s)
        windows.append(w)
        w.showWindow(nil)
        w.activePane.focusContent()
    }

    func windowBecameKey(_ w: BrowserWindowController) {
        lastKey = w
        LiveState.publish()
    }

    func windowClosed(_ w: BrowserWindowController) {
        windows.removeAll { $0 === w }
        if lastKey === w { lastKey = windows.first }
        LiveState.publish()
    }

    // MARK: Config

    /// Why settings.json couldn't be read, nil when it could: nothing is saved over it meanwhile.
    private(set) var settingsProblem: String? {
        didSet { if SettingsWindowController.created { SettingsWindowController.shared.showProblem(settingsProblem) } }
    }

    /// QA: how often settings.json held something else than the settings in use. Never for what Filee saved itself.
    private(set) var qaSettingsFromFile = 0

    private func loadConfig(initial: Bool) {
        let (read, err) = config.loadSettings()
        // A mistake in the file: the settings in use stay until it's fixed.
        let settings = err == nil || initial ? read : Theme.settings
        let changed = settings != Theme.settings
        let hidden = Theme.settings.showHidden
        Theme.settings = settings
        Keymap.shared.load(config.keybindingsURL)
        let (actions, aerr) = config.loadActions()
        ActionRunner.shared.load(actions)
        settingsProblem = err
        guard !initial else { return }
        keysChanged()
        if SettingsWindowController.created { SettingsWindowController.shared.actionsChanged() }
        let problems = [err, aerr].compactMap { $0 } + Keymap.shared.errors
        if let p = problems.first { activeWindow?.showMessage("❌ \(p)", error: true) }
        guard changed else { return }
        qaSettingsFromFile += 1
        applySettingsRefresh(hiddenWas: hidden)
        // An open Settings window shows what the file says now, not what the next click would write back.
        if SettingsWindowController.created { SettingsWindowController.shared.refresh() }
    }

    /// Reloads `actions.json`, updates action bindings and refreshes Settings and Keyboard Shortcuts.
    @discardableResult
    func reloadActions() -> String? {
        let (actions, aerr) = config.loadActions()
        ActionRunner.shared.load(actions)
        keysChanged()
        if SettingsWindowController.created { SettingsWindowController.shared.actionsChanged() }
        return aerr
    }

    /// Reloads `keybindings.json`, updates menu key equivalents, and refreshes an open Keyboard Shortcuts window.
    func reloadKeybindings() {
        Keymap.shared.load(config.keybindingsURL)
        keysChanged()
    }

    private func keysChanged() {
        refreshMenuKeys()
        KeyTips.refresh()
        for w in windows {
            w.topBar.keysChanged()
            w.refreshCommandBar()
        }
        if KeyboardShortcutsWindowController.created { KeyboardShortcutsWindowController.shared.refreshIfVisible() }
        // Settings' sentences name the keys as they are now.
        if SettingsWindowController.created { SettingsWindowController.shared.keysChanged() }
    }

    /// Refreshes every open window after a settings change — from the file watcher (above) or from a
    /// GUI write (`updateSettings`, below). The GUI path calls this directly because it sets
    /// `Theme.settings` before writing the file, so the watcher's own `changed` check is always false
    /// by the time it notices that write; calling it there too would be redundant, not wrong.
    /// `hiddenWas`: `showHidden` before the change. Only a change of that setting moves the windows' own ⇧⌘I.
    private func applySettingsRefresh(hiddenWas: Bool) {
        if hiddenWas != Theme.settings.showHidden { for w in windows { w.setShowHidden(Theme.settings.showHidden) } }
        WindowCorners.refresh()
        Icons.symbolSettingsChanged()
        DuplicatesWindow.current?.styleChanged()
        applyFeatureMenus()
        // The transfer queue on or off (SPEC 5.7).
        OperationCenter.shared.pumpQueue()
        for w in windows {
            w.transfers.historyChanged()
            for p in w.panes {
                // groupBy: folders without their own Group By follow the new default.
                p.folderModel.groupBy = group(for: p.folderModel.isSearch ? nil : p.folderModel.path)
                // sortBy, folderSorts: the same for folders without their own sort.
                p.applySavedSort()
                p.styleChanged()
            }
            w.sidebar.reload()
            w.sidebarPanel.refresh()
            // Compare Panes: its rules changed.
            w.compare?.refresh()
            w.selectionChanged(in: w.activePane)
            w.layoutAll()
        }
    }

    func openConfig(_ url: URL) {
        let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.coteditor.CotEditor")
        if let editor {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func showSettingsWindow() { SettingsWindowController.shared.show() }

    /// The credits under the version in About Filee: the icon set's licence (MIT asks for the notice to travel with it).
    static let aboutCredits: NSAttributedString = {
        let text = "Interface icons: Phosphor Icons (phosphoricons.com), MIT licence, © 2023 Phosphor Icons.\n"
            + "The licence ships inside the app: Contents/Resources/Icons/LICENSE.txt.\n"
            + "Blank PowerPoint file: from python-pptx, MIT licence, © 2013 Steve Canny (Contents/Resources/Templates/LICENSE.txt).\n"
            + "The Git status, the path suggestions and Find Duplicates adapt code from Strata Files, MIT licence, © 2026 Cristian Pufu "
            + "(Contents/Resources/Strata-MIT.txt)."
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        return NSAttributedString(string: text, attributes: [.font: Theme.system(.caption),
                                                             .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
    }()

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: Self.aboutCredits])
    }

    func setQuitFinderOnLaunch(_ on: Bool) { updateSettings { $0.quitFinderOnLaunch = on } }

    /// Writes 1 key of settings.json without touching the rest of the file's text more than needed.
    /// `refresh` false: the caller shows the change itself. A file with a mistake in it stays as it is: nothing changes, and
    /// it returns false.
    @discardableResult
    func updateSettings(refresh: Bool = true, _ change: (inout Settings) -> Void) -> Bool {
        var s = Theme.settings
        change(&s)
        if let problem = config.saveSettings(s) {
            settingsProblem = problem
            activeWindow?.showMessage("❌ Not saved: fix the mistake in settings.json first", detail: problem, error: true)
            // The control goes back to the setting still in use.
            if SettingsWindowController.created { SettingsWindowController.shared.refresh() }
            return false
        }
        let hidden = Theme.settings.showHidden
        Theme.settings = s
        if refresh { applySettingsRefresh(hiddenWas: hidden) }
        return true
    }

    /// The sidebar's glass, live in every window while its slider is dragged: the lists don't load again for it.
    func updateGlass(_ change: (inout Settings) -> Void) {
        updateSettings(refresh: false, change)
        for w in windows { w.sidebarPanel.refresh() }
    }

    /// The file list's text, live while its slider is dragged: the size picked is the size drawn, so a zoom ends.
    func setListSize(_ size: Double) {
        // Not saved: the zoom stays too, as the slider went back to the size there is.
        guard updateSettings(refresh: false, { $0.fontSize = size }) else { return }
        if Theme.zoomSteps != 0 {
            Theme.zoomSteps = 0
            scheduleSave()
        }
        DuplicatesWindow.current?.styleChanged()
        for w in windows { for p in w.panes { p.sizeChanged() } }
    }

    /// The sidebar's text, live too: no file list draws again, no disk is asked.
    func setSidebarSize(_ size: Double) {
        guard updateSettings(refresh: false, { $0.sidebarFontSize = size }) else { return }
        for w in windows { w.sidebar.sizeChanged() }
    }

    func saveColumns(_ cols: [String]) {
        updateSettings { $0.columns = cols }
        for w in windows { for p in w.panes { p.styleChanged() } }
    }

    func addFavourites(_ paths: [String]) {
        updateSettings { s in
            for p in paths where !ArchiveCache.shared.isInside(p) && !s.favourites.contains(where: { $0.path.expandingHome == p }) {
                s.favourites.append(.init((p as NSString).lastPathComponent, p.abbreviatingHome))
            }
        }
        for w in windows { w.sidebar.reload() }
    }

    /// Remembers the preview's Technical details, open or folded.
    func setPreviewTechnical(_ open: Bool) {
        state.previewTechnical = open
        scheduleSave()
    }

    /// Remembers a favourite folded in the sidebar tree.
    func setFavouriteFolded(_ path: String, _ folded: Bool) {
        state.collapsedFavourites.removeAll { $0 == path }
        if folded { state.collapsedFavourites.append(path) }
        scheduleSave()
    }

    /// Unfolds every favourite above `path`. True when one was folded.
    func unfoldFavourites(above path: String) -> Bool {
        let before = state.collapsedFavourites.count
        state.collapsedFavourites.removeAll { FavouriteTree.contains($0, path) }
        guard state.collapsedFavourites.count != before else { return false }
        scheduleSave()
        return true
    }

    func removeFavourite(_ path: String) {
        updateSettings { $0.favourites.removeAll { $0.path.expandingHome == path } }
        for w in windows { w.sidebar.reload() }
    }

    // MARK: State

    /// The content size a resizable panel was left at (state.json `panelSizes`), clamped to its minimum and to the
    /// room its content has: the screen less the window's title bar and toolbar, or `room` (a sheet: its window's content).
    func panelSize(_ id: String, min: NSSize, window: NSWindow, room: NSSize? = nil) -> NSSize? {
        guard let saved = PanelSize.parse(state.panelSizes[id]) else { return nil }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let chrome = NSSize(width: window.frame.width - window.contentRect(forFrameRect: window.frame).width,
                            height: window.frame.height - window.contentRect(forFrameRect: window.frame).height)
        let fit = room ?? NSSize(width: screen.width - chrome.width, height: screen.height - chrome.height)
        let c = PanelSize.clamp(saved, min: (Double(min.width), Double(min.height)),
                                max: (Double(fit.width), Double(fit.height)))
        return NSSize(width: c.width, height: c.height)
    }

    /// Drops a panel's remembered size (QA: the next open uses the panel's own size).
    func forgetPanelSize(_ id: String) {
        guard state.panelSizes.removeValue(forKey: id) != nil else { return }
        scheduleSave()
    }

    /// Remembers a panel's size after the user resizes it (written with the rest of state.json).
    func rememberPanelSize(_ id: String, _ size: NSSize) {
        let text = PanelSize.text(width: Double(size.width), height: Double(size.height))
        guard state.panelSizes[id] != text else { return }
        state.panelSizes[id] = text
        scheduleSave()
    }

    func scheduleSave() {
        LiveState.publish()
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveState() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func saveState() {
        if let w = activeWindow ?? windows.first {
            state.frame = w.window.map { NSStringFromRect($0.frame) }
            state.panes = w.paneStates
            state.activePane = w.activePaneIndex
            state.dualPane = w.dualPane
            state.sidebarVisible = w.sidebarVisible
            state.toolbarVisible = w.toolbarVisible
            state.previewVisible = w.previewVisible
            state.pathBarVisible = w.pathBarVisible
            state.transfersVisible = w.transfersVisible
            state.sidebarWidth = Double(w.sidebarWidth)
            state.paneSplit = w.paneSplit
        }
        state.zoomSteps = Theme.zoomSteps
        var saved = state
        saved.dropStack.removeAll { ArchiveCache.shared.isInside($0) }
        config.saveState(saved)
    }

    /// A folder shown in either pane: first in Recent (1 list for both panes), and the drive bar's last folder on its volume.
    func addRecent(_ path: String) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        state.recent = RecentFolders.add(path.abbreviatingHome, to: state.recent)
        rememberDrive(path)
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    /// The drive bar's memory: this folder is the last one shown on its drive (a navigation, or a tab brought to the front).
    func rememberDrive(_ path: String) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        // Before the first window's sidebar has its disks, every folder would count as the startup disk's.
        guard let roots = windows.first?.sidebar?.volumeRows.map(\.path) else { return }
        let memory = VolumeMemory.remember(path, roots: roots, in: state.volumeFolders)
        guard memory != state.volumeFolders else { return }
        state.volumeFolders = memory
        scheduleSave()
    }

    /// Go > Recent Folders: the folders the sidebar's Recent shows, made again each time the menu opens, then Clear Menu.
    func recentFoldersItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Recent Folders", action: nil, keyEquivalent: "")
        let m = NSMenu(title: "Recent Folders")
        m.delegate = RecentFoldersMenu.shared
        item.submenu = m
        return item
    }

    /// The sidebar's right-click Remove from Recent, and Go > Recent Folders' list.
    func removeRecent(_ path: String) {
        let p = path.abbreviatingHome
        state.recent.removeAll { $0 == p || $0.expandingHome == path }
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    func addToStack(_ paths: [String]) {
        for p in paths where !state.dropStack.contains(p) { state.dropStack.append(p) }
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    func removeFromStack(_ paths: [String]) {
        state.dropStack.removeAll { paths.contains($0) }
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    /// Clear Menu, in the Go menu and the sidebar: forgets the recent folders.
    func clearRecent() {
        state.recent = []
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    func clearStack() {
        state.dropStack = []
        for w in windows { w.sidebar.reload() }
        scheduleSave()
    }

    // Per-folder view memory

    func folderView(for path: String) -> FolderView? { state.folders[path.abbreviatingHome] }

    /// The saved view of a folder, else the default.
    func view(for path: String) -> ViewMode {
        folderView(for: path)?.view ?? Theme.settings.defaultView
    }

    func rememberView(for path: String, _ mode: ViewMode) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        var f = state.folders[path.abbreviatingHome] ?? FolderView()
        f.view = mode
        state.folders[path.abbreviatingHome] = f
        scheduleSave()
    }

    func rememberSort(for path: String, _ order: FileSortOrder) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        var f = state.folders[path.abbreviatingHome] ?? FolderView()
        f.sort = order.key
        f.ascending = order.ascending
        f.then = order.then?.text
        state.folders[path.abbreviatingHome] = f
        scheduleSave()
    }

    /// A folder's sort (roadmap item 39): its own, else a settings.json `folderSorts` rule, else `sortBy`.
    /// A search (nil) takes the default.
    func sort(for path: String?) -> (order: FileSortOrder, source: FolderSortSource) {
        guard let path else { return (Theme.settings.defaultSort, .default) }
        return Theme.settings.sort(for: path, own: folderView(for: path))
    }

    /// Sort By > Reset to Default Sort: the folder forgets its own sort and follows its rule or the default again.
    func forgetSort(for path: String) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        guard var f = state.folders[path.abbreviatingHome], f.sort != nil || f.ascending != nil || f.then != nil else { return }
        f.sort = nil
        f.ascending = nil
        f.then = nil
        state.folders[path.abbreviatingHome] = f == FolderView() ? nil : f
        scheduleSave()
    }

    /// View > Group By for 1 folder. The Settings default (`groupBy`) applies where a folder has none.
    func rememberGroup(for path: String, _ group: GroupBy) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        var f = state.folders[path.abbreviatingHome] ?? FolderView()
        f.group = group.rawValue
        state.folders[path.abbreviatingHome] = f
        scheduleSave()
    }

    /// A folder's Group By: its own, else the Settings default.
    func group(for path: String?) -> GroupBy {
        let own = path.flatMap { folderView(for: $0)?.group }
        return GroupBy(rawValue: own ?? Theme.settings.groupBy) ?? .none
    }

    func rememberThumbnailSize(for path: String, _ size: Double) {
        guard !ArchiveCache.shared.isInside(path) else { return }
        var f = state.folders[path.abbreviatingHome] ?? FolderView()
        f.thumbnailSize = size
        state.folders[path.abbreviatingHome] = f
        scheduleSave()
    }

    // MARK: Zoom, midnight

    func zoom(by step: Int) {
        if let thumbs = activeWindow?.activePane.fileView as? ThumbnailsView {
            thumbs.resize(by: step)
            return
        }
        let next = step == 0 ? 0 : min(max(Theme.zoomSteps + step, Theme.zoomRange.lowerBound), Theme.zoomRange.upperBound)
        guard next != Theme.zoomSteps else { return }
        Theme.zoomSteps = next
        DuplicatesWindow.current?.styleChanged()
        for w in windows {
            for p in w.panes { p.sizeChanged() }
            w.showMessage("Zoom \(Int((Theme.zoom * 100).rounded()))%")
        }
        // Settings shows the size there is, zoom included.
        if SettingsWindowController.created { SettingsWindowController.shared.listSizeChanged() }
        scheduleSave()
    }

    // MARK: Theme

    /// state.theme: "system" follows macOS, "light" and "dark" pin the app.
    func applyTheme() {
        switch state.theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    var isDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// ⌃⌘L and the status bar button: light to dark and back.
    func toggleTheme() {
        setTheme(isDark ? "light" : "dark")
    }

    /// `announce: false` (QA screenshots) changes the theme without a message over the one on screen.
    func setTheme(_ theme: String, announce: Bool = true) {
        state.theme = theme
        applyTheme()
        guard announce else { return scheduleSave() }
        let text = theme == "system" ? "Theme follows macOS" : (theme == "dark" ? "Dark theme" : "Light theme")
        for w in windows { w.showMessage(text) }
        scheduleSave()
    }

    /// "New today" markers reset at local midnight (decision 50).
    private func scheduleMidnight() {
        midnightTimer?.invalidate()
        let next = Date(timeIntervalSince1970: startOfDay() + 86400 + 1)
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            for w in self?.windows ?? [] { for p in w.panes { p.reload() } }
            self?.scheduleMidnight()
        }
        RunLoop.main.add(t, forMode: .common)
        midnightTimer = t
    }

    // MARK: Memory

    private var reliefWork: DispatchWorkItem?

    /// After a big folder is left, malloc keeps its freed pages: hand them back to macOS (2 s after the last load).
    func scheduleMemoryRelief() {
        reliefWork?.cancel()
        let work = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
        reliefWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    static func memoryFootprint() -> UInt64 { vmInfo()?.phys_footprint ?? 0 }

    /// Bytes malloc's zones hand out and are still in use (all zones).
    static func mallocInUse() -> UInt64 {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return UInt64(stats.size_in_use)
    }

    /// Malloc's share of the footprint: dirty and swapped pages of its regions (VM tags MALLOC*), in use or freed.
    /// Freed pages macOS already took back aren't dirty, so they aren't counted (size_allocated would count them).
    static func mallocResident() -> UInt64 {
        let page = UInt64(vm_kernel_page_size)
        // VM_MEMORY_MALLOC, _SMALL, _LARGE, _HUGE, _TINY, _LARGE_REUSABLE, _LARGE_REUSED, _NANO, _MEDIUM.
        let tags: Set<UInt32> = [1, 2, 3, 4, 7, 8, 9, 11, 12]
        var address: mach_vm_address_t = 0
        var depth: natural_t = 0
        var total: UInt64 = 0
        while true {
            var size: mach_vm_size_t = 0
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    mach_vm_region_recurse(mach_task_self_, &address, &size, &depth, $0, &count)
                }
            }
            guard kr == KERN_SUCCESS else { break }
            if info.is_submap != 0 { depth += 1; continue }
            if tags.contains(info.user_tag) { total += UInt64(info.pages_dirtied) * page + UInt64(info.pages_swapped_out) * page }
            address += size
        }
        return total
    }

    /// Freed memory malloc still keeps dirty: it counts in the footprint until macOS takes it back. QA's 2x screenshot
    /// bitmaps (about 20 MB each) leave tens of MB of it.
    static func mallocFreedKept() -> UInt64 {
        let r = mallocResident(), u = mallocInUse()
        return r > u ? r - u : 0
    }

    /// The memory Filee holds: the footprint outside malloc plus what malloc has in use, never more than the footprint.
    /// QA's memory budgets check this, so freed memory the system hasn't taken back yet doesn't fail them; a leak still
    /// does (its memory is in use). Subtracting size_allocated - size_in_use instead counted freed pages macOS had already
    /// taken back twice and read 0 MB (21st December 2026).
    static func memoryHeld() -> UInt64 {
        let f = memoryFootprint()
        let outsideMalloc = f - min(f, mallocResident())
        return min(f, outsideMalloc + mallocInUse())
    }

    /// The highest footprint since launch: freed memory malloc keeps after a peak still counts in the footprint (QA).
    static func memoryFootprintPeak() -> UInt64 { UInt64(max(0, vmInfo()?.ledger_phys_footprint_peak ?? 0)) }

    private static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? info : nil
    }

    // MARK: Menus

    private func buildMenus() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            for i in items { m.addItem(i) }
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = m
            main.addItem(top)
        }
        func cmd(_ title: String, _ id: String, args: String? = nil) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id] + (args.map { [$0] } ?? [])
            // The key shows in the menu, but the key map runs it (menus see keys after the key map).
            if let b = Keymap.shared.binding(for: id, args: args) { Self.showKey(b, on: it) }
            return it
        }
        let sep = { NSMenuItem.separator() }

        menu("Filee", [
            NSMenuItem(title: "About Filee", action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: ""),
            sep(),
            cmd("Settings…", "openSettings"),
            cmd("Edit settings.json…", "editSettingsFile"),
            cmd("Keyboard Shortcuts…", "keyboardShortcuts"),
            cmd("Custom Actions…", "customActions"),
            sep(),
            // ⌘H goes to the home folder (key map).
            NSMenuItem(title: "Hide Filee", action: #selector(NSApplication.hide(_:)), keyEquivalent: ""),
            NSMenuItem(title: "Quit Filee", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        // New ▾'s list, templates included: filled when it opens.
        let newItem = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
        newItem.submenu = NSMenu(title: "New")
        newItem.submenu?.delegate = NewMenu.shared
        menu("File", [
            cmd("New Window", "newWindow"), cmd("New Tab", "newTab"), cmd("New Folder", "newFolder"),
            cmd("New Folder with Selection", "newFolderWithSelection"), cmd("New Text File", "newFile"), newItem, sep(),
            cmd("Open", "open"), cmd("Open With…", "openWith"), cmd("Quick Look", "quickLook"), cmd("Get Info", "info"),
            ShareMenu.item(for: []), cmd("Download Now", "cloudDownload"), cmd("Remove Download", "cloudRemoveDownload"), sep(),
            cmd("Rename…", "rename"), cmd("Batch Rename…", "batchRename"), cmd("Add Today's Date (YYMMDD-)", "prefixToday"), cmd("Slugify Names", "slugifyNames"), cmd("Duplicate", "duplicate"), cmd("Hide File", "hideItems"), cmd("Make Symbolic Link", "makeSymlink"),
            cmd("Compress to Zip", "compress"), cmd("Extract Zip Here", "extract"), sep(),
            cmd("Move to Trash", "trash"), cmd("Delete Immediately…", "deleteNow"), cmd("Empty Trash…", "emptyTrash"), cmd("Eject", "eject"), sep(),
            cmd("Close Tab", "closeTab"),
        ])
        // Edit: Copy and Paste keep these exact titles, so the global App Shortcuts (⌘D, ⌘F) apply.
        // Undo and Redo target Filee itself: sent down the responder chain, `undo:` stopped at the window, whose own
        // (empty) undo manager greyed the item, so a click on Edit > Undo never undid a paste. Text being edited keeps its own.
        let undo = NSMenuItem(title: "Undo", action: #selector(menuUndo(_:)), keyEquivalent: "z")
        undo.target = self
        let redo = NSMenuItem(title: "Redo", action: #selector(menuRedo(_:)), keyEquivalent: "Z")
        redo.target = self
        menu("Edit", [
            undo, redo, sep(),
            NSMenuItem(title: "Cut", action: #selector(BrowserWindowController.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(BrowserWindowController.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(BrowserWindowController.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a"),
            cmd("Select by Pattern…", "selectPattern"), cmd("Invert Selection", "invertSelection"),
            sep(),
            cmd("Copy Path", "copyPath"), cmd("Copy Path with ~", "copyTildePath"), cmd("Copy Name", "copyName"),
            cmd("Copy as Markdown Link", "copyMarkdownLink"), sep(),
            cmd("Copy to Other Pane", "copyToOther"), cmd("Move to Other Pane", "moveToOther"), sep(),
            cmd("Add to Drop Stack", "stackAdd"), cmd("Copy Drop Stack Here", "stackCopyHere"),
            cmd("Move Drop Stack Here", "stackMoveHere"), cmd("Clear Drop Stack", "stackClear"),
        ])
        // Sort By, built here rather than when it opens, so macOS's menu search (Help) finds it: the Sort button's items.
        let sortItems = BrowserWindowController.sortTitles.map { cmd($0.1, "sort", args: $0.0.rawValue) }
            + [sep(), cmd("Ascending", "sort", args: "ascending"), cmd("Descending", "sort", args: "descending")]
        let sortBy = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        sortBy.submenu = NSMenu(title: "Sort By")
        for i in sortItems { sortBy.submenu?.addItem(i) }
        // Roadmap item 39: each folder keeps its own sort. A grey line says where this one's comes from.
        // Validation sets its words and keeps it grey.
        for i in [sep(), cmd(FolderSort.describe(.default), "sortSource"), cmd("Reset to Default Sort", "sortReset"),
                  cmd("Use as Default for All Folders", "sortUseAsDefault")] {
            sortBy.submenu?.addItem(i)
        }
        // Then Sort By: the optional second sort, built at launch so macOS's menu search finds it.
        let thenSortBy = NSMenuItem(title: "Then Sort By", action: nil, keyEquivalent: "")
        let thenSub = NSMenu(title: "Then Sort By")
        thenSub.addItem(cmd("None", "thenSort", args: "none"))
        thenSub.addItem(sep())
        for (key, title) in BrowserWindowController.sortTitles { thenSub.addItem(cmd(title, "thenSort", args: key.rawValue)) }
        thenSub.addItem(sep())
        thenSub.addItem(cmd("Ascending", "thenSort", args: "ascending"))
        thenSub.addItem(cmd("Descending", "thenSort", args: "descending"))
        thenSortBy.submenu = thenSub
        // Group By (roadmap item 15): the list view's collapsible groups, checked and greyed when the menu opens.
        let groupBy = NSMenuItem(title: "Group By", action: nil, keyEquivalent: "")
        groupBy.submenu = NSMenu(title: "Group By")
        for (n, g) in GroupBy.allCases.enumerated() {
            groupBy.submenu?.addItem(cmd(g.title, "groupBy", args: g.rawValue))
            if n == 0 { groupBy.submenu?.addItem(sep()) }
        }
        for i in [sep(), cmd("Collapse All Groups", "collapseGroups"), cmd("Expand All Groups", "expandGroups")] { groupBy.submenu?.addItem(i) }
        menu("View", [
            cmd("Single Pane", "singlePane"), cmd("Dual Pane", "dualPane"), cmd("Toggle Single or Dual Pane", "toggleDualPane"),
            cmd("Make Panes Equal Width", "equalPanes"), sep(),
            cmd("Compare Panes", "comparePanes"), cmd("Select Differences", "compareSelectDifferences"),
            cmd("Next Difference", "nextDifference"), cmd("Previous Difference", "previousDifference"),
            cmd("Show Differences Only", "compareDifferencesOnly"), sep(),
            cmd("as Thumbnails", "viewThumbnails"), cmd("as Columns", "viewColumns"), cmd("as List", "viewList"), cmd("as Size Browser", "viewSizes"), sep(),
            sortBy, thenSortBy, groupBy, sep(),
            cmd("Show or Hide Sidebar", "toggleSidebar"), cmd("Show or Hide Toolbar", "toggleToolbar"),
            cmd("Toolbar Labels", "toggleToolbarLabels"), cmd("Customize Toolbar…", "customizeToolbar"), cmd("Show or Hide Path Bar", "togglePathBar"),
            cmd("Show or Hide Preview", "togglePreview"), cmd("Show or Hide Invisible Files", "toggleHidden"),
            cmd("Switch Light or Dark Theme", "toggleTheme"), cmd("Use System Theme", "systemTheme"),
            cmd("Calculate Folder Sizes", "folderSizes"), cmd("Find Duplicates…", "findDuplicates"), cmd("Filter This Folder", "focusFilter"), cmd("Reload", "reload"), sep(),
            cmd("Expand All", "expandAll"), cmd("Collapse All", "collapseAll"), sep(),
            cmd("Show All Files", "typeFilter", args: "all"), cmd("Show Only PDF Files", "typeFilter", args: "pdf"),
            cmd("Show Only PowerPoint Files", "typeFilter", args: "powerpoint"), cmd("Show Only Word Files", "typeFilter", args: "word"),
            cmd("Show Only Excel Files", "typeFilter", args: "excel"), cmd("Show Only Markdown Files", "typeFilter", args: "markdown"),
            cmd("Show Only Video Files", "typeFilter", args: "video"), cmd("Show Only Images", "typeFilter", args: "images"), sep(),
            cmd("Zoom In", "zoomIn"), cmd("Zoom Out", "zoomOut"), cmd("Reset Zoom", "zoomReset"), sep(),
            cmd("Next Tab", "nextTab"), cmd("Previous Tab", "previousTab"),
        ])
        menu("Go", [
            cmd("Command Palette…", "palette"), cmd("Go to Folder…", "editPath"), cmd("Connect to Server…", "connectServer"), sep(),
            cmd("Search the Mac…", "searchDisk"), cmd("Search in This Folder…", "searchHere"), cmd("Show in Enclosing Folder", "showInFolder"), sep(),
            cmd("Back", "back"), cmd("Forward", "forward"), cmd("Enclosing Folder", "up"), sep(),
            cmd("Add or Remove Folder in Favourites", "toggleFavourite"), cmd("Go to Favourites in the Sidebar", "focusFavourites"),
            cmd("Go to Locations in the Sidebar", "focusVolumes"), recentFoldersItem(), sep(),
            cmd("Home", "go", args: "~"), cmd("Downloads", "go", args: "~/Downloads"),
            cmd("Applications", "go", args: "/Applications"), sep(),
            cmd("Switch Active Pane", "switchPane"), cmd("Show This Folder in the Other Pane", "syncPanes"),
            cmd("Show Enclosing Folder in the Other Pane", "parentInOtherPane"), cmd("Swap Panes", "swapPanes"), sep(),
            cmd("Send to Dialog", "sendToDialog"), sep(),
            cmd(CommandCatalog.title("terminalHere", args: nil), "terminalHere"), cmd("Reveal in Finder", "revealInFinder"),
        ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        windowMenu.addItem(.separator())
        // Workspaces (SPEC 3.7): saved pane setups, filled again whenever the list changes.
        let workspaces = NSMenuItem(title: "Workspaces", action: nil, keyEquivalent: "")
        let wsMenu = NSMenu(title: "Workspaces")
        wsMenu.delegate = WorkspacesMenu.shared
        WorkspacesMenu.shared.menu = wsMenu
        workspaces.submenu = wsMenu
        windowMenu.addItem(workspaces)
        windowMenu.addItem(.separator())
        // The copy and move progress panel, open any time (Finder's Show Progress).
        windowMenu.addItem(cmd("Transfers", "toggleTransfers"))
        // The queue (SPEC 5.7): History, and Pause All / Resume All for every copy and move.
        windowMenu.addItem(cmd("Transfer History", "transferHistory"))
        windowMenu.addItem(cmd("Pause All Transfers", "pauseAllTransfers"))
        windowMenu.addItem(cmd("Resume All Transfers", "resumeAllTransfers"))
        let wTop = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        wTop.submenu = windowMenu
        main.addItem(wTop)
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(cmd("Keyboard Shortcuts…", "keyboardShortcuts"))
        let hTop = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        hTop.submenu = helpMenu
        main.addItem(hTop)
        NSApp.windowsMenu = windowMenu
        NSApp.helpMenu = helpMenu
        NSApp.mainMenu = main
        WorkspacesMenu.shared.refresh()
        // Text only in the menu bar (macOS 27 rule, roadmap item 6); submenus added later follow MenuImages' observer.
        MenuImages.apply(to: main, in: .menuBar)
        // File > Share follows the selection: made again each time the File menu opens.
        main.item(withTitle: "File")?.submenu?.delegate = FileMenuUpdater.shared
        applyFeatureMenus()
    }

    /// A menu item that runs a command (as the menu bar's own): Window > Workspaces fills its list with these.
    func commandItem(_ title: String, _ id: String, args: String? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: "")
        it.target = self
        it.representedObject = [id] + (args.map { [$0] } ?? [])
        if let b = Keymap.shared.binding(for: id, args: args) { Self.showKey(b, on: it) }
        return it
    }

    // MARK: Workspaces (SPEC 3.7)

    /// The workspace opened or saved last, if it still exists.
    var currentWorkspace: Workspace? {
        guard let name = state.currentWorkspace, let i = WorkspaceList.index(of: name, in: state.workspaces) else { return nil }
        return state.workspaces[i]
    }

    /// The new list (saved with state.json): the menu, every sidebar and Settings > Window > Workspaces follow.
    func setWorkspaces(_ list: [Workspace], current: String?) {
        state.workspaces = list
        state.currentWorkspace = current.flatMap { c in WorkspaceList.index(of: c, in: list).map { list[$0].name } }
        scheduleSave()
        WorkspacesMenu.shared.refresh()
        for w in windows { w.sidebar.reload() }
        if SettingsWindowController.created { SettingsWindowController.shared.workspacesChanged() }
    }

    /// Menu items a Settings switch turns off (Settings > Files and menus) are hidden, not greyed.
    func applyFeatureMenus() {
        for top in NSApp.mainMenu?.items ?? [] {
            for it in top.submenu?.items ?? [] {
                guard let id = (it.representedObject as? [String])?.first else { continue }
                if id == "deleteNow" { it.isHidden = CommandCatalog.isTurnedOff(id) }
            }
        }
    }

    /// Grant Access… (FolderGrants): the granted folders' bookmarks, written with the rest of state.json.
    func setFolderGrants(_ grants: [String: Data]) {
        guard state.folderGrants != grants else { return }
        state.folderGrants = grants
        scheduleSave()
    }

    /// Connect to Server's recent list (state.json), newest first, without passwords.
    func rememberServer(_ url: URL) {
        state.recentServers = ServerAddress.remember(url, in: state.recentServers)
        scheduleSave()
    }

    /// Updates every command item's key equivalent across the menu bar and all submenus.
    func refreshMenuKeys() {
        guard let main = NSApp.mainMenu else { return }
        func update(_ menu: NSMenu) {
            for it in menu.items {
                if let sub = it.submenu { update(sub) }
                guard it.action == #selector(menuCommand(_:)),
                      let info = it.representedObject as? [String], let id = info.first else { continue }
                let args = info.count > 1 ? info[1] : nil
                if let b = Keymap.shared.binding(for: id, args: args) {
                    Self.showKey(b, on: it)
                } else {
                    it.keyEquivalent = ""
                    it.keyEquivalentModifierMask = []
                }
            }
        }
        update(main)
    }

    /// Shows a binding's key on a menu item (1-chord bindings only).
    static func showKey(_ b: KeyBinding, on it: NSMenuItem) {
        guard b.chords.count == 1, let key = keyEquivalent(b.chords[0].key) else {
            it.keyEquivalent = ""
            it.keyEquivalentModifierMask = []
            return
        }
        let c = b.chords[0]
        it.keyEquivalent = key
        var mods: NSEvent.ModifierFlags = []
        if c.cmd { mods.insert(.command) }
        if c.shift { mods.insert(.shift) }
        if c.alt { mods.insert(.option) }
        if c.ctrl { mods.insert(.control) }
        it.keyEquivalentModifierMask = mods
    }

    private static func keyEquivalent(_ key: String) -> String? {
        switch key {
        case "enter": return "\r"
        case "backspace": return "\u{8}"
        case "delete": return String(Character(UnicodeScalar(NSDeleteFunctionKey)!))
        case "up": return String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        case "down": return String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        case "left": return String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        case "right": return String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        case "home": return String(Character(UnicodeScalar(NSHomeFunctionKey)!))
        case "end": return String(Character(UnicodeScalar(NSEndFunctionKey)!))
        case "pageup": return String(Character(UnicodeScalar(NSPageUpFunctionKey)!))
        case "pagedown": return String(Character(UnicodeScalar(NSPageDownFunctionKey)!))
        case "tab", "space", "escape": return nil
        case let f where f.count > 1 && f.hasPrefix("f"):
            guard let n = Int(f.dropFirst()), (1...15).contains(n) else { return nil }
            return String(Character(UnicodeScalar(NSF1FunctionKey + n - 1)!))
        default: return key.count == 1 ? key : nil
        }
    }

    /// While text is edited (path field, rename), menu keys must not act on files: ⌘⌫ deletes text there.
    static let commandsWhileEditing: Set<String> = ["palette", "editPath", "openSettings", "editSettingsFile", "keyboardShortcuts", "openKeybindings", "customActions", "openActions", "newWindow", "switchPane"]

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(menuUndo(_:)) || item.action == #selector(menuRedo(_:)) {
            let isUndo = item.action == #selector(menuUndo(_:))
            if let text = editedText {
                let m = text.undoManager
                item.title = (isUndo ? m?.undoMenuItemTitle : m?.redoMenuItemTitle) ?? (isUndo ? "Undo" : "Redo")
                return (isUndo ? m?.canUndo : m?.canRedo) ?? false
            }
            // In Keyboard Shortcuts, Undo is that window's: never the last file operation behind it.
            if KeyboardShortcutsWindowController.hasKeyboard {
                item.title = isUndo ? "Undo Shortcut Change" : "Redo"
                return isUndo && KeyboardShortcutsWindowController.shared.canUndo
            }
            if SettingsWindowController.hasKeyboard {
                item.title = isUndo ? "Undo Action Change" : "Redo"
                return isUndo && SettingsWindowController.shared.canUndoAction
            }
            // "Undo Create 3 Items": the step it reverts, as Finder says "Undo Copy". Redo stays plain: its record holds
            // the undo's inverse ("Move to Trash" for an undone copy), not the step it brings back.
            let stack = OperationCenter.shared.undoStack
            let record = isUndo ? stack.undo.last : stack.redo.last
            item.title = isUndo ? "Undo" + (record.map { " " + $0.title } ?? "") : "Redo"
            return record != nil && activeWindow != nil
        }
        guard item.action == #selector(menuCommand(_:)), let info = item.representedObject as? [String] else { return true }
        if let w = activeWindow {
            // Check marks: the active pane's sort, and the panels these items open.
            switch info[0] {
            case "sort":
                let m = w.activePane.folderModel
                let arg = info.count > 1 ? info[1] : ""
                item.state = (arg == m.sortKey.rawValue || (arg == "ascending" && m.ascending) || (arg == "descending" && !m.ascending)) ? .on : .off
            case "thenSort":
                let order = w.activePane.folderModel.sort
                let arg = info.count > 1 ? info[1] : ""
                let editing = NSApp.keyWindow?.firstResponder is NSTextView && NSApp.keyWindow?.windowController is BrowserWindowController
                if arg == "none" {
                    item.state = order.then == nil ? .on : .off
                } else if arg == "ascending" || arg == "descending" {
                    item.state = order.then?.ascending == (arg == "ascending") ? .on : .off
                } else if let key = SortKey(rawValue: arg) {
                    item.state = order.then?.key == key ? .on : .off
                } else {
                    item.state = .off
                }
                let blocked = KeyboardShortcutsWindowController.blocks("thenSort") || SettingsWindowController.blocks("thenSort") || DuplicatesWindow.blocks("thenSort")
                return !editing && !blocked && w.canRun("thenSort", args: arg)
            case "groupBy":
                item.state = info.count > 1 && info[1] == w.activePane.folderModel.groupBy.rawValue ? .on : .off
            case "openWorkspace":
                item.state = info.count > 1 && state.currentWorkspace.map { WorkspaceList.same($0, info[1]) } == true ? .on : .off
            case "sortSource":
                item.title = FolderSort.describe(w.activePane.sortSource)
                return false
            case "copyToOther", "moveToOther":
                // Edit > Copy to Lisbon Offsite: the folder in the other pane, as it is when the menu opens.
                item.title = w.otherPaneTitle(info[0])
                item.toolTip = w.otherPaneTip
            case "hideItems", "showItems":
                // File > Hide File: Show File on a hidden one, grey when neither can do anything.
                let choice = w.activePane.hasSelection ? FileOps.hideChoice(w.activePane.selectedItems) : nil
                item.title = choice?.title ?? "Hide File"
                item.representedObject = [choice?.hide == false ? "showItems" : "hideItems"]
                if choice == nil { return false }
            case "terminalHere":
                item.title = CommandCatalog.title("terminalHere", args: nil)
            case "togglePathBar", "toggleTransfers", "toggleToolbar", "toggleToolbarLabels", "togglePreview", "toggleSidebar",
                 "comparePanes", "compareDifferencesOnly":
                item.state = w.isOn(info[0]) ? .on : .off
            default: break
            }
        }
        if KeyboardShortcutsWindowController.blocks(info[0]) || SettingsWindowController.blocks(info[0]) || DuplicatesWindow.blocks(info[0]) { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView, NSApp.keyWindow?.windowController is BrowserWindowController {
            return Self.commandsWhileEditing.contains(info[0])
        }
        // Cloud commands: only for a selection in a cloud folder.
        if ["cloudDownload", "cloudRemoveDownload", "pauseAllTransfers", "resumeAllTransfers", "transferHistory",
            "groupBy", "collapseGroups", "expandGroups", "updateWorkspace", "comparePanes", "compareSelectDifferences", "nextDifference", "previousDifference", "compareDifferencesOnly",
            "sortReset", "sortUseAsDefault", "findDuplicates"].contains(info[0]) {
            return activeWindow?.canRun(info[0]) ?? false
        }
        if let w = activeWindow, w.archiveRefusal(for: info[0], args: info.count > 1 ? info[1] : nil) != nil { return false }
        return activeWindow != nil
    }

    /// The text view being edited in the front window (path field, rename, a Settings field), if any.
    private var editedText: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    /// Edit > Undo: text being edited undoes its typing; else Filee's last file operation (a paste, a move, a rename…).
    @objc func menuUndo(_ sender: Any?) {
        // The text's own route (the window's `undo:`), which also ends its typing group; the manager itself if none answers.
        if let text = editedText {
            if !text.tryToPerform(Selector(("undo:")), with: sender) { text.undoManager?.undo() }
            return
        }
        if KeyboardShortcutsWindowController.hasKeyboard {
            KeyboardShortcutsWindowController.shared.undoFromMenu()
            return
        }
        if SettingsWindowController.hasKeyboard {
            SettingsWindowController.shared.undoActionFromMenu()
            return
        }
        activeWindow?.perform("undo")
    }

    @objc func menuRedo(_ sender: Any?) {
        // The text's own route (the window's `redo:`), which also ends its typing group; the manager itself if none answers.
        if let text = editedText {
            if !text.tryToPerform(Selector(("redo:")), with: sender) { text.undoManager?.redo() }
            return
        }
        if KeyboardShortcutsWindowController.hasKeyboard || SettingsWindowController.hasKeyboard { return }
        activeWindow?.perform("redo")
    }

    @objc func menuCommand(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String], let w = activeWindow,
              !KeyboardShortcutsWindowController.blocks(info[0]), !SettingsWindowController.blocks(info[0]), !DuplicatesWindow.blocks(info[0]) else { return }
        w.perform(info[0], args: info.count > 1 ? info[1] : nil)
    }
}

/// Go > Recent Folders (SPEC 6): the last 10 folders either pane showed, newest first. A click opens one in the active pane.
final class RecentFoldersMenu: NSObject, NSMenuDelegate {
    static let shared = RecentFoldersMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu)
    }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let app = AppDelegate.shared!
        let list = RecentFolders.shown(app.state.recent.map(\.expandingHome)) { p in
            p.hasPrefix("/Volumes/") || FileManager.default.fileExists(atPath: p)
        }
        if list.isEmpty {
            let none = NSMenuItem(title: "No Recent Folders", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for p in list {
            let it = ClosureMenuItem(title: p == "/" ? "Macintosh HD" : (p as NSString).lastPathComponent.singleLine) {
                guard let w = AppDelegate.shared.activeWindow else { return }
                w.activePane.navigate(to: p)
                w.activePane.focusContent()
            }
            it.toolTip = p.abbreviatingHome
            it.image = Icons.symbol("folder")
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Clear Menu") { AppDelegate.shared.clearRecent() })
    }
}
