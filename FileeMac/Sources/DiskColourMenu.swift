import AppKit
import FileeCore

/// "Disk Colour" in a disk's right-click menu (the drive bar and the sidebar; SPEC 3, Location colours): the tag
/// colours, Automatic, and the switch that colours the panes. Picking a colour turns the switch on, so it shows at once.
/// It writes the same settings as Settings > Look > Pane colours and Location colours.
enum DiskColourMenu {
    static func item(disk name: String, root: String) -> NSMenuItem {
        let overrides = Theme.settings.locationColours
        let set = LocationColours.chosen(disk: name, root: root, in: overrides)
        let menu = NSMenu()
        for choice in LocationColours.choices {
            guard let c = LocationColours.colour(choice) else { continue }
            let it = ClosureMenuItem(title: choice.capitalized) { pick(choice, disk: name, root: root) }
            it.image = swatch(NSColor(c))
            it.state = set == c ? .on : .off
            menu.addItem(it)
        }
        menu.addItem(.separator())
        let automatic = ClosureMenuItem(title: "Automatic") { pick(nil, disk: name, root: root) }
        automatic.image = swatch(automaticColour(disk: name, root: root))
        automatic.state = set == nil ? .on : .off
        automatic.toolTip = "The colour Filee gives this disk by itself"
        menu.addItem(automatic)
        menu.addItem(.separator())
        let panes = ClosureMenuItem(title: "Colour Panes by Disk") {
            change { $0.colourTheme = $0.colourTheme == "location" ? "accent" : "location" }
        }
        panes.state = Theme.locationTheme ? .on : .off
        panes.toolTip = "A line in the disk's colour over each pane"
        menu.addItem(panes)
        menu.addItem(ClosureMenuItem(title: "Location Colours Settings…") { SettingsWindowController.shared.show(setting: "locationColours") })
        let item = NSMenuItem(title: "Disk Colour", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func pick(_ choice: String?, disk name: String, root: String) {
        change {
            $0.locationColours = LocationColours.choosing(choice, disk: name, root: root, in: $0.locationColours)
            $0.colourTheme = "location"
        }
    }

    private static func change(_ body: (inout Settings) -> Void) {
        AppDelegate.shared.updateSettings(body)
        if SettingsWindowController.created { SettingsWindowController.shared.refresh() }
    }

    /// The colour the disk has with none picked: the startup disk's blue, or the volume's own from the palette.
    private static func automaticColour(disk name: String, root: String) -> NSColor {
        let volumes = AppDelegate.shared.activeWindow?.sidebar?.volumeColours ?? []
        return root == "/" ? NSColor(LocationColours.startupDefault) : volumes.first { $0.root == root }?.colour ?? Theme.folderIcon
    }

    /// A round dot, drawn when shown (no bitmap kept).
    private static func swatch(_ colour: NSColor) -> NSImage {
        let side = MenuImages.iconSize
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            colour.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
    }
}
