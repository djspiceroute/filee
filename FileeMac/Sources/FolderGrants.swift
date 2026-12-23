import AppKit
import FileeCore

/// Per-folder access (SPEC 3.6). Filee never asks for Full Disk Access: macOS asks once per protected folder, and after
/// a refusal Grant Access… opens an open panel on that folder. A folder the user picks there is theirs to give, so macOS
/// lets Filee in; Filee keeps it as a security-scoped bookmark in state.json (`folderGrants`) and opens each one again
/// at launch. Settings > General > Folder access lists them, with Remove.
final class FolderGrants {
    static let shared = FolderGrants()

    /// The folders opened this session (startAccessingSecurityScopedResource), by path.
    private var opened: [String: URL] = [:]

    /// The granted folders, sorted.
    var paths: [String] {
        AppDelegate.shared.state.folderGrants.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The granted folder that covers `path`, if any.
    func covering(_ path: String) -> String? { FolderAccess.covering(path, in: AppDelegate.shared.state.folderGrants.keys) }

    /// At launch: every saved folder is opened again. A stale bookmark (the folder moved or the disk was renamed) is
    /// written again from where it now resolves; one that no longer resolves stays listed until it's removed.
    func restore() {
        var grants = AppDelegate.shared.state.folderGrants
        var changed = false
        for (path, data) in grants {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            if url.startAccessingSecurityScopedResource() { opened[path] = url }
            if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil,
                                                      relativeTo: nil) {
                grants.removeValue(forKey: path)
                grants[url.path] = fresh
                if url.path != path, let u = opened.removeValue(forKey: path) { opened[url.path] = u }
                changed = true
            }
        }
        if changed { AppDelegate.shared.setFolderGrants(grants) }
    }

    /// Keeps a folder the user picked (an open panel, a drop): bookmarked and opened. False when it can't be bookmarked.
    @discardableResult
    func add(_ url: URL) -> Bool {
        let path = DirectoryLister.normalised(url.path)
        guard let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return false }
        if opened[path] == nil, url.startAccessingSecurityScopedResource() { opened[path] = url }
        var grants = AppDelegate.shared.state.folderGrants
        grants[path] = data
        AppDelegate.shared.setFolderGrants(grants)
        return true
    }

    /// Forgets a folder. macOS's own Files & Folders switch, if it was given there, stays as it is.
    func remove(_ path: String) {
        opened.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
        var grants = AppDelegate.shared.state.folderGrants
        grants.removeValue(forKey: path)
        AppDelegate.shared.setFolderGrants(grants)
    }

    /// Grant Access…: an open panel on the protected folder that holds `path`, as a sheet on `window`. `done(true)` once
    /// the user chose a folder that covers `path`, `done(false)` for one that doesn't, `done(nil)` when they cancelled.
    func ask(for path: String, window: NSWindow?, done: @escaping (Bool?) -> Void) {
        let target = FolderAccess.grantTarget(for: path)
        let name = (target as NSString).lastPathComponent
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Grant Access"
        panel.message = "Choose “\(name)” to let Filee open it. Filee asks for this folder only, never for Full Disk Access."
        // The panel opens inside the folder: with nothing selected, Grant Access picks the folder shown, so it's 1 click.
        panel.directoryURL = URL(fileURLWithPath: target)
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { done(nil); return }
            self.add(url)
            done(FolderAccess.covering(path, in: [url.path]) != nil)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// System Settings > Privacy & Security > Files & Folders (not Full Disk Access: macOS 27.3 removed that link).
    static func openPrivacySettings() {
        guard let u = URL(string: FolderAccess.privacySettingsURL) else { return }
        // QA never opens System Settings over Nic's work: it checks the link instead.
        if ProcessInfo.processInfo.environment["FILEE_QA"] != nil { qaOpenedURL = u.absoluteString; return }
        NSWorkspace.shared.open(u)
    }

    /// QA: the System Settings link the last Open Privacy Settings would have opened.
    static var qaOpenedURL: String?
}
