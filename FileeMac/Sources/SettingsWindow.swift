import AppKit
import FileeCore
import UniformTypeIdentifiers

/// The Settings window (⌘,): a toolbar of panes (General / Window / Browser / Sidebar / Features /
/// Appearance / Finder). Every control writes the same key the menus, the command bar and
/// settings.json use: settings.json keys go through `AppDelegate.updateSettings`, the window layout
/// (state.json) goes through the active window's own commands, so a menu item and its Settings
/// control never disagree.
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    static let shared = SettingsWindowController()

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
    // Features pane
    private var vimKeysSwitch: NSSwitch?
    private var terminalAppField: NSTextField?
    private var defaultConflictPopup: NSPopUpButton?
    // Appearance pane
    private var fontNameField: NSTextField?
    private var fontSizeSlider: NSSlider?
    private var uiFontNameField: NSTextField?
    private var sidebarFontSizeSlider: NSSlider?
    private var thumbnailSizeSlider: NSSlider?
    private var newTodayMarkerSwitch: NSSwitch?
    private var windowCornersPopup: NSPopUpButton?
    private var cornerRadiusSlider: NSSlider?
    private var fontSizeValueLabel: NSTextField?
    private var sidebarFontSizeValueLabel: NSTextField?
    private var thumbnailSizeValueLabel: NSTextField?
    private var cornerRadiusValueLabel: NSTextField?
    private var themePopup: NSPopUpButton?
    private var sizeUnitPopup: NSPopUpButton?
    private var hideTabBarSwitch: NSSwitch?
    // Window pane (state.json: the active window's layout)
    private var commandBarSwitch: NSSwitch?
    private var sidebarSwitch: NSSwitch?
    private var previewSwitch: NSSwitch?
    private var dualPaneSwitch: NSSwitch?
    private var sidebarWidthSlider: NSSlider?
    private var sidebarWidthValueLabel: NSTextField?
    // Browser pane: list columns
    private var columnChecks: [ListColumn: NSButton] = [:]
    // Sidebar pane
    private var favouritesTable: SettingsListTable?
    private var jumpsTable: SettingsListTable?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 480, height: 300))
        // Width stays fixed; height is sized per pane in selectPane(_:), from that pane's own content —
        // Appearance (the tallest) needs far more than General's single switch.
        window.contentMinSize = NSSize(width: 480, height: 150)
        window.contentMaxSize = NSSize(width: 480, height: 900)
        super.init(window: window)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        if #available(macOS 11.0, *) { window.toolbarStyle = .preference }
        window.toolbar = toolbar
        buildPanes()
        toolbar.selectedItemIdentifier = .init("general")
        window.contentView = panes["general"]
        resizeToFit(panes["general"])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the window, bringing it forward if already open, and refreshes every
    /// toggle from live OS/settings state (another app, or Terminal, may have changed
    /// it while the window was closed).
    func show() {
        refresh()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
        vimKeysSwitch?.state = Theme.settings.vimKeys ? .on : .off
        terminalAppField?.stringValue = Theme.settings.terminalApp
        if let idx = defaultConflictOptions.firstIndex(of: Theme.settings.defaultConflictChoice) { defaultConflictPopup?.selectItem(at: idx) }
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
        for (c, b) in columnChecks { b.state = Theme.settings.columns.contains(c.rawValue) ? .on : .off }
        favouritesTable?.rows = Theme.settings.favourites.map { [$0.name, $0.path] }
        jumpsTable?.rows = Theme.settings.jumps.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        refreshLayout()
    }

    /// The Window pane: the active window's layout, as its menus and command bar show it.
    private func refreshLayout() {
        guard let w = AppDelegate.shared.activeWindow else { return }
        commandBarSwitch?.state = w.toolbarVisible ? .on : .off
        sidebarSwitch?.state = w.sidebarVisible ? .on : .off
        previewSwitch?.state = w.previewVisible ? .on : .off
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
                title: "Show the command bar",
                caption: "The row of buttons under the title bar: file commands, Sort, views, panes, sidebar. "
                    + "Also View > Show or Hide Toolbar.",
                initial: AppDelegate.shared.state.toolbarVisible,
                store: { self.commandBarSwitch = $0 },
                action: #selector(toggleCommandBar(_:))),
            labeledSwitch(
                title: "Show the sidebar",
                caption: "Favourites, volumes, recent folders and the Drop Stack. Also ⌘B.",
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
                title: "Dual pane",
                caption: "2 panes side by side (⌘2), or 1 (⌘1). Drag the line between them to give one more room.",
                initial: AppDelegate.shared.state.dualPane,
                store: { self.dualPaneSwitch = $0 },
                action: #selector(toggleDualPane(_:))),
            captioned(buttonRow(titles: ["Make Panes Equal Width"], actions: [#selector(equalPanes(_:))]),
                      caption: "Also a double-click on the line between the panes, or View > Make Panes Equal Width. "
                        + "These apply to the front window and come back at the next launch."),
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
        panes["browser"] = paneView(title: "Browser", rows: [
            labeledSwitch(
                title: "Show hidden files by default",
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
            buttonRow(titles: ["Edit keybindings.json…", "Edit actions.json…"],
                      actions: [#selector(editKeybindings(_:)), #selector(editActions(_:))]),
            labeledPicker(
                title: "Default conflict policy:",
                options: [(nil, "Always Ask"), (.keepBoth, "Keep Both"), (.replace, "Replace"), (.skip, "Skip")] as [(ConflictChoice?, String)],
                initial: Theme.settings.defaultConflictChoice,
                store: { self.defaultConflictPopup = $0 },
                action: #selector(changeDefaultConflictChoice(_:))),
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
            labeledPicker(
                title: "Window corners:",
                options: [("rounded", "Rounded"), ("square", "Square")],
                initial: Theme.settings.windowCorners,
                store: { self.windowCornersPopup = $0 },
                action: #selector(changeWindowCorners(_:))),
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
        heading.font = .boldSystemFont(ofSize: 15)
        let stack = NSStackView(views: [heading] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
        ])
        return container
    }

    private func placeholderPane() -> NSView {
        let label = NSTextField(labelWithString: "Nothing here yet.")
        label.textColor = .secondaryLabelColor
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
        toggle.state = initial ? .on : .off
        toggle.target = self
        toggle.action = action
        store(toggle)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [toggle, titleLabel])
        row.orientation = .horizontal
        row.spacing = 8
        let captionLabel = NSTextField(wrappingLabelWithString: caption)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.font = .systemFont(ofSize: 11)
        captionLabel.preferredMaxLayoutWidth = 408
        let column = NSStackView(views: [row, captionLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        return column
    }

    /// 1 labeled popup, title + choices, stacked like labeledSwitch.
    private func labeledPicker<T: Hashable>(title: String, options: [(T, String)], initial: T,
                                             store: (NSPopUpButton) -> Void, action: Selector) -> NSView {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (_, label) in options { popup.addItem(withTitle: label) }
        if let idx = options.firstIndex(where: { $0.0 == initial }) { popup.selectItem(at: idx) }
        popup.target = self
        popup.action = action
        store(popup)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [titleLabel, popup])
        row.orientation = .horizontal
        row.spacing = 8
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
        let valueLabel = NSTextField(labelWithString: "\(Int(initial.rounded()))")
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true
        valueLabelStore(valueLabel)
        let titleLabel = NSTextField(labelWithString: title)
        let row = NSStackView(views: [titleLabel, slider, valueLabel])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    /// 1 labeled text field, title + field, stacked like labeledPicker.
    /// What a field's Choose… button picks, so a path, an app or a font is never typed by hand.
    enum Choose { case folder, app, font }

    private func labeledTextField(title: String, initial: String,
                                   store: (NSTextField) -> Void, action: Selector, choose: Choose? = nil) -> NSView {
        let field = NSTextField(string: initial)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 180).isActive = true
        field.target = self
        field.action = action
        store(field)
        let titleLabel = NSTextField(labelWithString: title)
        var views: [NSView] = [titleLabel, field]
        if let choose {
            let b = ClosureButton(symbol: "ellipsis", tip: "Choose…") { [weak self, weak field] in
                guard let self, let field else { return }
                self.choose(choose, for: field)
            }
            b.title = "Choose…"
            b.imagePosition = .noImage
            b.isBordered = true
            b.bezelStyle = .rounded
            views.append(b)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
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
        row.spacing = 8
        return row
    }

    /// A control row with a small grey caption under it, like labeledSwitch's.
    private func captioned(_ view: NSView, caption: String) -> NSView {
        let captionLabel = NSTextField(wrappingLabelWithString: caption)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.font = .systemFont(ofSize: 11)
        captionLabel.preferredMaxLayoutWidth = 408
        let column = NSStackView(views: [view, captionLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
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
                v.spacing = 6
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
        jumpsTable = t
        return t
    }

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
        case .folder, .app:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = kind == .folder
            panel.canChooseFiles = kind == .app
            panel.allowsMultipleSelection = false
            if kind == .app {
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
            } else {
                panel.directoryURL = URL(fileURLWithPath: field.stringValue.expandingHome)
            }
            guard let w = window else { return }
            panel.beginSheetModal(for: w) { [weak self, weak field] r in
                guard r == .OK, let url = panel.url, let field, let self else { return }
                field.stringValue = kind == .app ? url.deletingPathExtension().lastPathComponent : url.path.abbreviatingHome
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

    @objc private func toggleVimKeys(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.vimKeys = sender.state == .on }
    }

    @objc private func changeTerminalApp(_ sender: NSTextField) {
        AppDelegate.shared.updateSettings { $0.terminalApp = sender.stringValue }
    }

    @objc private func editKeybindings(_ sender: NSButton) {
        AppDelegate.shared.openConfig(AppDelegate.shared.config.keybindingsURL)
    }

    @objc private func editActions(_ sender: NSButton) {
        AppDelegate.shared.openConfig(AppDelegate.shared.config.actionsURL)
    }

    private let defaultConflictOptions: [ConflictChoice?] = [nil, .keepBoth, .replace, .skip]

    @objc private func changeDefaultConflictChoice(_ sender: NSPopUpButton) {
        guard defaultConflictOptions.indices.contains(sender.indexOfSelectedItem) else { return }
        AppDelegate.shared.updateSettings { $0.defaultConflictChoice = self.defaultConflictOptions[sender.indexOfSelectedItem] }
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

    @objc private func toggleHideSingleTabBar(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.hideSingleTabBar = sender.state == .on }
    }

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
        layoutCommand("toggleSidebar", wanted: sender.state == .on) { $0.sidebarVisible }
    }

    @objc private func togglePreview(_ sender: NSSwitch) {
        layoutCommand("togglePreview", wanted: sender.state == .on) { $0.previewVisible }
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

    // MARK: QA

    /// QA (qa.py): shows a pane without taking the focus (QA never activates Filee) and returns its view to draw.
    func qaShow(pane id: String) -> NSView? {
        guard let pane = panes[id], let window else { return nil }
        refresh()
        window.contentView = pane
        window.toolbar?.selectedItemIdentifier = .init(id)
        resizeToFit(pane)
        window.orderFront(nil)
        pane.layoutSubtreeIfNeeded()
        return pane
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
        case "sidebar": return flip(sidebarSwitch)
        case "preview": return flip(previewSwitch)
        case "dualPane": return flip(dualPaneSwitch)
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
            return false
        }
    }

    // MARK: NSToolbarDelegate

    private let toolbarInfo: [(String, String, String)] = [
        ("general", "General", "gearshape"),
        ("window", "Window", "macwindow"),
        ("browser", "Browser", "safari"),
        ("sidebar", "Sidebar", "sidebar.left"),
        ("features", "Features", "wrench.and.screwdriver"),
        ("appearance", "Appearance", "paintbrush"),
        ("finder", "Finder", "folder"),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarInfo.map { .init($0.0) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let info = toolbarInfo.first(where: { $0.0 == identifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = info.1
        item.image = NSImage(systemSymbolName: info.2, accessibilityDescription: info.1)
        item.target = self
        item.action = #selector(selectPane(_:))
        return item
    }

    @objc private func selectPane(_ sender: NSToolbarItem) {
        let pane = panes[sender.itemIdentifier.rawValue]
        window?.contentView = pane
        window?.toolbar?.selectedItemIdentifier = sender.itemIdentifier
        resizeToFit(pane)
    }

    /// Sizes the window to the pane's own content height, clamped to the screen — General's 1 switch
    /// and Appearance's ~10 controls don't fit the same fixed size.
    private func resizeToFit(_ pane: NSView?) {
        guard let window, let stack = pane?.subviews.first as? NSStackView else { return }
        let maxH = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? window.contentMaxSize.height
        let height = min(max(stack.fittingSize.height, window.contentMinSize.height), min(maxH, window.contentMaxSize.height))
        window.setContentSize(NSSize(width: 480, height: height))
    }
}

/// An editable 2-column list with + and − buttons (and ↑ ↓ when `reorderable`): Favourites and Jumps.
/// Every edit hands the whole list to `onChange`; + asks `onAdd` (a folder chooser).
final class SettingsListTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [[String]] = [] { didSet { if !editing { table.reloadData() } } }
    var onChange: (([[String]]) -> Void)?
    var onAdd: (() -> Void)?
    private let table = NSTableView()
    private var editing = false
    private let removeButton: NSButton
    private var moveButtons: [NSButton] = []

    init(title: String, columns: [(String, CGFloat)], reorderable: Bool) {
        removeButton = NSButton(title: "−", target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let heading = NSTextField(labelWithString: title + ":")
        for (i, (name, width)) in columns.enumerated() {
            let c = NSTableColumn(identifier: .init("c\(i)"))
            c.title = name
            c.width = width
            c.isEditable = true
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
        scroll.widthAnchor.constraint(equalToConstant: 432).isActive = true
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
        bar.spacing = 4
        let stack = NSStackView(views: [heading, scroll, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateButtons()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
