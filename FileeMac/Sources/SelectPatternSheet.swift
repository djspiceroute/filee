import AppKit
import FileeCore

/// Edit > Select by Pattern… (roadmap item 4, ⌃⌘A, also on the empty-space right-click): a pattern, Wildcards or a
/// regular expression, and the count of names it selects as you type. Matching runs off the main thread, 120 ms after
/// the last keystroke, inside SelectPattern's time budget: a slow regular expression stops and says so.
final class SelectPatternSheet: NSObject, NSTextFieldDelegate {
    private static var current: SelectPatternSheet?

    private unowned let browser: BrowserWindowController
    private unowned let pane: PaneController
    private let sheet: NSWindow
    /// The pane's names when the sheet opened (what the list shows: filter and type filter applied).
    private let items: [FileItem]
    private let names: [String]
    private let field = NSTextField()
    private let modePopup = NSPopUpButton()
    private let caseBox = NSButton(checkboxWithTitle: "Case sensitive", target: nil, action: nil)
    private let addBox = NSButton(checkboxWithTitle: "Add to selection", target: nil, action: nil)
    private let status = label("", size: .body, color: Theme.fg2)
    private let help = label("", size: .caption, color: Theme.muted)
    private let selectButton = NSButton(title: "Select", target: nil, action: nil)
    private var matches: [Int] = []
    private var generation = 0
    private var pending: DispatchWorkItem?
    private static let queue = DispatchQueue(label: "filee.select-pattern", qos: .userInitiated)

    static let minSize = NSSize(width: 480, height: 196)
    static let modes: [(SelectPattern.Mode, String)] = [(.wildcard, "Wildcards"), (.regex, "Regular expression")]

    static func show(in browser: BrowserWindowController, pane: PaneController) {
        guard current == nil, let window = browser.window else { return }
        let s = SelectPatternSheet(browser: browser, pane: pane)
        current = s
        window.beginSheet(s.sheet) { _ in
            AppDelegate.shared.rememberPanelSize("selectPattern", s.sheet.contentRect(forFrameRect: s.sheet.frame).size)
            current = nil
        }
        s.sheet.makeFirstResponder(s.field)
    }

    private init(browser: BrowserWindowController, pane: PaneController) {
        self.browser = browser
        self.pane = pane
        items = pane.folderModel.visible
        names = items.map(\.name)
        sheet = FileeWindow(contentRect: NSRect(origin: .zero, size: Self.minSize), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        super.init()
        build()
        sheet.contentMinSize = Self.minSize
        // Wider only: the rows keep their place. A remembered size comes back, inside the window.
        sheet.contentMaxSize = NSSize(width: 1600, height: Self.minSize.height)
        if let size = AppDelegate.shared.panelSize("selectPattern", min: Self.minSize, window: sheet,
                                                  room: browser.window.map { $0.contentRect(forFrameRect: $0.frame).size }) {
            sheet.setContentSize(NSSize(width: size.width, height: Self.minSize.height))
        }
        modeChanged()
    }

    private func build() {
        let v = FlippedView(frame: sheet.contentRect(forFrameRect: sheet.frame))
        v.autoresizingMask = [.width, .height]
        sheet.contentView = v
        let w = Self.minSize.width, edge = Theme.Space.l, gap = Theme.Space.s
        let popupX = w - edge - 160, selectX = w - edge - 108
        let title = label("Select by Pattern", size: .title, weight: .bold, color: Theme.fg)
        title.frame = NSRect(x: edge, y: edge, width: w - 2 * edge, height: 20)
        field.frame = NSRect(x: edge, y: 48, width: popupX - gap - edge, height: 24)
        field.font = Theme.ui(.control)
        field.delegate = self
        field.placeholderString = "*.pdf"
        field.setAccessibilityLabel("Pattern")
        for (_, t) in Self.modes { modePopup.addItem(withTitle: t) }
        modePopup.selectItem(at: Theme.settings.selectPatternMode == "regex" ? 1 : 0)
        modePopup.target = self
        modePopup.action = #selector(modePicked)
        modePopup.frame = NSRect(x: popupX, y: 47, width: 160, height: 26)
        modePopup.setAccessibilityLabel("Pattern type")
        caseBox.frame = NSRect(x: edge, y: 80, width: 130, height: 20)
        addBox.frame = NSRect(x: edge + 130 + gap, y: 80, width: 160, height: 20)
        for b in [caseBox, addBox] {
            b.target = self
            b.action = #selector(optionChanged)
        }
        status.frame = NSRect(x: edge, y: 106, width: w - 2 * edge, height: 18)
        status.lineBreakMode = .byTruncatingTail
        help.frame = NSRect(x: edge, y: 126, width: w - 2 * edge, height: 16)
        help.lineBreakMode = .byTruncatingTail
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: selectX - gap - 100, y: 152, width: 100, height: 30)
        selectButton.target = self
        selectButton.action = #selector(apply)
        selectButton.keyEquivalent = "\r"
        selectButton.frame = NSRect(x: selectX, y: 152, width: 108, height: 30)
        field.autoresizingMask = [.width]
        modePopup.autoresizingMask = [.minXMargin]
        status.autoresizingMask = [.width]
        help.autoresizingMask = [.width]
        cancel.autoresizingMask = [.minXMargin]
        selectButton.autoresizingMask = [.minXMargin]
        for sub in [title, field, modePopup, caseBox, addBox, status, help, cancel, selectButton] as [NSView] { v.addSubview(sub) }
    }

