import AppKit
import FileeCore

/// actions.json as the editor reads and writes it: never over a file that can't be read, and checked after each write.
enum ActionsFile {
    enum Problem: Error, LocalizedError {
        case readOnly, unreadable, notSaved, changed

        var errorDescription: String? {
            switch self {
            case .readOnly: return "Read-only mode (FILEE_READONLY=1): nothing was changed"
            case .unreadable: return "actions.json can't be read: nothing was changed"
            case .notSaved: return "actions.json couldn't be saved"
            case .changed: return "actions.json changed at the same moment: nothing was saved. Try again."
            }
        }
    }

    /// A link (dotfiles) stays a link: its target is read and written.
    private static var url: URL { AppDelegate.shared.config.actionsURL.resolvingSymlinksInPath() }

    static func read() throws -> String {
        let url = Self.url
        guard FileManager.default.fileExists(atPath: url.path) else { return DefaultActions.fileText }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw Problem.unreadable }
        return text
    }

    /// Writes the text made from `previous`, reads it back, and loads the actions again. The file is read once more
    /// right before: what another program wrote meanwhile isn't written over.
    static func write(_ text: String, over previous: String) throws {
        guard !OperationCenter.shared.readOnly else { throw Problem.readOnly }
        guard try read() == previous else { throw Problem.changed }
        let url = Self.url
        AppDelegate.shared.config.write(text, to: url)
        guard (try? String(contentsOf: url, encoding: .utf8)) == text else { throw Problem.notSaved }
        AppDelegate.shared.reloadActions()
    }
}

/// Sheet attached to Settings for creating or editing 1 custom action in `~/.filee/actions.json`.
/// Uses Auto Layout inside a scrolling form so every field stays reachable at the minimum size.
final class ActionSheet: NSObject, NSTextFieldDelegate {
    /// The saved action's name, what happened, and the file's text before and after, for Undo.
    typealias Saved = (_ name: String, _ message: String, _ previousText: String, _ writtenText: String) -> Void

    private(set) static var current: ActionSheet?

    static let minSize = NSSize(width: 520, height: 420)
    static let defaultSize = NSSize(width: 580, height: 590)

    private static let placeholderItems: [(token: String, title: String)] = [
        ("{path}", "{path}  The selected file"),
        ("{paths}", "{paths}  All selected files"),
        ("{dir}", "{dir}  The current folder"),
        ("{name}", "{name}  Its name"),
        ("{stem}", "{stem}  Its name without the extension"),
    ]

    private static let checkQueue = DispatchQueue(label: "filee.action-check", qos: .userInitiated)

    private unowned let parentWindow: NSWindow
    private let sheet: ActionSheetWindow
    private let editingIndex: Int?
    private let originalAction: CustomAction?
    private let otherActions: [CustomAction]
    private let onSaved: Saved

