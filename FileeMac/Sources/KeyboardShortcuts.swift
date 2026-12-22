import AppKit
import FileeCore

/// Help > Keyboard Shortcuts (⌘/, SPEC 4.1): every command and its keys, searchable. Click a key and press another one.
/// Each change edits the text of keybindings.json (`KeybindingEditor`), so comments and hand-written entries stay.
/// Recording on the button and asking before a key moves are Strata Files' ideas (github.com/cristipufu/strata-files).
final class KeyboardShortcutsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    static let shared = KeyboardShortcutsWindowController()
    private(set) static var created = false

    static let defaultSize = NSSize(width: 640, height: 560)
    static let minSize = NSSize(width: 480, height: 360)

    private enum RowKind: Equatable {
        case group(String)
        case command(CommandRow)
        case readOnly(ReadOnlyRow)
    }

    private struct CommandRow: Equatable {
        let id: String
        let args: String?
        let title: String
        let group: String
        let bindings: [KeyBinding]
        let defaultBindings: [KeyBinding]
        /// The Edit menu's own key (⌘C, ⌘Z…): shown, never changed.
        let menuKey: KeyChord?

        /// The keys that can be changed or removed.
        var editable: [KeyBinding] { bindings.filter { $0.chords != menuKey.map { [$0] } } }

        var isModified: Bool {
            Set(bindings.map(\.chords)) != Set(defaultBindings.map(\.chords))
        }

        var defaultSummary: String {
            if defaultBindings.isEmpty { return "no key" }
            return defaultBindings.map(\.symbols).joined(separator: ", ")
        }
    }

    private struct ReadOnlyRow: Equatable {
        let title: String
        let binding: KeyBinding
        let sourceFile: String
    }

    private struct RecordingTarget: Equatable {
        let id: String
        let args: String?
        let title: String
        /// `nil` when adding another key to the command.
        let old: [KeyChord]?
    }

    private struct PendingClash {
        let target: RecordingTarget
        let chord: KeyChord
        let other: KeyBinding
        let otherTitle: String
        let alert: NSAlert
    }

    private let searchField = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let statusLabel = label("", size: .body, color: Theme.fg2)
    private let undoButton = NSButton(title: "Undo", target: nil, action: nil)
    private let editFileButton = NSButton(title: "Edit keybindings.json…", target: nil, action: nil)
    private let restoreButton = NSButton(title: "Restore Defaults…", target: nil, action: nil)

    private var allCommandRows: [CommandRow] = []
    private var allReadOnlyRows: [ReadOnlyRow] = []
    private var rows: [RowKind] = []
    private var recording: RecordingTarget?
    private var lastUndo: (previousText: String, writtenText: String)?
    private var pendingClash: PendingClash?
    private var restoreAlert: NSAlert?
    private var statusMessage = ""
    private var statusIsError = false
    private var fileInvalid = false

    var isRecording: Bool { recording != nil }

    /// This window or one of its sheets has the keyboard. The menus act on the browser window behind it, so meanwhile
    /// they are held to the commands about the app itself (`blocks`): ⌘⌫ on a sheet must not trash the files there.
    static var hasKeyboard: Bool {
        guard created, let window = shared.window, window.isVisible else { return false }
        if QAHarness.isRunning { return qaHasKeyboard }
        return NSApp.keyWindow === window || NSApp.keyWindow?.sheetParent === window
    }

    static func blocks(_ command: String) -> Bool {
        guard hasKeyboard else { return false }
        return shared.window?.attachedSheet != nil || command == "switchPane" || !AppDelegate.commandsWhileEditing.contains(command)
    }

    var canUndo: Bool { lastUndo != nil && window?.attachedSheet == nil }
    func undoFromMenu() { if canUndo { performUndo() } }

    private init() {
        let win = KeyboardShortcutsWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Keyboard Shortcuts"
        win.isReleasedWhenClosed = false
        win.contentMinSize = Self.minSize
        super.init(window: win)
        Self.created = true
        win.delegate = self
        win.owner = self
        win.contentView = buildUI()
        if let saved = AppDelegate.shared.panelSize("shortcuts", min: Self.minSize, window: win) {
            win.setContentSize(saved)
        }
        reloadData()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        let wasVisible = window?.isVisible == true
        if !wasVisible { setStatus("") }
        reloadData()
        showWindow(nil)
        if QAHarness.isRunning {
            window?.orderFront(nil)
        } else {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        if !wasVisible { window?.center() }
        window?.makeFirstResponder(searchField)
    }

    func refreshIfVisible() {
        guard window?.isVisible == true else { return }
        reloadData()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        AppDelegate.shared.rememberPanelSize("shortcuts", window.contentRect(forFrameRect: window.frame).size)
    }

    func windowDidResignKey(_ notification: Notification) {
        stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
    }

    // MARK: UI

    private func buildUI() -> NSView {
        let root = FlippedView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        root.autoresizingMask = [.width, .height]

        let topBar = FlippedView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search commands or keys (⌘R, cmd+r)"
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search keyboard shortcuts")
        topBar.addSubview(searchField)

        let col = NSTableColumn(identifier: .init("shortcut"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("Keyboard shortcuts")
        let menu = NSMenu(title: "Shortcut")
        menu.delegate = ShortcutMenuDelegate.shared
        ShortcutMenuDelegate.shared.controller = self
        table.menu = menu

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.bg
        scroll.borderType = .noBorder

        let topSep = ColorView(Theme.line)
        topSep.translatesAutoresizingMaskIntoConstraints = false
        let bottomSep = ColorView(Theme.line)
        bottomSep.translatesAutoresizingMaskIntoConstraints = false

        let bottomBar = NSView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        undoButton.translatesAutoresizingMaskIntoConstraints = false
        undoButton.bezelStyle = .rounded
        undoButton.controlSize = .small
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        undoButton.isHidden = true

        editFileButton.translatesAutoresizingMaskIntoConstraints = false
        editFileButton.bezelStyle = .rounded
        editFileButton.target = self
        editFileButton.action = #selector(editFileClicked)

        restoreButton.translatesAutoresizingMaskIntoConstraints = false
        restoreButton.bezelStyle = .rounded
        restoreButton.target = self
        restoreButton.action = #selector(restoreClicked)

        for v in [statusLabel, undoButton, editFileButton, restoreButton] as [NSView] {
            bottomBar.addSubview(v)
        }
        for v in [topBar, topSep, scroll, bottomSep, bottomBar] as [NSView] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: root.topAnchor),

            searchField.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: Theme.Space.l),
            searchField.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -Theme.Space.l),
            searchField.topAnchor.constraint(equalTo: topBar.topAnchor, constant: Theme.Space.m),
            searchField.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -Theme.Space.m),

            topSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topSep.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            topSep.heightAnchor.constraint(equalToConstant: 1),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomSep.topAnchor),

            bottomSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSep.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomSep.heightAnchor.constraint(equalToConstant: 1),

            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: Theme.Space.l),
            statusLabel.centerYAnchor.constraint(equalTo: undoButton.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: undoButton.leadingAnchor, constant: -Theme.Space.s),

            // The message has its own row: a sentence next to 2 buttons was cut in the narrow window.
            undoButton.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: Theme.Space.s),
            undoButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -Theme.Space.l),

            editFileButton.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: Theme.Space.l),
            editFileButton.topAnchor.constraint(equalTo: undoButton.bottomAnchor, constant: Theme.Space.s),
            editFileButton.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor, constant: -Theme.Space.m),

            restoreButton.centerYAnchor.constraint(equalTo: editFileButton.centerYAnchor),
            restoreButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -Theme.Space.l),
        ])
        return root
    }

    // MARK: Data

    private struct CommandKey: Hashable {
        let id: String
        let args: String?
    }

    private func reloadData() {
        let url = AppDelegate.shared.config.keybindingsURL.resolvingSymlinksInPath()
        let fileText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        fileInvalid = !fileText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !KeybindingEditor.isValidArray(fileText)

        let defaults = CommandCatalog.defaultBindings
        let current = Keymap.shared.bindings

        var jumpBindings: [KeyBinding] = []
        var readOnly: [ReadOnlyRow] = []
        for (letter, path) in Theme.settings.jumps.sorted(by: { $0.key < $1.key }) {
            guard let a = KeyChord("cmd+j"), let b = KeyChord(letter.lowercased()) else { continue }
            let kb = KeyBinding(chords: [a, b], command: "go", args: path)
            jumpBindings.append(kb)
            readOnly.append(ReadOnlyRow(title: "Jump: \(path.abbreviatingHome)", binding: kb, sourceFile: "settings.json"))
        }
        for action in ActionRunner.shared.actions {
            guard let key = action.key, let chords = KeybindingParser.chords(key) else { continue }
            let kb = KeyBinding(chords: chords, command: "action:" + action.name, args: action.name)
            readOnly.append(ReadOnlyRow(title: action.name, binding: kb, sourceFile: "actions.json"))
        }

        var seen = Set<CommandKey>()
        var orderedKeys: [CommandKey] = []
        var catalogTitles: [CommandKey: String] = [:]
        for entry in CommandCatalog.all where !CommandCatalog.isTurnedOff(entry.id) {
            let key = CommandKey(id: entry.id, args: entry.args)
            guard seen.insert(key).inserted else { continue }
            orderedKeys.append(key)
            catalogTitles[key] = entry.title
        }

        // Also include user-written bindings from keybindings.json whose (id, args) isn't in the catalogue.
        for b in current where !b.command.hasPrefix("-") && !b.command.hasPrefix("action:") && !jumpBindings.contains(b) {
            if CommandCatalog.isTurnedOff(b.command) { continue }
            let key = CommandKey(id: b.command, args: b.args)
            if seen.insert(key).inserted {
                orderedKeys.append(key)
                let fallback = CommandCatalog.title(b.command, args: b.args)
                catalogTitles[key] = (b.args.map { "\(fallback) (\($0))" }) ?? fallback
            }
        }

        let editableDefaults = defaults.filter { !jumpBindings.contains($0) }
        let editableCurrent = current.filter { !jumpBindings.contains($0) && !$0.command.hasPrefix("action:") }

        var commandRows: [CommandRow] = []
        for key in orderedKeys {
            let title = catalogTitles[key] ?? CommandCatalog.title(key.id, args: key.args)
            let group = CommandCatalog.group(of: key.id)
            var defs = editableDefaults.filter { $0.command == key.id && $0.args == key.args }
            var cur = editableCurrent.filter { $0.command == key.id && $0.args == key.args }
            // The Edit menu's own keys work whatever the file says (⌘C isn't even in the key map).
            let menuKey = key.args == nil ? KeybindingRules.menuKeys[key.id] : nil
            if let menuKey {
                let own = KeyBinding(chords: [menuKey], command: key.id)
                if !defs.contains(own) { defs.insert(own, at: 0) }
                if !cur.contains(own) { cur.insert(own, at: 0) }
            }
            commandRows.append(CommandRow(id: key.id, args: key.args, title: title, group: group, bindings: cur,
                                          defaultBindings: defs, menuKey: menuKey))
        }

        allCommandRows = commandRows
        allReadOnlyRows = readOnly
        applyFilter()
    }

    private func applyFilter() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactQuery = query.replacingOccurrences(of: " ", with: "")
        var grouped: [String: [RowKind]] = [:]

        for row in allCommandRows {
            if !query.isEmpty && !matches(row: row, query: query, compact: compactQuery) { continue }
            grouped[row.group, default: []].append(.command(row))
        }
        let readOnlyGroup = "Set in settings.json and actions.json"
        for row in allReadOnlyRows {
            if !query.isEmpty && !matches(row: row, query: query, compact: compactQuery) { continue }
            grouped[readOnlyGroup, default: []].append(.readOnly(row))
        }

        var out: [RowKind] = []
        for groupName in CommandCatalog.groupOrder {
            guard let items = grouped[groupName], !items.isEmpty else { continue }
            out.append(.group(groupName))
            out.append(contentsOf: items)
        }
        rows = out
        table.reloadData()
        updateStatusBar()
    }

    private func matches(row: CommandRow, query: String, compact: String) -> Bool {
        if row.title.lowercased().contains(query) || row.group.lowercased().contains(query) { return true }
        for b in row.bindings {
            if matches(binding: b, query: query, compact: compact) { return true }
        }
        return false
    }

    private func matches(row: ReadOnlyRow, query: String, compact: String) -> Bool {
        let group = "set in settings.json and actions.json"
        if row.title.lowercased().contains(query) || group.contains(query) || row.sourceFile.lowercased().contains(query) { return true }
        return matches(binding: row.binding, query: query, compact: compact)
    }

    private func matches(binding: KeyBinding, query: String, compact: String) -> Bool {
        let sym = binding.symbols.lowercased()
        let text = binding.chords.map(\.description).joined(separator: " ").lowercased()
        if sym.contains(query) || text.contains(query) { return true }
        if sym.replacingOccurrences(of: " ", with: "").contains(compact) { return true }
        if text.replacingOccurrences(of: " ", with: "").contains(compact) { return true }
        return false
    }

    private static let invalidFile = "keybindings.json isn't valid JSON: fix it with Edit keybindings.json…"

    private func updateStatusBar() {
        if fileInvalid && statusMessage.isEmpty {
            statusLabel.stringValue = Self.invalidFile
            statusLabel.textColor = Theme.dangerText
        } else if statusMessage.isEmpty {
            statusLabel.stringValue = rows.isEmpty ? "No command or key matches “\(searchField.stringValue)”." : "Click a key to change it."
            statusLabel.textColor = Theme.muted
        } else {
            statusLabel.stringValue = statusMessage
            statusLabel.textColor = statusIsError ? Theme.dangerText : Theme.fg2
        }
        statusLabel.toolTip = statusLabel.stringValue.isEmpty ? nil : statusLabel.stringValue
        undoButton.isHidden = lastUndo == nil
    }

    private func setStatus(_ text: String, error: Bool = false) {
        statusMessage = text
        statusIsError = error
        updateStatusBar()
        // VoiceOver says what changed, or why a key was refused: the message is far from the button.
        if !text.isEmpty, let window {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    // MARK: Recording & Editing

    private func startRecording(_ target: RecordingTarget) {
        keepKeyboard(onRowOf: target.id, args: target.args)
        recording = target
        setStatus("Type a key for “\(target.title)”. Esc cancels, ⌫ removes.")
        table.reloadData()
    }

    /// A key or reset button pressed from the keyboard goes when the rows are made again: its row takes the keyboard, so
    /// ↩, the arrows and Tab go on from there.
    private func keepKeyboard(onRowOf id: String, args: String?) {
        guard let button = window?.firstResponder as? NSButton, button.isDescendant(of: table),
              let i = rows.firstIndex(where: { if case .command(let c) = $0 { return c.id == id && c.args == args } else { return false } }) else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
        window?.makeFirstResponder(table)
    }

    func stopRecording() {
        guard recording != nil else { return }
        recording = nil
        table.reloadData()
    }

    func handleMouseDown(in window: NSWindow, at pointInWindow: NSPoint) {
        guard recording != nil else { return }
        let hit = window.contentView?.hitTest(pointInWindow)
        if let btn = hit as? KeyCapButton, btn.isRecordingCap { return }
        stopRecording()
        setStatus("")
        // The rows were made again: in place before the click looks for the key under it.
        table.layoutSubtreeIfNeeded()
    }

    /// Processes a real `NSEvent` captured by `KeyboardShortcutsWindow`.
    /// Returns `true` when the recorder consumed the event.
    @discardableResult
    func handleRecordedEvent(_ event: NSEvent) -> Bool {
        guard let target = recording,
              let raw = Keymap.chord(from: event) else { return false }
        let chord = Keymap.normalise(raw)
        let plain = !chord.cmd && !chord.ctrl && !chord.alt && !chord.shift

        if plain && chord.key == "escape" {
            stopRecording()
            setStatus("")
            return true
        }
        if plain && (chord.key == "backspace" || chord.key == "delete") {
            stopRecording()
            if let old = target.old {
                performRemove(old, id: target.id, args: target.args, title: target.title)
            } else {
                setStatus("")
            }
            return true
        }
        if let reason = KeybindingRules.reserved(chord) {
            refuse(reason)
            return true
        }
        if !KeybindingRules.usable(chord, defaults: CommandCatalog.defaultBindings) {
            refuse("Add ⌘ or ⌃, or use a function key: a plain key is for typing in the file list.")
            return true
        }
        if target.old == [chord] {
            stopRecording()
            setStatus("")
            return true
        }

        switch owner(of: chord, for: target) {
        case .free:
            stopRecording()
            performReplace(old: target.old, with: chord, id: target.id, args: target.args, title: target.title)
        case .fixed(let reason):
            refuse(reason)
        case .command(let other):
            stopRecording()
            presentClashSheet(target: target, chord: chord, other: other)
        }
        return true
    }

    private func refuse(_ reason: String) {
        setStatus(reason, error: true)
        NSSound.beep()
    }

    private enum Owner {
        case free
        /// Another command has it and can give it up.
        case command(KeyBinding)
        /// It can't be taken, and why.
        case fixed(String)
    }

    /// Who has a key now, in the file as it is on disk: another app may have saved it a moment ago.
    private func owner(of chord: KeyChord, for target: RecordingTarget) -> Owner {
        AppDelegate.shared.reloadKeybindings()
        // Custom actions first: their key wins in the key map, and it can't be taken here.
        let all = Keymap.shared.actionBindings + Keymap.shared.bindings
        switch KeybindingRules.clash(chord, bindings: all, for: target.id, args: target.args) {
        case nil: return .free
        case .sequence(let seq):
            return .fixed("\(chord.symbols) starts \(seq.symbols) (\(displayTitle(of: seq))). It can't be used alone.")
        case .command(let other) where other.command.hasPrefix("action:"):
            return .fixed("\(chord.symbols) is used by “\(displayTitle(of: other))” (set in actions.json).")
        case .command(let other): return .command(other)
        }
    }

    /// Keys the menus would answer for the browser window behind this one (`blocks` stops the commands themselves): a
    /// beep says they do nothing here, and ⌘Z undoes the last change in this window.
    func keepsFromMenus(_ event: NSEvent) -> Bool {
        guard let raw = Keymap.chord(from: event) else { return false }
        let chord = Keymap.normalise(raw)
        // Edit > Undo and Redo keep their keys whatever keybindings.json says.
        let isUndo = chord == KeybindingRules.menuKeys["undo"]
        if isUndo || chord == KeybindingRules.menuKeys["redo"] {
            if window?.firstResponder is NSTextView { return false }
            if isUndo, canUndo { performUndo() } else { NSSound.beep() }
            return true
        }
        guard let b = Keymap.shared.bindings.last(where: { $0.chords == [chord] }) else { return false }
        if CommandCatalog.textCommands.contains(b.command), window?.firstResponder is NSTextView { return false }
        guard Self.blocks(b.command) else { return false }
        guard chord.cmd || chord.ctrl || chord.key.hasPrefix("f") && chord.key.count > 1 else { return false }
        NSSound.beep()
        return true
    }

    /// ↩ on a selected row changes its key, so the list works without the mouse (and ↩ never opens the files behind).
    func recordSelectedRow() -> Bool {
        guard window?.firstResponder === table else { return false }
        if rows.indices.contains(table.selectedRow), case .command(let cmd) = rows[table.selectedRow] {
            startRecording(RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: cmd.editable.first?.chords))
        }
        return true
    }

    /// Empties the search field; false when it was empty already.
    func clearSearch() -> Bool {
        guard !searchField.stringValue.isEmpty else { return false }
        searchField.stringValue = ""
        applyFilter()
        return true
    }

    private func displayTitle(of binding: KeyBinding) -> String {
        if binding.command.hasPrefix("action:") {
            return binding.args ?? String(binding.command.dropFirst(7))
        }
        if binding.chords.count > 1, binding.chords.first == KeyChord("cmd+j"), let path = binding.args {
            return "Jump: \(path.abbreviatingHome)"
        }
        return CommandCatalog.title(binding.command, args: binding.args)
    }

    private func presentClashSheet(target: RecordingTarget, chord: KeyChord, other: KeyBinding) {
        guard let window else { return }
        let otherTitle = displayTitle(of: other)
        let kept = Keymap.shared.bindings.filter {
            $0.command == other.command && $0.args == other.args && $0.chords != [chord]
        }
        let alert = NSAlert()
        alert.messageText = "\(chord.symbols) is used by “\(otherTitle)”"
        if kept.isEmpty {
            alert.informativeText = "Use it for “\(target.title)” instead? “\(otherTitle)” will have no key."
        } else {
            let keptText = kept.map(\.symbols).joined(separator: ", ")
            alert.informativeText = "Use it for “\(target.title)” instead? “\(otherTitle)” will keep \(keptText)."
        }
        alert.addButton(withTitle: "Use Here")
        alert.addButton(withTitle: "Cancel")
        pendingClash = PendingClash(target: target, chord: chord, other: other, otherTitle: otherTitle, alert: alert)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.pendingClash = nil
            if response == .alertFirstButtonReturn {
                // The file may have changed while the sheet was open: the answer was about `other` only.
                switch self.owner(of: chord, for: target) {
                case .command(let now) where now != other:
                    // Once this sheet has gone.
                    DispatchQueue.main.async { self.presentClashSheet(target: target, chord: chord, other: now) }
                case .fixed(let reason): self.refuse(reason)
                case .free, .command:
                    self.performReplace(old: target.old, with: chord, id: target.id, args: target.args, title: target.title)
                }
            } else {
                self.setStatus("Cancelled. “\(otherTitle)” kept \(chord.symbols).")
            }
        }
    }

    private func applyFileEdit(successMessage: String, _ edit: (String, [KeyBinding]) throws -> String) -> Bool {
        if OperationCenter.shared.readOnly {
            setStatus("Read-only mode (FILEE_READONLY=1): nothing was changed", error: true)
            NSSound.beep()
            return false
        }
        let url = AppDelegate.shared.config.keybindingsURL.resolvingSymlinksInPath()
        let previousText: String
        if FileManager.default.fileExists(atPath: url.path) {
            // A file that can't be read is never written over.
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                setStatus("keybindings.json can't be read: nothing was changed", error: true)
                NSSound.beep()
                return false
            }
            previousText = text
        } else {
            previousText = CommandCatalog.defaultFileText
        }
        let defaults = CommandCatalog.defaultBindings
        let newText: String
        do {
            newText = try edit(previousText, defaults)
        } catch {
            fileInvalid = !KeybindingEditor.isValidArray(previousText)
            setStatus(fileInvalid ? Self.invalidFile : error.localizedDescription, error: true)
            NSSound.beep()
            return false
        }
        AppDelegate.shared.config.write(newText, to: url)
        guard (try? String(contentsOf: url, encoding: .utf8)) == newText else {
            setStatus("keybindings.json couldn't be saved: nothing was changed", error: true)
            NSSound.beep()
            return false
        }
        lastUndo = (previousText: previousText, writtenText: newText)
        fileInvalid = false
        AppDelegate.shared.reloadKeybindings()
        setStatus(successMessage)
        return true
    }

    @discardableResult
    private func performReplace(old: [KeyChord]?, with chord: KeyChord, id: String, args: String?, title: String) -> Bool {
        applyFileEdit(successMessage: "\(title) is now \(chord.symbols)") { text, defaults in
            try KeybindingEditor.replace(fileText: text, defaults: defaults, old: old, with: chord, id: id, args: args)
        }
    }

    @discardableResult
    private func performRemove(_ chords: [KeyChord], id: String, args: String?, title: String) -> Bool {
        let removed = chords.map(\.symbols).joined(separator: " ")
        return applyFileEdit(successMessage: "Removed \(removed) from \(title)") { text, defaults in
            try KeybindingEditor.remove(fileText: text, defaults: defaults, chords: chords, id: id, args: args)
        }
    }

    @discardableResult
    private func performReset(id: String, args: String?, title: String, defaultSummary: String) -> Bool {
        // Its default key may have gone to another command: say who gives it back.
        AppDelegate.shared.reloadKeybindings()
        let defaults = CommandCatalog.defaultBindings.filter { $0.command == id && $0.args == args }.map(\.chords)
        let losers = Keymap.shared.bindings.filter { defaults.contains($0.chords) && !($0.command == id && $0.args == args) }
        var note = losers.isEmpty ? "" : ", taken from " + losers.map { "“\(displayTitle(of: $0))”" }.joined(separator: " and ")
        if let action = defaults.compactMap({ Keymap.shared.action(on: $0) }).first {
            note += ", but “\(displayTitle(of: action))” (actions.json) uses \(action.symbols)"
        }
        return applyFileEdit(successMessage: "\(title) is back to \(defaultSummary)\(note)") { text, defaults in
            try KeybindingEditor.reset(fileText: text, defaults: defaults, id: id, args: args)
        }
    }

    @objc private func undoClicked() {
        _ = performUndo()
    }

    @discardableResult
    private func performUndo() -> Bool {
        if OperationCenter.shared.readOnly {
            setStatus("Read-only mode (FILEE_READONLY=1): nothing was changed", error: true)
            NSSound.beep()
            return false
        }
        guard let u = lastUndo else { return false }
        let url = AppDelegate.shared.config.keybindingsURL.resolvingSymlinksInPath()
        guard (try? String(contentsOf: url, encoding: .utf8)) == u.writtenText else {
            lastUndo = nil
            setStatus("Can't undo: keybindings.json changed outside this window.", error: true)
            return false
        }
        AppDelegate.shared.config.write(u.previousText, to: url)
        // Not saved: the change can still be undone once the folder can be written again.
        guard (try? String(contentsOf: url, encoding: .utf8)) == u.previousText else {
            refuse("keybindings.json couldn't be saved: nothing was undone")
            return false
        }
        lastUndo = nil
        AppDelegate.shared.reloadKeybindings()
        setStatus("Undid the last shortcut change.")
        return true
    }

    @objc private func editFileClicked() {
        stopRecording()
        AppDelegate.shared.openConfig(AppDelegate.shared.config.keybindingsURL)
    }

    @objc private func restoreClicked() {
        stopRecording()
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Restore all shortcuts to defaults?"
        alert.informativeText = "Every change in keybindings.json will be removed. Comments are kept, and you can undo."
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        restoreAlert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.restoreAlert = nil
            guard response == .alertFirstButtonReturn else { return }
            _ = self.applyFileEdit(successMessage: "All shortcuts restored to defaults.") { text, defaults in
                try KeybindingEditor.resetAll(fileText: text, defaults: defaults)
            }
        }
    }

    // MARK: NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        stopRecording()
        applyFilter()
    }

    // MARK: NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .group = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 28 }
        if case .group = rows[row] { return 26 }
        return 32
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard rows.indices.contains(row) else { return nil }
        if case .group = rows[row] { return ShortcutGroupRowView() }
        return ShortcutRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .group(let title):
            let cell = ShortcutGroupCell()
            cell.titleLabel.stringValue = title
            return cell

        case .command(let cmd):
            let cell = ShortcutCommandCell()
            let recordingThisAdd = recording == RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: nil)
            let caps: [KeyCapDescriptor]
            if cmd.bindings.isEmpty {
                caps = [KeyCapDescriptor(
                    title: recordingThisAdd ? "Type a key…" : "Add",
                    muted: !recordingThisAdd,
                    isRecording: recordingThisAdd,
                    accessibilityLabel: "Key for \(cmd.title)",
                    accessibilityValue: recordingThisAdd ? "Type a key…" : "None",
                    onClick: { [weak self] in
                        self?.startRecording(RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: nil))
                    }
                )]
            } else {
                var list = cmd.bindings.map { b -> KeyCapDescriptor in
                    if b.chords == cmd.menuKey.map({ [$0] }) {
                        return KeyCapDescriptor(title: b.symbols, muted: true, isRecording: false, enabled: false,
                                                accessibilityLabel: "Key for \(cmd.title)", accessibilityValue: b.symbols,
                                                toolTip: "The Edit menu's own key, for text too: it can't be changed", onClick: {})
                    }
                    let isRec = recording == RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: b.chords)
                    // A custom action on the same key wins: this one does nothing until either moves.
                    let action = Keymap.shared.action(on: b.chords).map { "“\(displayTitle(of: $0))” in actions.json uses this key" }
                    return KeyCapDescriptor(
                        title: isRec ? "Type a key…" : b.symbols,
                        muted: action != nil && !isRec,
                        isRecording: isRec,
                        accessibilityLabel: "Key for \(cmd.title)",
                        accessibilityValue: isRec ? "Type a key…" : b.symbols + (action.map { ", " + $0 } ?? ""),
                        toolTip: action,
                        onClick: { [weak self] in
                            self?.startRecording(RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: b.chords))
                        }
                    )
                }
                if recordingThisAdd {
                    list.append(KeyCapDescriptor(
                        title: "Type a key…",
                        muted: false,
                        isRecording: true,
                        accessibilityLabel: "Key for \(cmd.title)",
                        accessibilityValue: "Type a key…",
                        onClick: {}
                    ))
                }
                caps = list
            }
            let resetTip = "Back to \(cmd.defaultSummary)"
            cell.configure(
                title: cmd.title,
                caps: caps,
                toolTip: nil,
                showReset: cmd.isModified,
                resetTip: resetTip,
                onReset: { [weak self] in
                    self?.keepKeyboard(onRowOf: cmd.id, args: cmd.args)
                    self?.stopRecording()
                    _ = self?.performReset(id: cmd.id, args: cmd.args, title: cmd.title, defaultSummary: cmd.defaultSummary)
                }
            )
            return cell

        case .readOnly(let ro):
            let cell = ShortcutCommandCell()
            let tip = "Set in \(ro.sourceFile)"
            let cap = KeyCapDescriptor(
                title: ro.binding.symbols,
                muted: true,
                isRecording: false,
                enabled: false,
                accessibilityLabel: "Key for \(ro.title)",
                accessibilityValue: ro.binding.symbols,
                toolTip: tip,
                onClick: {}
            )
            cell.configure(
                title: ro.title,
                caps: [cap],
                toolTip: tip,
                showReset: false,
                resetTip: "",
                onReset: {}
            )
            return cell
        }
    }

    // MARK: Context Menu

    fileprivate func fillContextMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .group:
            return
        case .readOnly(let ro):
            if ro.sourceFile == "actions.json" {
                menu.addItem(ClosureMenuItem(title: "Edit Action…") {
                    SettingsWindowController.shared.editAction(named: ro.title)
                })
                menu.addItem(.separator())
            }
            let item = NSMenuItem(title: "Set in \(ro.sourceFile)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        case .command(let cmd):
            let record = { [weak self] (old: [KeyChord]?) in
                self?.startRecording(RecordingTarget(id: cmd.id, args: cmd.args, title: cmd.title, old: old))
            }
            if cmd.editable.isEmpty, cmd.menuKey != nil {
                let fixed = NSMenuItem(title: "Change Key…", action: nil, keyEquivalent: "")
                fixed.isEnabled = false
                menu.addItem(fixed)
            } else {
                menu.addItem(ClosureMenuItem(title: "Change Key…") { record(cmd.editable.first?.chords) })
            }
            menu.addItem(ClosureMenuItem(title: "Add Another Key…") { record(nil) })
            if cmd.editable.isEmpty {
                let rem = NSMenuItem(title: "Remove Key", action: nil, keyEquivalent: "")
                rem.isEnabled = false
                menu.addItem(rem)
            } else if cmd.editable.count == 1 {
                let first = cmd.editable[0]
                let rem = ClosureMenuItem(title: "Remove Key") { [weak self] in
                    self?.stopRecording()
                    _ = self?.performRemove(first.chords, id: cmd.id, args: cmd.args, title: cmd.title)
                }
                menu.addItem(rem)
            } else {
                let remItem = NSMenuItem(title: "Remove Key", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: "Remove Key")
                for b in cmd.editable {
                    sub.addItem(ClosureMenuItem(title: b.symbols) { [weak self] in
                        self?.stopRecording()
                        _ = self?.performRemove(b.chords, id: cmd.id, args: cmd.args, title: cmd.title)
                    })
                }
                remItem.submenu = sub
                menu.addItem(remItem)
            }
            menu.addItem(.separator())
            if cmd.isModified {
                menu.addItem(ClosureMenuItem(title: "Back to Default") { [weak self] in
                    self?.stopRecording()
                    _ = self?.performReset(id: cmd.id, args: cmd.args, title: cmd.title, defaultSummary: cmd.defaultSummary)
                })
            } else {
                let reset = NSMenuItem(title: "Back to Default", action: nil, keyEquivalent: "")
                reset.isEnabled = false
                menu.addItem(reset)
            }
        }
    }

    // MARK: QA

    var qaIsVisible: Bool { window?.isVisible == true }
    var qaWindow: NSWindow? { window }
    var qaStatus: String { statusLabel.stringValue }
    var qaCanUndo: Bool { lastUndo != nil }
    var qaClashMessage: String? { pendingClash.map { "\($0.alert.messageText): \($0.alert.informativeText)" } }
    var qaRowCount: Int {
        rows.reduce(0) { count, row in
            if case .group = row { return count }
            return count + 1
        }
    }

    var qaFirstRowTitle: String? {
        for row in rows {
            switch row {
            case .group: continue
            case .command(let c): return c.title
            case .readOnly(let r): return r.title
            }
        }
        return nil
    }

    func qaSearch(_ text: String) {
        searchField.stringValue = text
        stopRecording()
        applyFilter()
    }

    func qaKeys(id: String, args: String? = nil) -> [String] {
        if let cmd = allCommandRows.first(where: { $0.id == id && $0.args == args }) {
            return cmd.bindings.map(\.symbols)
        }
        return []
    }

    func qaStartRecording(id: String, args: String? = nil, index: Int?) -> Bool {
        guard let cmd = allCommandRows.first(where: { $0.id == id && $0.args == args }) else { return false }
        let old: [KeyChord]?
        if let index, cmd.bindings.indices.contains(index) {
            old = cmd.bindings[index].chords
        } else {
            old = nil
        }
        startRecording(RecordingTarget(id: id, args: args, title: cmd.title, old: old))
        return true
    }

    /// QA's window never has the real keyboard: set while a test key is on its way.
    private static var qaHasKeyboard = false

    /// The way FileeApplication sends a key, to the sheet when one is open: the key map, the window, the menu bar, then the
    /// view with the keyboard. Says which of them took it.
    func qaSendKey(_ event: NSEvent) -> String {
        guard let window else { return "" }
        let target = window.attachedSheet ?? window
        return Self.qaWithKeyboard {
            if Keymap.shared.handle(event, in: target) { return "keymap" }
            if target.performKeyEquivalent(with: event) { return "window" }
            if NSApp.mainMenu?.performKeyEquivalent(with: Self.qaMenuEvent(event)) == true { return "menu" }
            target.sendEvent(event)
            return "view"
        }
    }

    /// Runs `body` as if this window (or its sheet) had the keyboard: QA never takes it.
    static func qaWithKeyboard<T>(_ body: () -> T) -> T {
        qaHasKeyboard = true
        defer { qaHasKeyboard = false }
        return body()
    }

    /// ⌫ as the menus know it (U+0008): a made-up event's U+007F doesn't match them, a real key press does.
    private static func qaMenuEvent(_ event: NSEvent) -> NSEvent {
        guard event.keyCode == 51 else { return event }
        return NSEvent.keyEvent(with: event.type, location: .zero, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                windowNumber: event.windowNumber, context: nil, characters: "\u{8}",
                                charactersIgnoringModifiers: "\u{8}", isARepeat: false, keyCode: event.keyCode) ?? event
    }

    /// A click on a command's key, on the button itself.
    func qaClickKey(id: String, args: String? = nil, index: Int) -> Bool {
        guard let i = rows.firstIndex(where: { if case .command(let c) = $0 { return c.id == id && c.args == args } else { return false } }) else { return false }
        table.scrollRowToVisible(i)
        guard let cell = table.view(atColumn: 0, row: i, makeIfNecessary: true) as? ShortcutCommandCell,
              cell.keyCaps.indices.contains(index) else { return false }
        cell.keyCaps[index].performClick(nil)
        return true
    }

    /// The keyboard in the list, on a command's row.
    func qaSelect(id: String) -> Bool {
        guard let i = rows.firstIndex(where: { if case .command(let c) = $0 { return c.id == id } else { return false } }) else { return false }
        table.selectRowIndexes([i], byExtendingSelection: false)
        return window?.makeFirstResponder(table) ?? false
    }

    func qaAnswerClash(useHere: Bool) -> Bool {
        guard let clash = pendingClash else { return false }
        let idx = useHere ? 0 : 1
        clash.alert.buttons[idx].performClick(nil)
        return true
    }

    func qaRemove(id: String, args: String? = nil, index: Int = 0) -> Bool {
        guard let cmd = allCommandRows.first(where: { $0.id == id && $0.args == args }),
              cmd.bindings.indices.contains(index) else { return false }
        return performRemove(cmd.bindings[index].chords, id: cmd.id, args: cmd.args, title: cmd.title)
    }

    func qaReset(id: String, args: String? = nil) -> Bool {
        guard let cmd = allCommandRows.first(where: { $0.id == id && $0.args == args }) else { return false }
        return performReset(id: cmd.id, args: cmd.args, title: cmd.title, defaultSummary: cmd.defaultSummary)
    }

    func qaUndo() -> Bool { performUndo() }

    func qaRestoreDefaults(confirm: Bool) -> Bool {
        if let alert = restoreAlert {
            alert.buttons[confirm ? 0 : 1].performClick(nil)
            return true
        }
        restoreClicked()
        guard let alert = restoreAlert else { return false }
        alert.buttons[confirm ? 0 : 1].performClick(nil)
        return true
    }
}

