import AppKit
import FileeCore
import NetFS

/// Delete Immediately's question (SPEC 5.1). Cancel comes first: it is the default button, so Return keeps the files.
enum DeleteNowAlert {
    static func make(_ paths: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        let one = paths.count == 1
        alert.messageText = one
            ? "Delete “\((paths[0] as NSString).lastPathComponent.singleLine)” immediately?"
            : "Delete \(Format.items(paths.count)) immediately?"
        alert.informativeText = one ? "It skips the Trash. You can't undo this." : "They skip the Trash. You can't undo this."
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let delete = alert.addButton(withTitle: "Delete")
        delete.keyEquivalent = ""
        delete.hasDestructiveAction = true
        return alert
    }

    /// The title of the button Return presses (QA).
    static func defaultButtonTitle(_ alert: NSAlert) -> String? {
        alert.buttons.first { $0.keyEquivalent == "\r" }?.title
    }
}

/// The standard macOS share menu (NSSharingServicePicker: AirDrop, Mail, Messages, Notes…), in the right-click
/// menu and in File > Share. Each menu gets a new picker for the items it was opened on.
enum ShareMenu {
    static let tag = 0x5348 // "SH": the File menu's Share item, replaced each time the menu opens.
    /// The picker shown by the Share command (palette, key map): kept until the next one.
    private static var picker: NSSharingServicePicker?

    static func item(for urls: [URL]) -> NSMenuItem {
        let item: NSMenuItem
        if urls.isEmpty || urls.contains(where: { ArchiveCache.shared.leavesArchive($0.path) }) {
            // The same title as the system's item: it opens a picker.
            item = NSMenuItem(title: "Share…", action: nil, keyEquivalent: "")
            item.isEnabled = false
        } else {
            item = NSSharingServicePicker(items: urls).standardShareMenuItem
        }
        item.tag = tag
        item.image = Icons.symbol("square.and.arrow.up")
        return item
    }

    /// The share popover next to `rect` (window content coordinates) of `view`.
    static func show(_ urls: [URL], relativeTo rect: NSRect, of view: NSView) {
        if let message = urls.compactMap({ ArchiveUI.linkMessage($0.path) }).first {
            OperationCenter.shared.window?.showMessage(message, error: true)
            return
        }
        let p = NSSharingServicePicker(items: urls)
        picker = p
        p.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }
}

/// File menu: its Share item follows the selection, so it is made again each time the menu opens.
final class FileMenuUpdater: NSObject, NSMenuDelegate {
    static let shared = FileMenuUpdater()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let i = menu.items.firstIndex(where: { $0.tag == ShareMenu.tag }) else { return }
        let urls = AppDelegate.shared.activeWindow?.activePane.selectedItems.map(\.url) ?? []
        let item = ShareMenu.item(for: urls)
        item.isHidden = !Theme.settings.shareMenu
        menu.removeItem(at: i)
        menu.insertItem(item, at: i)
    }
}

/// Go > Connect to Server… (⌘K): an address field and the recent servers, then macOS mounts the share (NetFS,
/// with its own sign-in window and Keychain). The volume then shows in the sidebar and opens in the active pane.
final class ConnectToServer {
    static let shared = ConnectToServer()

    /// QA: the address is checked and remembered, and nothing is mounted. `qaLastURL` is what would have been mounted.
    var qaDryRun = false
    private(set) var qaLastURL: String?
    /// The sheet QA drew last, kept alive while QA looks at it.
    private var qaSheet: ConnectSheet?

    /// The window, built but not shown (QA draws it): the field holds `address`, the list shows the recent servers.
    func make(address: String = "") -> NSAlert {
        let sheet = ConnectSheet(address: address, recents: AppDelegate.shared.state.recentServers)
        qaSheet = sheet
        return sheet.alert
    }

    /// 1 sheet per window: each keeps its own field, so 2 open sheets never read each other's address.
    func show(in window: BrowserWindowController) {
        guard let w = window.window else { return }
        let sheet = ConnectSheet(address: "", recents: AppDelegate.shared.state.recentServers)
        // The handler holds the sheet (its field and list) until the sheet ends.
        sheet.alert.beginSheetModal(for: w) { [weak self, weak window] response in
            guard let self, let window, response == .alertFirstButtonReturn else { return }
            self.connect(sheet.field.stringValue, in: window)
        }
        sheet.alert.window.makeFirstResponder(sheet.field)
    }