    // Controls
    private let titleLabel = label("", size: .title, weight: .bold, color: Theme.fg)
    private let nameField = NSTextField()
    private let commandField = NSTextField()
    private let chooseButton = NSButton(title: "Choose…", target: nil, action: nil)
    private let insertPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let appliesPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let typesRow = NSStackView()
    private let typesField = NSTextField()
    private let foldersTooCheck = NSButton(checkboxWithTitle: "Folders too", target: nil, action: nil)
    private let runPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shellCheck = NSButton(checkboxWithTitle: "Run through the shell (for | and >)", target: nil, action: nil)
    private let refreshCheck = NSButton(checkboxWithTitle: "Refresh the folder afterwards", target: nil, action: nil)
    private let keyHolder = NSStackView()
    private var keyCapButton: KeyCapButton?
    private let clearKeyButton = NSButton()
    private let previewLabel = NSTextField(wrappingLabelWithString: "")
    private let saveErrorRow = NSStackView()
    private let saveErrorIcon = NSImageView()
    private let saveErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)

    // Per-field finding containers
    private let nameFindings = NSStackView()
    private let commandFindings = NSStackView()
    private let typesFindings = NSStackView()
    private let shellFindings = NSStackView()
    private let keyFindings = NSStackView()

    // State
    private var currentKey: String?
    private(set) var isRecording = false
    private var tookKeyboard = false
    private var checkPending: DispatchWorkItem?
    private var checkGeneration = 0
    private var latestResult = ActionCheck.Result(findings: [], action: nil)
    private var lastErrorTexts = Set<String>()
    /// Fields the person has typed in: a new action doesn't open with errors about what isn't filled in yet.
    private var typedIn = Set<ActionCheck.Field>()
    private var saving = false

    var qaWindow: NSWindow { sheet }
    var qaContentView: NSView? { sheet.contentView }
    var qaFindings: [ActionCheck.Finding] { latestResult.findings }
    var qaPreview: String { previewLabel.stringValue }
    var qaSaveError: String { saveErrorRow.isHidden ? "" : saveErrorLabel.stringValue }
    var qaKey: String? { currentKey }
    var qaSaveEnabled: Bool { saveButton.isEnabled }
    var qaDraft: ActionCheck.Draft { currentDraft() }

    static func show(
        on parent: NSWindow,
        index: Int?,
        original: CustomAction?,
        allActions: [CustomAction],
        onSaved: @escaping Saved
    ) {
        guard current == nil, parent.attachedSheet == nil else { return }
        let others: [CustomAction]
        if let index, allActions.indices.contains(index) {
            others = allActions.enumerated().compactMap { $0.offset == index ? nil : $0.element }
        } else {
            others = allActions
        }
        let controller = ActionSheet(
            parent: parent,
            index: index,
            original: original,
            otherActions: others,
            onSaved: onSaved
        )
        current = controller
        parent.beginSheet(controller.sheet) { _ in
            AppDelegate.shared.rememberPanelSize(
                "action",
                controller.sheet.contentRect(forFrameRect: controller.sheet.frame).size
            )
            controller.checkPending?.cancel()
            current = nil
        }
        controller.sheet.makeFirstResponder(controller.nameField)
    }

    private init(
        parent: NSWindow,
        index: Int?,
        original: CustomAction?,
        otherActions: [CustomAction],
        onSaved: @escaping Saved
    ) {
        self.parentWindow = parent
        self.editingIndex = index
        self.originalAction = original
        self.otherActions = otherActions
        self.onSaved = onSaved
        self.sheet = ActionSheetWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: true
        )
        super.init()
        sheet.owner = self
        sheet.contentMinSize = Self.minSize
        sheet.autorecalculatesKeyViewLoop = true
        sheet.contentView = buildUI()
        if let saved = AppDelegate.shared.panelSize(
            "action",
            min: Self.minSize,
            window: sheet,
            room: parent.contentRect(forFrameRect: parent.frame).size
        ) {
            sheet.setContentSize(saved)
        }
        populate(from: original)
        saveButton.isEnabled = false
        scheduleCheck(now: true)
    }

    // MARK: UI

    private func buildUI() -> NSView {
        let root = FlippedView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        root.autoresizingMask = [.width, .height]

        titleLabel.stringValue = originalAction == nil ? "New Action" : "Edit Action"
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let topSep = ColorView(Theme.line)
        topSep.translatesAutoresizingMaskIntoConstraints = false
        let bottomSep = ColorView(Theme.line)
        bottomSep.translatesAutoresizingMaskIntoConstraints = false

        let form = buildForm()
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(form)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let clip = scroll.contentView
        let widthFit = doc.widthAnchor.constraint(equalTo: clip.widthAnchor)
        widthFit.priority = .init(999)
        NSLayoutConstraint.activate([
            form.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            form.topAnchor.constraint(equalTo: doc.topAnchor),
            form.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            widthFit,
        ])

        // Bottom bar (save error + Cancel / Save)
        saveErrorIcon.image = Icons.symbol("xmark.circle", size: 14)
        saveErrorIcon.contentTintColor = Theme.dangerText
        saveErrorIcon.skippedByVoiceOver()
        saveErrorIcon.translatesAutoresizingMaskIntoConstraints = false
        saveErrorIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        saveErrorIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        saveErrorLabel.font = Theme.system(.caption)
        saveErrorLabel.textColor = Theme.dangerText
        saveErrorLabel.isSelectable = false
        saveErrorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        saveErrorRow.orientation = .horizontal
        saveErrorRow.alignment = .top
        saveErrorRow.spacing = Theme.Space.xs
        saveErrorRow.addArrangedSubview(saveErrorIcon)
        saveErrorRow.addArrangedSubview(saveErrorLabel)
        saveErrorRow.isHidden = true

        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityLabel("Cancel")

        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.setAccessibilityLabel("Save")

        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = Theme.Space.s

        let footer = NSStackView(views: [saveErrorRow, buttons])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = Theme.Space.s
        footer.translatesAutoresizingMaskIntoConstraints = false
        saveErrorRow.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        buttons.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true

        for v in [titleLabel, topSep, scroll, bottomSep, footer] as [NSView] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.Space.l),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.Space.l),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: Theme.Space.l),

            topSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topSep.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Theme.Space.m),
            topSep.heightAnchor.constraint(equalToConstant: 1),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topSep.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomSep.topAnchor),

            bottomSep.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomSep.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomSep.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -Theme.Space.m),
            bottomSep.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.Space.l),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Theme.Space.l),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Theme.Space.l),
        ])
        return root
    }

    private func buildForm() -> NSStackView {
        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = Theme.Space.m
        form.edgeInsets = NSEdgeInsets(top: Theme.Space.l, left: Theme.Space.l, bottom: Theme.Space.l, right: Theme.Space.l)
        form.translatesAutoresizingMaskIntoConstraints = false

        func configureFindingsStack(_ stack: NSStackView) {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = Theme.Space.xs
            stack.isHidden = true
        }
        for s in [nameFindings, commandFindings, typesFindings, shellFindings, keyFindings] {
            configureFindingsStack(s)
        }

        // Name
        nameField.placeholderString = "Optimise image"
        nameField.font = Theme.system(.control)
        nameField.delegate = self
        nameField.setAccessibilityLabel("Name")
        let nameSection = fieldSection("Name", control: nameField, findings: nameFindings)
        form.addArrangedSubview(nameSection)
        stretch(nameSection, in: form)

        // Command (3 wrapping lines, mono) + Choose… + Insert ▾
        commandField.placeholderString = "/usr/bin/sips -Z 1920 {path}"
        commandField.font = Theme.mono(.body)
        commandField.usesSingleLineMode = false
        commandField.lineBreakMode = .byWordWrapping
        commandField.cell?.wraps = true
        commandField.cell?.isScrollable = false
        commandField.delegate = self
        commandField.setAccessibilityLabel("Command")
        commandField.translatesAutoresizingMaskIntoConstraints = false
        commandField.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true

        chooseButton.target = self
        chooseButton.action = #selector(chooseProgramClicked)
        chooseButton.bezelStyle = .rounded
        chooseButton.setAccessibilityLabel("Choose script or app")

        insertPopup.addItem(withTitle: "Insert")
        for item in Self.placeholderItems {
            insertPopup.addItem(withTitle: item.title)
        }
        insertPopup.target = self
        insertPopup.action = #selector(insertPlaceholderPicked(_:))
        insertPopup.setAccessibilityLabel("Insert placeholder")

        let cmdButtons = NSStackView(views: [chooseButton, insertPopup, NSView()])
        cmdButtons.orientation = .horizontal
        cmdButtons.spacing = Theme.Space.s

        let cmdSection = fieldSection("Command", control: commandField, extras: [cmdButtons], findings: commandFindings)
        form.addArrangedSubview(cmdSection)
        stretch(cmdSection, in: form)

        // Shows for
        appliesPopup.addItems(withTitles: ["All files and folders", "Folders", "These file types"])
        appliesPopup.target = self
        appliesPopup.action = #selector(controlClicked)
        appliesPopup.setAccessibilityLabel("Shows for")

        typesField.placeholderString = "jpg, png, heic"
        typesField.font = Theme.system(.control)
        typesField.delegate = self
        typesField.setAccessibilityLabel("File types")
        foldersTooCheck.target = self
        foldersTooCheck.action = #selector(controlClicked)
        foldersTooCheck.setAccessibilityLabel("Folders too")

        typesRow.orientation = .horizontal
        typesRow.alignment = .centerY
        typesRow.spacing = Theme.Space.s
        typesRow.addArrangedSubview(typesField)
        typesRow.addArrangedSubview(foldersTooCheck)
        typesRow.isHidden = true

        let showsSection = fieldSection("Shows for", control: appliesPopup, extras: [typesRow], findings: typesFindings, stretchControl: false)
        form.addArrangedSubview(showsSection)
        stretch(showsSection, in: form)
        typesField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        // Run & In
        runPopup.addItems(withTitles: ["Once per file", "Once for all selected files"])
        runPopup.target = self
        runPopup.action = #selector(controlClicked)
        runPopup.setAccessibilityLabel("Run")

        modePopup.addItems(withTitles: ["The background", "A terminal window"])
        modePopup.target = self
        modePopup.action = #selector(controlClicked)
        modePopup.setAccessibilityLabel("In")

        let runRow = NSStackView(views: [
            labeledPopup("Run", runPopup),
            labeledPopup("In", modePopup),
            NSView(),
        ])
        runRow.orientation = .horizontal
        runRow.alignment = .top
        runRow.spacing = Theme.Space.l
        form.addArrangedSubview(runRow)
        stretch(runRow, in: form)

        // Shell & Refresh
        shellCheck.target = self
        shellCheck.action = #selector(shellClicked)
        shellCheck.setAccessibilityLabel("Run through the shell (for | and >)")
        refreshCheck.target = self
        refreshCheck.action = #selector(controlClicked)
        refreshCheck.setAccessibilityLabel("Refresh the folder afterwards")

        let optionsStack = NSStackView(views: [shellCheck, shellFindings, refreshCheck])
        optionsStack.orientation = .vertical
        optionsStack.alignment = .leading
        optionsStack.spacing = Theme.Space.xs
        form.addArrangedSubview(optionsStack)
        stretch(optionsStack, in: form)

        // Key
        keyHolder.orientation = .horizontal
        keyHolder.alignment = .centerY
        keyHolder.spacing = Theme.Space.xs

        clearKeyButton.image = Icons.symbol("xmark.circle.fill", size: 16)
        clearKeyButton.isBordered = false
        clearKeyButton.bezelStyle = .regularSquare
        clearKeyButton.contentTintColor = Theme.muted
        clearKeyButton.target = self
        clearKeyButton.action = #selector(clearKeyClicked)
        clearKeyButton.toolTip = "Remove key"
        clearKeyButton.setAccessibilityLabel("Remove key")
        clearKeyButton.translatesAutoresizingMaskIntoConstraints = false
        clearKeyButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
        clearKeyButton.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let keyRow = NSStackView(views: [keyHolder, clearKeyButton, NSView()])
        keyRow.orientation = .horizontal
        keyRow.alignment = .centerY
        keyRow.spacing = Theme.Space.xs

        let keySection = fieldSection("Key", control: keyRow, findings: keyFindings)
        form.addArrangedSubview(keySection)
        stretch(keySection, in: form)

        // Preview
        let previewTitle = label("Runs:", size: .caption, weight: .semibold, color: Theme.muted)
        previewLabel.font = Theme.mono(.caption)
        previewLabel.textColor = Theme.fg2
        previewLabel.lineBreakMode = .byCharWrapping
        previewLabel.maximumNumberOfLines = 4
        previewLabel.isSelectable = true
        previewLabel.setAccessibilityLabel("Preview command")
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let previewBox = AppearanceBox(color: Theme.surface)
        previewBox.orientation = .vertical
        previewBox.alignment = .leading
        previewBox.spacing = Theme.Space.xs
        previewBox.edgeInsets = NSEdgeInsets(top: Theme.Space.s, left: Theme.Space.s, bottom: Theme.Space.s, right: Theme.Space.s)
        previewBox.layer?.cornerRadius = Theme.radius(.small)
        previewBox.addArrangedSubview(previewTitle)
        previewBox.addArrangedSubview(previewLabel)
        form.addArrangedSubview(previewBox)
        stretch(previewBox, in: form)
        previewLabel.widthAnchor.constraint(equalTo: previewBox.widthAnchor, constant: -(Theme.Space.s * 2)).isActive = true

        return form
    }

    private func stretch(_ view: NSView, in stack: NSStackView) {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
    }

    private func labeledPopup(_ title: String, _ popup: NSPopUpButton) -> NSStackView {
        let heading = label(title, size: .caption, weight: .semibold, color: Theme.fg2)
        let s = NSStackView(views: [heading, popup])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = Theme.Space.xs
        return s
    }

    private func fieldSection(
        _ title: String,
        control: NSView,
        extras: [NSView] = [],
        findings: NSStackView,
        stretchControl: Bool = true
    ) -> NSStackView {
        let heading = label(title, size: .caption, weight: .semibold, color: Theme.fg2)
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Theme.Space.xs
        section.addArrangedSubview(heading)
        section.addArrangedSubview(control)
        if stretchControl {
            control.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        }
        for e in extras {
            section.addArrangedSubview(e)
            e.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        }
        section.addArrangedSubview(findings)
        findings.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    // MARK: Data binding

    private func populate(from action: CustomAction?) {
        let draft = action.map(ActionCheck.draft(from:)) ?? ActionCheck.Draft()
        nameField.stringValue = draft.name
        commandField.stringValue = draft.commandText
        switch draft.appliesTo {
        case .all:
            appliesPopup.selectItem(at: 0)
            typesField.stringValue = ""
            foldersTooCheck.state = .off
        case .folders:
            appliesPopup.selectItem(at: 1)
            typesField.stringValue = ""
            foldersTooCheck.state = .off
        case .types(let raw, let includeFolders):
            appliesPopup.selectItem(at: 2)
            typesField.stringValue = raw
            foldersTooCheck.state = includeFolders ? .on : .off
        }
        runPopup.selectItem(at: draft.each ? 0 : 1)
        modePopup.selectItem(at: draft.mode == .background ? 0 : 1)
        shellCheck.state = draft.shell ? .on : .off
        refreshCheck.state = draft.refresh ? .on : .off
        currentKey = draft.key
        updateTypesVisibility()
        rebuildKeyCap()
    }

    private func currentDraft() -> ActionCheck.Draft {
        let applies: ActionCheck.Draft.AppliesTo
        switch appliesPopup.indexOfSelectedItem {
        case 1:
            applies = .folders
        case 2:
            applies = .types(typesField.stringValue, includeFolders: foldersTooCheck.state == .on)
        default:
            applies = .all
        }
        return ActionCheck.Draft(
            name: nameField.stringValue,
            commandText: commandField.stringValue,
            shell: shellCheck.state == .on,
            mode: modePopup.indexOfSelectedItem == 1 ? .terminal : .background,
            each: runPopup.indexOfSelectedItem == 0,
            appliesTo: applies,
            refresh: refreshCheck.state == .on,
            key: currentKey
        )
    }

    private func updateTypesVisibility() {
        let isTypes = appliesPopup.indexOfSelectedItem == 2
        typesRow.isHidden = !isTypes
    }

    private func rebuildKeyCap() {
        for v in keyHolder.arrangedSubviews {
            keyHolder.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let displayTitle: String
        let muted: Bool
        if isRecording {
            displayTitle = "Type a key…"
            muted = false
        } else if let key = currentKey, !key.isEmpty {
            if let chords = CustomAction.keyPresses(key) {
                displayTitle = chords.map(\.symbols).joined(separator: " ")
            } else {
                displayTitle = key
            }
            muted = false
        } else {
            displayTitle = "Click to set key"
            muted = true
        }
        let desc = KeyCapDescriptor(
            title: displayTitle,
            muted: muted,
            isRecording: isRecording,
            accessibilityLabel: "Shortcut key",
            accessibilityValue: displayTitle,
            toolTip: isRecording ? "Press a key. Esc keeps the old one, ⌫ removes it." : "Click, then press a key",
            onClick: { [weak self] in
                guard let self else { return }
                if self.isRecording { self.stopRecording() } else { self.startRecording() }
            }
        )
        let btn = KeyCapButton(descriptor: desc)
        keyCapButton = btn
        keyHolder.addArrangedSubview(btn)
        // The button is a new one: give it back the keyboard that recording took.
        if !isRecording, tookKeyboard { tookKeyboard = false; sheet.makeFirstResponder(btn) }
        clearKeyButton.isHidden = (currentKey?.isEmpty != false) && !isRecording
    }

    // MARK: Actions

    func controlTextDidChange(_ obj: Notification) {
        clearSaveError()
        if obj.object as? NSTextField === nameField { typedIn.insert(.name) }
        if obj.object as? NSTextField === commandField { typedIn.insert(.command) }
        scheduleCheck(now: false)
    }

    @objc private func controlClicked() {
        clearSaveError()
        updateTypesVisibility()
        scheduleCheck(now: true)
    }

    @objc private func shellClicked() {
        if shellCheck.state == .on { commandField.stringValue = ActionCheck.shellText(from: commandField.stringValue) }
        controlClicked()
    }

    @objc private func chooseProgramClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Choose"
        panel.beginSheetModal(for: sheet) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.applyChosenURL(url)
        }
    }

    private func applyChosenURL(_ url: URL) {
        clearSaveError()
        let path = url.path.abbreviatingHome
        if url.pathExtension.lowercased() == "app" {
            commandField.stringValue = ActionCheck.appCommand(appPath: path)
            shellCheck.state = .off
            runPopup.selectItem(at: 1)
        } else {
            commandField.stringValue = ActionCheck.scriptText(path: url.path)
        }
        scheduleCheck(now: true)
    }

    @objc private func insertPlaceholderPicked(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem - 1
        guard Self.placeholderItems.indices.contains(idx) else { return }
        insertPlaceholder(Self.placeholderItems[idx].token)
        sender.selectItem(at: 0)
    }

    private func insertPlaceholder(_ token: String) {
        clearSaveError()
        if let editor = commandField.currentEditor() as? NSTextView {
            editor.insertText(token, replacementRange: editor.selectedRange())
        } else {
            let existing = commandField.stringValue
            commandField.stringValue = existing.isEmpty || existing.hasSuffix(" ")
                ? existing + token
                : existing + " " + token
            sheet.makeFirstResponder(commandField)
            // After the text, not over it: the field would select everything, and the next letter would replace it.
            commandField.currentEditor()?.selectedRange = NSRange(location: (commandField.stringValue as NSString).length, length: 0)
        }
        scheduleCheck(now: true)
    }

    @objc private func clearKeyClicked() {
        stopRecording()
        currentKey = nil
        clearSaveError()
        rebuildKeyCap()
        scheduleCheck(now: true)
    }

    private func startRecording() {
        tookKeyboard = sheet.firstResponder === keyCapButton
        sheet.makeFirstResponder(nil)
        isRecording = true
        rebuildKeyCap()
        announce("Type a key for this action. Esc keeps the old one, ⌫ removes it.")
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        rebuildKeyCap()
    }

    func handleMouseDown(in window: NSWindow, at pointInWindow: NSPoint) {
        guard isRecording else { return }
        let hit = window.contentView?.hitTest(pointInWindow)
        if let btn = hit as? KeyCapButton, btn.isRecordingCap { return }
        stopRecording()
    }

    @discardableResult
    func handleRecordedEvent(_ event: NSEvent) -> Bool {
        guard isRecording, let raw = Keymap.chord(from: event) else { return false }
        let chord = Keymap.normalise(raw)
        let plain = !chord.cmd && !chord.ctrl && !chord.alt && !chord.shift
        if plain && chord.key == "escape" {
            stopRecording()
            return true
        }
        if plain && (chord.key == "backspace" || chord.key == "delete") {
            isRecording = false
            currentKey = nil
            clearSaveError()
            rebuildKeyCap()
            scheduleCheck(now: true)
            return true
        }
        isRecording = false
        currentKey = chord.description
        clearSaveError()
        rebuildKeyCap()
        scheduleCheck(now: true)
        return true
    }

    private func applyFix(_ fix: ActionCheck.Fix) {
        clearSaveError()
        switch fix.action {
        case .replaceProgram(let path):
            commandField.stringValue = ActionCheck.replacingProgram(in: commandField.stringValue, with: path)
        case .openApp(let path):
            commandField.stringValue = ActionCheck.appCommand(appPath: path)
            shellCheck.state = .off
            runPopup.selectItem(at: 1)
        case .enableShell:
            shellCheck.state = .on
            commandField.stringValue = ActionCheck.shellText(from: commandField.stringValue)
        }
        scheduleCheck(now: true)
    }

    // MARK: Live check

    /// Checks the sheet as it is, away from the main thread: a program on a drive that doesn't answer must not freeze it.
    /// `now` skips the pause after typing. An answer to an older text is dropped, unless `then` asked for it.
    private func scheduleCheck(now: Bool, then: ((ActionCheck.Result) -> Void)? = nil) {
        checkPending?.cancel()
        checkGeneration += 1
        let gen = checkGeneration
        let draft = currentDraft()
        let original = originalAction
        let others = otherActions
        let bindings = Keymap.shared.bindings
        let defaults = CommandCatalog.defaultBindings
        // Typing while Save checks: that Save is off, the person presses it again.
        saving = then != nil

        let work = DispatchWorkItem { [weak self] in
            let result = Self.evaluate(draft: draft, original: original, others: others, bindings: bindings, defaults: defaults)
            DispatchQueue.main.async {
                guard let self, self.checkGeneration == gen else { return }
                self.applyResult(result)
                then?(result)
            }
        }
        checkPending = work
        Self.checkQueue.asyncAfter(deadline: .now() + (now ? 0 : 0.15), execute: work)
    }

    private static func evaluate(
        draft: ActionCheck.Draft,
        original: CustomAction?,
        others: [CustomAction],
        bindings: [KeyBinding],
        defaults: [KeyBinding]
    ) -> ActionCheck.Result {
        ActionCheck.check(
            draft: draft,
            original: original,
            otherActions: others,
            bindings: bindings,
            defaults: defaults,
            commandTitle: { CommandCatalog.title($0.command, args: $0.args) },
            fileInfo: ActionCheck.defaultFileInfo,
            find: ActionCheck.defaultFind
        )
    }

    private func applyResult(_ result: ActionCheck.Result) {
        latestResult = result
        let draft = currentDraft()
        let shown = result.findings.filter { f in
            guard originalAction == nil, !typedIn.contains(f.field) else { return true }
            return !(f.field == .name && draft.name.isEmpty) && !(f.field == .command && draft.commandText.isEmpty)
        }

        let byField: [(ActionCheck.Field, NSStackView)] = [
            (.name, nameFindings),
            (.command, commandFindings),
            (.types, typesFindings),
            (.shell, shellFindings),
            (.key, keyFindings),
        ]
        for (field, stack) in byField {
            fillFindings(shown.filter { $0.field == field }, in: stack)
        }

        let errors = Set(shown.filter { $0.level == .error }.map(\.text))
        let newErrors = errors.subtracting(lastErrorTexts)
        lastErrorTexts = errors
        if let firstNew = shown.first(where: { $0.level == .error && newErrors.contains($0.text) }) {
            announce("Error: \(firstNew.text)")
        }

        saveButton.isEnabled = result.action != nil
        updatePreview(for: result.action)
    }

    private func fillFindings(_ list: [ActionCheck.Finding], in stack: NSStackView) {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        stack.isHidden = list.isEmpty
        for finding in list {
            let isError = finding.level == .error
            let icon = NSImageView(image: Icons.symbol(isError ? "xmark.circle" : "exclamationmark.triangle", size: 13) ?? NSImage())
            icon.contentTintColor = isError ? Theme.dangerText : Theme.muted
            icon.skippedByVoiceOver()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 13).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 13).isActive = true

            let text = NSTextField(wrappingLabelWithString: (isError ? "Error: " : "Warning: ") + finding.text)
            text.font = Theme.system(.caption)
            text.textColor = isError ? Theme.dangerText : Theme.muted
            text.isSelectable = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let row = NSStackView(views: [icon, text])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = Theme.Space.xs
            if let fix = finding.fix {
                let button = ClosureButton(symbol: "bolt", tip: fix.title) { [weak self] in
                    self?.applyFix(fix)
                }
                button.title = fix.title
                button.imagePosition = .noImage
                button.isBordered = true
                button.bezelStyle = .rounded
                button.controlSize = .small
                button.setAccessibilityLabel(fix.title)
                button.setContentHuggingPriority(.required, for: .horizontal)
                row.addArrangedSubview(button)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func updatePreview(for action: CustomAction?) {
        guard let action else {
            previewLabel.stringValue = "—"
            return
        }
        let pane = AppDelegate.shared.activeWindow?.activePane
        let dir = pane?.targetFolder ?? NSHomeDirectory()
        let selected = pane?.selectedItems.first { action.applies(to: [$0]) }
        let examplePath: String
        if let selected {
            examplePath = selected.path
        } else if action.extensions == ["/"] {
            examplePath = (dir as NSString).appendingPathComponent("Example Folder")
        } else if let ext = action.extensions.first(where: { $0 != "/" }) {
            examplePath = (dir as NSString).appendingPathComponent("example.\(ext)")
        } else {
            examplePath = (dir as NSString).appendingPathComponent("example.txt")
        }
        previewLabel.stringValue = ActionCheck.preview(action: action, itemPath: examplePath, dir: dir)
    }

    private func showSaveError(_ message: String) {
        saveErrorLabel.stringValue = message
        saveErrorRow.isHidden = false
        announce(message)
        NSSound.beep()
    }

    private func clearSaveError() {
        saveErrorRow.isHidden = true
        saveErrorLabel.stringValue = ""
    }

    private func announce(_ message: String) {
        NSAccessibility.post(
            element: sheet,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    // MARK: Save & Cancel

    @objc private func cancelClicked() {
        stopRecording()
        checkPending?.cancel()
        // A Save still waiting for its check must not save after Cancel.
        checkGeneration += 1
        parentWindow.endSheet(sheet)
    }

    @objc private func saveClicked() {
        guard !saving else { return }
        stopRecording()
        sheet.makeFirstResponder(nil)
        typedIn.formUnion([.name, .command])
        // The file system once more: the live check may be a while old.
        scheduleCheck(now: true) { [weak self] result in
            guard let self else { return }
            self.saving = false
            guard let action = result.action else {
                NSSound.beep()
                return
            }
            self.save(action)
        }
    }

    private func save(_ action: CustomAction) {
        do {
            guard !OperationCenter.shared.readOnly else { throw ActionsFile.Problem.readOnly }
            let previous = try ActionsFile.read()
            let new: String
            if let editingIndex, let originalAction {
                new = try ActionsEditor.update(at: editingIndex, original: originalAction, to: action, in: previous)
            } else {
                new = try ActionsEditor.add(action, to: previous)
            }
            try ActionsFile.write(new, over: previous)
            checkPending?.cancel()
            parentWindow.endSheet(sheet)
            onSaved(action.name, (originalAction == nil ? "Added" : "Saved") + " “\(action.name)”", previous, new)
        } catch {
            showSaveError(error.localizedDescription)
        }
    }

    // MARK: QA helpers

    func qaSetField(_ field: String, value: Any) -> Bool {
        clearSaveError()
        switch field {
        case "name":
            nameField.stringValue = value as? String ?? ""
        case "command":
            commandField.stringValue = value as? String ?? ""
        case "shell":
            shellCheck.state = (value as? Bool) == true ? .on : .off
        case "refresh":
            refreshCheck.state = (value as? Bool) == true ? .on : .off
        case "each":
            runPopup.selectItem(at: (value as? Bool) == false ? 1 : 0)
        case "mode":
            modePopup.selectItem(at: (value as? String) == "terminal" ? 1 : 0)
        case "appliesTo":
            let v = value as? String ?? "all"
            if v == "folders" { appliesPopup.selectItem(at: 1) }
            else if v == "types" { appliesPopup.selectItem(at: 2) }
            else { appliesPopup.selectItem(at: 0) }
            updateTypesVisibility()
        case "types":
            typesField.stringValue = value as? String ?? ""
        case "foldersToo":
            foldersTooCheck.state = (value as? Bool) == true ? .on : .off
        case "key":
            currentKey = value as? String
            rebuildKeyCap()
        case "insert":
            guard let token = value as? String else { return false }
            insertPlaceholder(token)
            return true
        case "chooseApp":
            guard let path = value as? String else { return false }
            applyChosenURL(URL(fileURLWithPath: path.expandingHome))
            return true
        default:
            return false
        }
        scheduleCheck(now: true)
        return true
    }

    func qaStartRecording() { startRecording() }

    func qaPressFix(titleContains: String) -> Bool {
        guard let fix = latestResult.findings.compactMap(\.fix).first(where: { $0.title.contains(titleContains) }) else {
            return false
        }
        applyFix(fix)
        return true
    }

    func qaSave() { saveClicked() }

    func qaCancel() { cancelClicked() }
}

/// Captures recorded keys before menus can intercept them.
final class ActionSheetWindow: FileeWindow {
    weak var owner: ActionSheet?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let owner, owner.isRecording {
            return owner.handleRecordedEvent(event)
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if let owner {
            if event.type == .keyDown, owner.isRecording {
                _ = owner.handleRecordedEvent(event)
                return
            }
            if owner.isRecording, event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                owner.handleMouseDown(in: self, at: event.locationInWindow)
            }
        }
        super.sendEvent(event)
    }
}

/// Stack box whose layer background updates when Light/Dark appearance switches.
private final class AppearanceBox: NSStackView {
    private let bgColor: NSColor

    init(color: NSColor) {
        self.bgColor = color
        super.init(frame: .zero)
        wantsLayer = true
        applyColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = bgColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }
}