/// Sees every key before the menus do, so a recorded ⌘W is a key and not a closed window.
private final class KeyboardShortcutsWindow: FileeWindow {
    weak var owner: KeyboardShortcutsWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard attachedSheet == nil, event.type == .keyDown, let owner else {
            return super.performKeyEquivalent(with: event)
        }
        if owner.isRecording {
            return owner.handleRecordedEvent(event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        // ↩ before the menus, where it is Open.
        if Self.isReturn(event), owner.recordSelectedRow() { return true }
        if super.performKeyEquivalent(with: event) { return true }
        return owner.keepsFromMenus(event)
    }

    private static func isReturn(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty && [36, 76].contains(event.keyCode)
    }

    override func sendEvent(_ event: NSEvent) {
        if attachedSheet == nil, let owner {
            if event.type == .keyDown {
                if owner.isRecording {
                    _ = owner.handleRecordedEvent(event)
                    return
                }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags.isEmpty, event.keyCode == 53 {
                    // Esc clears the search first, as in any search field.
                    if !owner.clearSearch() { performClose(nil) }
                    return
                }
                if Self.isReturn(event), owner.recordSelectedRow() { return }
            } else if owner.isRecording && (event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown) {
                owner.handleMouseDown(in: self, at: event.locationInWindow)
            }
        }
        super.sendEvent(event)
    }
}

private final class ShortcutMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = ShortcutMenuDelegate()
    weak var controller: KeyboardShortcutsWindowController?

