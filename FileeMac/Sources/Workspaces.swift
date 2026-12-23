import AppKit
import FileeCore

/// Workspaces (SPEC 3.7, roadmap item 7): saved pane setups. Each owns its tabs (folder, view, sort) and the window's
/// widths. Mouse paths: Window > Workspaces, the sidebar's Workspaces section (a click opens one, right-click: Update,
/// Rename…, Delete), its header's +, Settings > Window > Workspaces (a table: rename in place, ↑ ↓, −, +) and the palette.
/// A folder that is gone, on a disk that isn't connected, or that macOS refuses keeps its tab, with the pane's
/// message saying why (Pane.modelChanged): never dropped.
extension BrowserWindowController {
    /// The window as a workspace: both panes' tabs with their views and sorts, and its widths.
    func workspaceSnapshot(named name: String) -> Workspace {
        Workspace(name: name, panes: panes.map(\.workspaceState), activePane: activePaneIndex, dualPane: dualPane,
                  paneSplit: paneSplit, sidebarVisible: sidebarVisible, sidebarWidth: Double(sidebarWidth),
                  previewVisible: previewVisible, saved: Date().timeIntervalSince1970)
    }

    /// Save Workspace…'s name, suggested from the active pane's folder.
    var suggestedWorkspaceName: String {
        WorkspaceList.suggestedName(activeFolder: activePane.path, in: AppDelegate.shared.state.workspaces)
    }

    /// Save Workspace…: asks for a name (a sheet), then saves. A name that exists is saved over, as the sheet says.
    /// Under QA no sheet comes up (QA never waits on a modal): the suggested name is used.
    func askWorkspaceName() {
        let suggested = suggestedWorkspaceName
        guard !QAHarness.isRunning, let w = window else {
            saveWorkspace(named: suggested)
            return
        }
        askName(title: "Save Workspace",
                text: "Keeps both panes' tabs with their views and sorts, and the window's layout: single or dual pane, "
                    + "the divider, the sidebar and the preview. A name you already use is saved over.",
                initial: suggested, button: "Save", in: w) { [weak self] name in self?.saveWorkspace(named: name) }
    }

    /// Saves the window under `name` (over a workspace with that name), and makes it the current workspace.
    @discardableResult
    func saveWorkspace(named raw: String) -> Bool {
        guard let name = WorkspaceList.clean(raw) else {
            showMessage("A workspace needs a name", error: true)
            return false
        }
        let app = AppDelegate.shared!
        let replacing = WorkspaceList.index(of: name, in: app.state.workspaces) != nil
        let ws = workspaceSnapshot(named: name)
        guard let list = WorkspaceList.saving(ws, in: app.state.workspaces) else {
            showMessage("\(WorkspaceList.maxCount) workspaces is the most", detail: "Delete one in Settings > Window first.", error: true)
            return false
        }
        app.setWorkspaces(list, current: name)
        showMessage((replacing ? "Updated workspace “" : "Saved workspace “") + name.singleLine + "”", detail: ws.summary)
        return true
    }

    /// Opens a workspace: its tabs in both panes (views and sorts as saved), then its layout. Folders that aren't there
    /// keep their tabs; the message says how many.
    @discardableResult
    func openWorkspace(named name: String) -> Bool {
        let app = AppDelegate.shared!
        guard let i = WorkspaceList.index(of: name, in: app.state.workspaces) else {
            showMessage("No workspace called “\(name.singleLine)”", error: true)
            return false
        }
        let ws = app.state.workspaces[i]
        for (n, p) in panes.enumerated() where n < ws.panes.count { p.replaceTabs(with: ws.panes[n]) }
        applyWorkspaceLayout(ws)
        let target = min(1, max(0, ws.activePane))
        if target != activePaneIndex { activate(pane: target) }
        for p in panes { p.activeChanged() }
        updateTitle()
        app.setWorkspaces(app.state.workspaces, current: ws.name)
        let gone = ws.folders.filter { !FileManager.default.fileExists(atPath: $0.expandingHome) }.count
        showMessage("Opened workspace “\(ws.name.singleLine)”",
                    detail: gone == 0 ? ws.summary : Count.of(gone, "folder isn't", "folders aren't") + " there: the tab says why")
        activePane.focusContent()
        return true
    }

    /// Deletes a workspace, with Undo on the message (no question first: it comes back with 1 click).
    func deleteWorkspace(named name: String) {
        let app = AppDelegate.shared!
        let before = app.state.workspaces
        let current = app.state.currentWorkspace
        guard let i = WorkspaceList.index(of: name, in: before) else { return }
        let gone = before[i]
        app.setWorkspaces(WorkspaceList.removing(name, from: before), current: current)
        toast.show("Deleted workspace “\(gone.name.singleLine)”", action: "Undo") {
            var list = AppDelegate.shared.state.workspaces
            guard WorkspaceList.index(of: gone.name, in: list) == nil else { return }
            list.insert(gone, at: min(i, list.count))
            AppDelegate.shared.setWorkspaces(list, current: current)
        }
    }

    /// Rename…: a sheet with the name selected. Under QA, `qaName` instead of the sheet.
    func askRenameWorkspace(_ name: String, qaName: String? = nil) {
        let rename: (String) -> Void = { [weak self] new in
            let app = AppDelegate.shared!
            guard let list = WorkspaceList.renaming(name, to: new, in: app.state.workspaces) else {
                self?.showMessage("Another workspace is called “\(new.singleLine)”, or the name is empty", error: true)
                return
            }
            let current = app.state.currentWorkspace.map { WorkspaceList.same($0, name) ? (WorkspaceList.clean(new) ?? $0) : $0 }
            app.setWorkspaces(list, current: current)
        }
        if let qaName { rename(qaName); return }
        guard !QAHarness.isRunning, let w = window else { return }
        askName(title: "Rename Workspace", text: "The new name for “\(name.singleLine)”.", initial: name, button: "Rename", in: w, then: rename)
    }

    private func askName(title: String, text: String, initial: String, button: String, in w: NSWindow, then: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        field.setAccessibilityLabel("Workspace name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            then(field.stringValue)
        }
        field.selectText(nil)
    }
}

/// Window > Workspaces: Save Workspace…, Update “current”, each workspace (the current 1 checked), Manage Workspaces….
/// Filled when the list changes and when the menu opens, so macOS's menu search finds the workspaces too.
final class WorkspacesMenu: NSObject, NSMenuDelegate {
    static let shared = WorkspacesMenu()
    weak var menu: NSMenu?

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    func refresh() { if let menu { fill(menu) } }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let app = AppDelegate.shared!
        menu.addItem(app.commandItem("Save Workspace…", "saveWorkspace"))
        let current = app.currentWorkspace
        menu.addItem(app.commandItem(current.map { "Update “\($0.name.singleLine)”" } ?? "Update Workspace", "updateWorkspace"))
        menu.addItem(.separator())
        if app.state.workspaces.isEmpty {
            let none = NSMenuItem(title: "No Workspaces", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for ws in app.state.workspaces {
            let it = app.commandItem(ws.name.singleLine, "openWorkspace", args: ws.name)
            it.toolTip = ws.summary + "\n" + ws.folders.joined(separator: "\n")
            it.image = Icons.symbol("rectangle.split.2x1")
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(app.commandItem("Manage Workspaces…", "manageWorkspaces"))
    }
}
