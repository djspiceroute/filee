import AppKit
import FileeCore

/// Menu icons on macOS 27 (roadmap item 6). From macOS 27 AppKit hides a menu item's image unless the app says
/// otherwise (`NSMenuItem.preferredImageVisibility`), so the icons Filee puts in its menus (Share, Open With's apps,
/// the path and sidebar folder menus) would vanish with a macOS 27 SDK build.
/// Filee's rule (`MacOSCompat.menuImagesVisible`): text only in the menu bar, icons in right-click and pop-up menus.
///
/// Every item gets the rule as it joins a menu (NSMenu's did-add-item notification), so the many places that build a
/// menu (the file list, the sidebar, the path, tabs, drives, the toolbar) need no code of their own: an item in the
/// menu bar's tree is told to hide its image, any other item to show it. The menu bar is built before it is attached,
/// so `AppDelegate.buildMenus` applies the menu-bar rule to the whole tree once it is in place.
///
/// The property is set through key-value coding: the same build runs on macOS 26, where it doesn't exist (and
/// images always show), and builds with SDKs that don't declare it.
enum MenuImages {
    private static let key = "preferredImageVisibility"
    /// NSMenuItem.ImageVisibility's raw values (macOS 27 SDK, NSMenuItem.h): automatic 0, visible 1, hidden 2.
    static let rawHidden = 2, rawVisible = 1

    /// This macOS has the property (macOS 27 and later).
    static let supported = NSMenuItem.instancesRespond(to: NSSelectorFromString("setPreferredImageVisibility:"))

    private static var observer: NSObjectProtocol?

    /// Starts the rule for every menu built from now on. Once, at launch, before the menus are built.
    static func start() {
        guard supported, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu,
                  let index = note.userInfo?["NSMenuItemIndex"] as? Int, index >= 0, index < menu.numberOfItems,
                  let item = menu.item(at: index) else { return }
            let place: MacOSCompat.MenuPlace = inMenuBar(menu) ? .menuBar : .contextMenu
            set(item, place)
            if let sub = item.submenu { apply(to: sub, in: place) }
        }
    }

    /// The rule for a whole menu and its submenus.
    static func apply(to menu: NSMenu, in place: MacOSCompat.MenuPlace) {
        guard supported else { return }
        for item in menu.items {
            set(item, place)
            if let sub = item.submenu { apply(to: sub, in: place) }
        }
    }

    private static func set(_ item: NSMenuItem, _ place: MacOSCompat.MenuPlace) {
        let raw = MacOSCompat.menuImagesVisible(in: place) ? rawVisible : rawHidden
        if (item.value(forKey: key) as? Int) != raw { item.setValue(raw, forKey: key) }
    }

    /// Whether a menu is the menu bar or hangs under it.
    static func inMenuBar(_ menu: NSMenu) -> Bool {
        guard let bar = NSApp.mainMenu else { return false }
        var m: NSMenu? = menu
        while let current = m {
            if current === bar { return true }
            m = current.supermenu
        }
        return false
    }

    /// Right-click menu icons (roadmap R15, FileeCore's `MenuIcons`): each item of `menu` and of its submenus that has no
    /// image of its own gets the icon of its command (or, for an item without one, of its title), as a template that the
    /// menu tints (white on the highlight). Choice lists (Sort By's keys, Group By's groups) keep only their check mark.
    /// Nothing for the menu bar's tree, which stays text only, and nothing with settings.json `menuIcons` off.
    /// Called by every right-click menu as it is built: the file list (files, folders, the empty area, group headers),
    /// a folder's menu (path crumbs, tabs), the sidebar's rows, the drive bar.
    @discardableResult
    static func decorate(_ menu: NSMenu) -> NSMenu {
        guard Theme.settings.menuIcons, !inMenuBar(menu) else { return menu }
        for item in menu.items where !item.isSeparatorItem {
            if item.image == nil, let name = MenuIcons.symbol(command: command(of: item), title: item.title) {
                item.image = Icons.symbol(name, size: iconSize)
            }
            // A menu filled when it opens (Open With's apps) brings its own icons.
            if let sub = item.submenu, !(sub is OpenWithMenu) { decorate(sub) }
        }
        return menu
    }

    /// Menu icons' size: macOS's own (Finder's right-click menu), 16 points.
    static let iconSize: CGFloat = 16

    /// The command an item runs (`runCommand(_:)`'s representedObject), nil for a closure item or a submenu.
    static func command(of item: NSMenuItem) -> String? { (item.representedObject as? [String])?.first }

    /// QA: what an item was told ("visible", "hidden", "automatic"), or "unsupported" before macOS 27.
    static func visibility(of item: NSMenuItem) -> String {
        guard supported else { return "unsupported" }
        switch item.value(forKey: key) as? Int {
        case rawVisible: return "visible"
        case rawHidden: return "hidden"
        default: return "automatic"
        }
    }
}
