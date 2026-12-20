import AppKit
import FileeCore
import UniformTypeIdentifiers

/// The Settings window (⌘,): a toolbar of panes, matching Path Finder's own Settings
/// window (General / Browser / Features / Appearance / Finder). Only General (the
/// default-file-browser toggle) and Finder (hide desktop, quit Finder on launch) have
/// real content today; the rest are placeholders so the toolbar's shape is right.
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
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
    private var openZipsSwitch: NSSwitch?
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
    // Colours pane
    private var colourThemePopup: NSPopUpButton?
    private let locationRows = NSStackView()
    /// The rows scroll once they pass `locationRowsMaxHeight`: many volumes and folders still fit the window.
    private let locationScroll = NSScrollView()
    private var locationScrollHeight: NSLayoutConstraint?
    private let locationRowsMaxHeight: CGFloat = 260
    private var locationSection: NSView?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 480, height: 300))
        // Width stays fixed; height is sized per pane in selectPane(_:), from that pane's own content —
        // Appearance (the tallest) needs far more than General's single switch.
        window.contentMinSize = NSSize(width: 480, height: 150)
        window.contentMaxSize = NSSize(width: 480, height: 800)
        super.init(window: window)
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

    private func refresh() {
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
        openZipsSwitch?.state = Theme.settings.openZipsInFilee ? .on : .off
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
        refreshColours()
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
            labeledSwitch(
                title: "Open zips in Filee",
                caption: "A double-click extracts the zip next to it. Off: it opens in Archive Utility. Zips with "
                    + "unsafe paths, links or bomb sizes are always refused; zips with a password go to Archive Utility.",
                initial: Theme.settings.openZipsInFilee,
                store: { self.openZipsSwitch = $0 },
                action: #selector(toggleOpenZipsInFilee(_:))),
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

    @objc private func toggleOpenZipsInFilee(_ sender: NSSwitch) {
        AppDelegate.shared.updateSettings { $0.openZipsInFilee = sender.state == .on }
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

    // MARK: Colours (SPEC 3, Location colours: the colour theme and the Location colours)

    private let colourThemeOptions = ["accent", "location"]

    private func buildColoursPane() -> NSView {
        locationRows.orientation = .vertical
        locationRows.alignment = .leading
        locationRows.spacing = 6
        let heading = NSTextField(labelWithString: "Location colours")
        heading.font = .boldSystemFont(ofSize: 13)
        let caption = NSTextField(wrappingLabelWithString: "Each pane takes the colour of the place it shows: the bar over it, "
            + "its tabs and path, its selection. A volume keeps its sidebar colour, your Mac is blue, and a folder you add "
            + "colours everything inside it. Click a colour to change it.")
        caption.textColor = .secondaryLabelColor
        caption.font = .systemFont(ofSize: 11)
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
            locationScroll.widthAnchor.constraint(equalToConstant: 420),
        ])
        locationScrollHeight = locationScroll.heightAnchor.constraint(equalToConstant: 30)
        locationScrollHeight?.isActive = true
        let section = NSStackView(views: [heading, caption, locationScroll, add])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        locationSection = section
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
            row.spacing = 8
            locationRows.addArrangedSubview(row)
        }
        locationRows.layoutSubtreeIfNeeded()
        locationScrollHeight?.constant = min(locationRows.fittingSize.height, locationRowsMaxHeight)
        // The rows only show in the Location theme: dimmed in the accent theme, still there to set up first.
        locationSection?.alphaValue = Theme.locationTheme ? 1 : 0.55
        if window?.contentView === panes["colours"] { resizeToFit(panes["colours"]) }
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

    /// Puts a pane in this window for a screenshot (QA's settingsPane step). The window isn't ordered in: QA never
    /// brings anything to the front.
    func qaShow(pane id: String) -> NSView? {
        guard let pane = panes[id], let window else { return nil }
        refreshColours()
        window.contentView = pane
        window.toolbar?.selectedItemIdentifier = .init(id)
        resizeToFit(pane)
        pane.layoutSubtreeIfNeeded()
        return pane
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

    // MARK: NSToolbarDelegate

    private let toolbarInfo: [(String, String, String)] = [
        ("general", "General", "gearshape"),
        ("browser", "Browser", "safari"),
        ("features", "Features", "wrench.and.screwdriver"),
        ("appearance", "Appearance", "paintbrush"),
        ("colours", "Colours", "paintpalette"),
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
    /// QA: whether the Open zips in Filee switch is on, nil before the panes exist.
    var qaOpenZipsSwitchOn: Bool? { openZipsSwitch.map { $0.state == .on } }

    /// QA: a pane laid out off screen at the window's width, never shown (QA never brings Filee forward).
    func qaPane(_ id: String) -> NSView? {
        guard let pane = panes[id], pane.window == nil, let stack = pane.subviews.first as? NSStackView else { return nil }
        refresh()
        pane.setFrameSize(NSSize(width: 480, height: stack.fittingSize.height))
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    private func resizeToFit(_ pane: NSView?) {
        guard let window, let stack = pane?.subviews.first as? NSStackView else { return }
        let maxH = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? window.contentMaxSize.height
        let height = min(max(stack.fittingSize.height, window.contentMinSize.height), min(maxH, window.contentMaxSize.height))
        window.setContentSize(NSSize(width: 480, height: height))
    }
}