    /// Checks the address, remembers it and asks macOS to mount it. False when the address is refused.
    @discardableResult
    func connect(_ text: String, in window: BrowserWindowController) -> Bool {
        let url: URL
        switch ServerAddress.parse(text) {
        case .failure(let problem):
            window.showMessage("❌ " + (problem.errorDescription ?? "Not a server address"), error: true)
            return false
        case .success(let u): url = u
        }
        let shown = ServerAddress.display(url)
        // SFTP isn't remembered: the recent list holds only addresses that connect.
        guard ServerAddress.isMountable(url) else {
            window.showMessage("macOS can't mount SFTP. Filee's own SFTP connections come later: use smb://, afp:// or ftp:// for now", error: true)
            return false
        }
        AppDelegate.shared.rememberServer(url)
        qaLastURL = shown
        window.showMessage("Connecting to \(shown)…")
        if qaDryRun { return true }
        // macOS's own sign-in window (Keychain, guest, registered user), as Finder's Connect to Server.
        let open = NSMutableDictionary(dictionary: ["UIOption": "AllowUI"])
        var request: AsyncRequestID?
        let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil, open, nil, &request, .main) { [weak window] status, _, mounts in
            guard let window else { return }
            let points = (mounts as? [String]) ?? []
            if status == 0, let point = points.first {
                window.activePane.navigate(to: point)
                window.showMessage("✅ Connected to \(shown)")
            } else if status == ECANCELED || status == -128 /* userCanceledErr */ {
                window.showMessage("Connect to Server cancelled")
            } else if status == EEXIST, let point = points.first {
                window.activePane.navigate(to: point)
            } else {
                window.showMessage("❌ Couldn't connect to \(shown) (error \(status))", error: true)
            }
        }
        if status != 0 {
            window.showMessage("❌ Couldn't connect to \(shown) (error \(status))", error: true)
            return false
        }
        return true
    }
}

/// One Connect to Server sheet: its alert, address field and recent list.
final class ConnectSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let alert = NSAlert()
    let field: NSTextField
    private let recents: [String]

    init(address: String, recents: [String]) {
        self.recents = recents
        field = NSTextField(string: address.isEmpty ? (recents.first ?? "") : address)
        super.init()
        alert.messageText = "Connect to Server"
        alert.informativeText = "SMB, AFP, NFS or FTP. macOS asks for the name and password, and the share then shows in Volumes."
        alert.icon = Icons.symbol("server.rack")
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        field.placeholderString = "smb://server/share"
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setAccessibilityLabel("Server address")
        var views: [NSView] = [field]
        if !recents.isEmpty {
            let label = NSTextField(labelWithString: "Recent")
            label.font = Theme.system(.caption, weight: .semibold)
            label.textColor = Theme.muted
            let table = NSTableView()
            table.headerView = nil
            table.rowHeight = 22
            table.style = .plain
            table.backgroundColor = .clear
            table.addTableColumn(NSTableColumn(identifier: .init("server")))
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.action = #selector(recentClicked(_:))
            table.doubleAction = #selector(recentDoubleClicked(_:))
            table.setAccessibilityLabel("Recent servers")
            let scroll = NSScrollView()
            scroll.documentView = table
            scroll.hasVerticalScroller = recents.count > 5
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(recents.count, 5)) * 24 + 4).isActive = true
            views += [label, scroll]
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in views { v.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recents.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("recentServer")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let icon = NSImageView()
            icon.skippedByVoiceOver()
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            for v in [icon, text] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
            c.imageView = icon
            c.textField = text
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: Theme.Space.xs),
                icon.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Theme.Space.s),
                text.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -Theme.Space.xs),
                text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.imageView?.image = Icons.symbol("network")
        cell.textField?.stringValue = recents[row]
        return cell
    }

    @objc private func recentClicked(_ sender: NSTableView) {
        guard recents.indices.contains(sender.clickedRow) else { return }
        field.stringValue = recents[sender.clickedRow]
    }

    @objc private func recentDoubleClicked(_ sender: NSTableView) {
        guard recents.indices.contains(sender.clickedRow) else { return }
        field.stringValue = recents[sender.clickedRow]
        let w = alert.window
        w.sheetParent?.endSheet(w, returnCode: .alertFirstButtonReturn)
    }
}