    func menuNeedsUpdate(_ menu: NSMenu) {
        controller?.fillContextMenu(menu)
    }
}

struct KeyCapDescriptor {
    let title: String
    let muted: Bool
    let isRecording: Bool
    var enabled: Bool = true
    let accessibilityLabel: String
    let accessibilityValue: String
    var toolTip: String? = nil
    let onClick: () -> Void
}

private final class ShortcutGroupRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {
        Theme.surface.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

private final class ShortcutRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {
        Theme.bg.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        (isEmphasized ? Theme.accentSoft : Theme.surface2).setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

private final class ShortcutGroupCell: NSTableCellView {
    let titleLabel = label("", size: .caption, weight: .semibold, color: Theme.muted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.l),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Theme.Space.l),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class ShortcutCommandCell: NSTableCellView {
    private let titleLabel = label("", size: .body, color: Theme.fg)
    private let rightStack = NSStackView()
    private var resetAction: (() -> Void)?
    var keyCaps: [KeyCapButton] { rightStack.arrangedSubviews.compactMap { $0 as? KeyCapButton } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = Theme.Space.xs
        rightStack.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(titleLabel)
        addSubview(rightStack)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.l),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -Theme.Space.m),

            rightStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.l),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        title: String,
        caps: [KeyCapDescriptor],
        toolTip: String?,
        showReset: Bool,
        resetTip: String,
        onReset: @escaping () -> Void
    ) {
        titleLabel.stringValue = title
        titleLabel.toolTip = toolTip
        resetAction = onReset

        for v in rightStack.arrangedSubviews {
            rightStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        if showReset {
            let reset = NSButton(image: Icons.symbol("arrow.uturn.backward", size: 12) ?? NSImage(), target: self, action: #selector(resetPressed))
            reset.isBordered = false
            reset.bezelStyle = .regularSquare
            reset.contentTintColor = Theme.muted
            reset.toolTip = resetTip
            reset.setAccessibilityLabel("\(title): \(resetTip.prefix(1).lowercased() + resetTip.dropFirst())")
            reset.imageScaling = .scaleProportionallyDown
            reset.setButtonType(.momentaryChange)
            reset.translatesAutoresizingMaskIntoConstraints = false
            reset.widthAnchor.constraint(equalToConstant: 20).isActive = true
            reset.heightAnchor.constraint(equalToConstant: 20).isActive = true
            rightStack.addArrangedSubview(reset)
        }

        for desc in caps {
            let btn = KeyCapButton(descriptor: desc)
            rightStack.addArrangedSubview(btn)
        }
    }

    @objc private func resetPressed() {
        resetAction?()
    }
}

/// A rounded key-cap button drawn directly so Light/Dark switches and `cacheDisplay` stay exact.
final class KeyCapButton: NSButton {
    let isRecordingCap: Bool
    private let mutedCap: Bool
    private let clickHandler: () -> Void

    init(descriptor: KeyCapDescriptor) {
        self.isRecordingCap = descriptor.isRecording
        self.mutedCap = descriptor.muted
        self.clickHandler = descriptor.onClick
        super.init(frame: .zero)
        clipsToBounds = true
        isBordered = false
        let f = Theme.ui(.body, weight: descriptor.muted ? .regular : .medium)
        font = f
        // The colours it's drawn in, on the title itself: the accessibility check measures their contrast there.
        attributedTitle = NSAttributedString(string: descriptor.title,
                                             attributes: [.font: f, .foregroundColor: descriptor.muted ? Theme.muted : Theme.fg])
        isEnabled = descriptor.enabled
        toolTip = descriptor.toolTip
        setAccessibilityLabel(descriptor.accessibilityLabel)
        setAccessibilityValue(descriptor.accessibilityValue)
        target = self
        action = #selector(pressed)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        let w = ceil(textWidth(descriptor.title, font: font!)) + 2 * Theme.Space.s
        widthAnchor.constraint(greaterThanOrEqualToConstant: max(30, w)).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let f = font ?? Theme.ui(.body, weight: .medium)
        let w = ceil(textWidth(title, font: f)) + 2 * Theme.Space.s
        return NSSize(width: max(30, w), height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = Theme.radius(.small)
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)

        if isRecordingCap {
            Theme.accentSoft.setFill()
            path.fill()
            Theme.accent.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        } else if mutedCap {
            // Its own background: grey text on a selected row's accent tint falls under 4.5:1.
            Theme.bg.setFill()
            path.fill()
            Theme.line.setStroke()
            path.lineWidth = 1
            path.stroke()
        } else {
            Theme.surface2.setFill()
            path.fill()
            Theme.line2.setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }

        let size = attributedTitle.size()
        attributedTitle.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }

    // The focus ring follows the key's own shape.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = Theme.radius(.small)
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).fill()
    }

    @objc private func pressed() {
        clickHandler()
    }
}