    private var mode: SelectPattern.Mode { Self.modes[max(0, modePopup.indexOfSelectedItem)].0 }

    /// The popup, by hand: the next Select by Pattern starts with it.
    @objc private func modePicked() {
        let picked = mode == .wildcard ? "wildcard" : "regex"
        if Theme.settings.selectPatternMode != picked { AppDelegate.shared.updateSettings { $0.selectPatternMode = picked } }
        modeChanged()
    }

    private func modeChanged() {
        help.stringValue = mode == .wildcard
            ? "* any characters, ? 1 character, [a-z] 1 of them. Several: *.jpg; *.png. No wildcard: names that contain it."
            : "Found anywhere in the name: ^ and $ anchor it. \\d a digit, (a|b) either, .* anything."
        // The sheet's smallest width cuts it: whole under the pointer.
        help.toolTip = help.stringValue
        field.placeholderString = mode == .wildcard ? "*.pdf" : "^IMG_\\d+\\.(jpg|png)$"
        recount(now: true)
    }

    @objc private func optionChanged() { recount(now: true) }
    func controlTextDidChange(_ obj: Notification) { recount(now: false) }

    /// The count, 120 ms after the last keystroke (at once for a click), off the main thread.
    private func recount(now: Bool) {
        pending?.cancel()
        runFlag?.cancel()
        generation += 1
        applyWhenCounted = false
        counting = true
        // Usable at once: Select waits for this pattern's count, never takes the last one's.
        selectButton.title = "Select"
        selectButton.isEnabled = !field.stringValue.isEmpty
        let gen = generation, flag = RunFlag()
        runFlag = flag
        let text = field.stringValue, mode = mode, caseSensitive = caseBox.state == .on, names = names
        let work = DispatchWorkItem {
            let outcome = Self.run(text, mode: mode, caseSensitive: caseSensitive, names: names) { flag.isCancelled }
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                self.show(outcome)
            }
        }
        pending = work
        Self.queue.asyncAfter(deadline: .now() + (now ? 0 : 0.12), execute: work)
    }

    /// Set on main when a newer keystroke replaces a run; read between names on the matching queue.
    private final class RunFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return flag
        }

        func cancel() {
            lock.lock()
            flag = true
            lock.unlock()
        }
    }

    private var runFlag: RunFlag?
    /// The pattern on screen isn't counted yet: `matches` are still an older one's.
    private var counting = false
    /// Select or ↩ came before the count: it applies as soon as the count is there.
    private var applyWhenCounted = false

    enum Outcome {
        case empty
        case matched([Int], timedOut: Bool)
        case problem(String)
    }

    static func run(_ text: String, mode: SelectPattern.Mode, caseSensitive: Bool, names: [String], cancelled: () -> Bool = { false }) -> Outcome {
        do {
            let p = try SelectPattern(text, mode: mode, caseSensitive: caseSensitive)
            if p.isEmpty { return .empty }
            let r = p.match(names, cancelled: cancelled)
            return .matched(r.matches, timedOut: r.timedOut)
        } catch let e as SelectPattern.PatternError {
            switch e.problem {
            case .tooLong: return .problem("The pattern is too long (\(SelectPattern.maxLength.formatted()) characters at most).")
            case .invalid: return .problem("Not a valid regular expression.")
            }
        } catch {
            return .problem("Not a valid pattern.")
        }
    }

    private func show(_ outcome: Outcome) {
        counting = false
        defer {
            if applyWhenCounted {
                applyWhenCounted = false
                apply()
            }
        }
        switch outcome {
        case .empty:
            matches = []
            status.stringValue = "Type a pattern: \(Count.of(names.count, "name", "names")) in this folder"
            status.textColor = Theme.fg2
        case .matched(let m, let timedOut):
            matches = m
            if timedOut {
                status.stringValue = "Too slow: stopped after \(m.count.formatted()) of \(names.count.formatted()). Try a simpler pattern."
                status.textColor = Theme.dangerText
            } else {
                status.stringValue = "\(m.count.formatted()) of \(names.count.formatted()) match"
                status.textColor = m.isEmpty ? Theme.muted : Theme.fg2
            }
        case .problem(let text):
            matches = []
            status.stringValue = text
            status.textColor = Theme.dangerText
        }
        let n = matches.count
        selectButton.title = n > 0 ? "Select \(n.formatted())" : "Select"
        // A timed-out run's partial list isn't the answer: nothing to select until the pattern is fixed.
        if case .matched(_, true) = outcome { selectButton.isEnabled = false } else { selectButton.isEnabled = n > 0 }
    }

    @objc private func cancel() {
        pending?.cancel()
        runFlag?.cancel()
        generation += 1
        browser.window?.endSheet(sheet)
    }

    @objc private func apply() {
        if counting, selectButton.isEnabled {
            applyWhenCounted = true
            return
        }
        guard selectButton.isEnabled, !matches.isEmpty else { return NSSound.beep() }
        let paths = matches.map { items[$0].path }
        let add = addBox.state == .on
        browser.window?.endSheet(sheet)
        pane.selectByPattern(paths, adding: add)
    }

    // MARK: QA

    /// QA: the sheet filled and counted at once (no debounce), as typing would.
    static func qaFill(_ text: String, regex: Bool, add: Bool, caseSensitive: Bool = false) -> Bool {
        guard let s = current else { return false }
        s.field.stringValue = text
        s.modePopup.selectItem(at: regex ? 1 : 0)
        s.addBox.state = add ? .on : .off
        s.caseBox.state = caseSensitive ? .on : .off
        s.modeChanged()
        s.pending?.cancel()
        s.runFlag?.cancel()
        s.generation += 1
        s.show(run(text, mode: s.mode, caseSensitive: caseSensitive, names: s.names))
        return true
    }

    static var qaStatus: String? { current?.status.stringValue }
    static var qaButtonTitle: String? { current.map { $0.selectButton.isEnabled ? $0.selectButton.title : "" } }
    static var qaContentView: NSView? { current?.sheet.contentView }
    static var isOpen: Bool { current != nil }
    static func qaApply() -> Bool {
        guard let s = current, s.selectButton.isEnabled else { return false }
        s.apply()
        return true
    }

    /// QA: a new pattern typed and Select clicked at once, before its count.
    static func qaTypeAndSelect(_ text: String) -> Bool {
        guard let s = current else { return false }
        s.field.stringValue = text
        s.recount(now: false)
        s.selectButton.performClick(nil)
        return true
    }

    static func qaCancel() { current?.cancel() }
}
