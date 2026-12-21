import AppKit
import FileeCore
import ObjectiveC

/// Square window corners (settings.json "windowCorners": "square").
/// AppKit has no public setting for the window shape. It asks the window for a corner mask through a private method
/// (`_cornerMask`, macOS 26); a window that answers with a square image gets square corners and a square shadow.
/// AppKit uses the answer only when the window's own class overrides the method: swizzling NSWindow does nothing.
///
/// Gated by macOS version (`MacOSCompat.squareCornersAllowed`): the override is added to FileeWindow and FileePanel
/// at launch only on a release the corners suite passed on, and only if AppKit still has the method. Anywhere else
/// it is never added, so AppKit draws its own rounded windows exactly as for any app, and Settings says why Square
/// is off. A private method can change in any release: an untested one gets the plain system look, never a crash.
enum WindowCorners {
    static let maskSelector = NSSelectorFromString("_cornerMask")
    private static let changedSelector = NSSelectorFromString("_cornerMaskChanged")

    /// The macOS the gate looks at (QA can stand in another with FILEE_QA_MACOS).
    static let system = MacOSCompat.current()

    /// The override may be used here: a tested macOS, and AppKit still asks for the mask.
    static let available = MacOSCompat.squareCornersAllowed(on: system) && NSWindow.instancesRespond(to: maskSelector)

    /// Settings' note when Square can't be used on this Mac.
    static var unavailableNote: String? {
        if available { return nil }
        return MacOSCompat.squareCornersNote(on: system)
            ?? "This macOS no longer lets apps choose the window shape. Windows keep the system's rounded corners."
    }

    /// What settings.json asks for.
    static var wanted: Bool { Theme.settings.windowCorners == "square" }
    /// What the windows show: square only where the override is in place.
    static var square: Bool { wanted && installed }

    /// 3 px of black, stretched by its cap insets to the whole window.
    private static let squareMask: NSImage = {
        let image = NSImage(size: NSSize(width: 3, height: 3), flipped: false) { r in
            NSColor.black.setFill()
            r.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
        return image
    }()

    /// The square mask, or nil: AppKit then draws its own rounded shape. (AppKit's own mask, passed through, gives a
    /// smaller radius than the window has without the override: 27 px instead of 33 with Filee's toolbar.)
    static var mask: NSImage? { square ? squareMask : nil }

    /// Whether the override was added (at launch, before the first window).
    private(set) static var installed = false

    /// Adds `_cornerMask` to Filee's window and panel classes, on a tested macOS only. Called once, first thing at launch.
    static func install() {
        guard !installed, available else { return }
        let block: @convention(block) (AnyObject) -> NSImage? = { _ in WindowCorners.mask }
        let imp = imp_implementationWithBlock(block)
        // "@@:" : returns an object, takes self and _cmd.
        let added = [FileeWindow.self, FileePanel.self].map { class_addMethod($0, maskSelector, imp, "@@:") }
        installed = added.allSatisfy { $0 }
    }

    /// Whether a window's own class answers the question (the override), rather than AppKit's NSWindow.
    static func overrides(_ w: NSWindow) -> Bool {
        guard let mine = class_getInstanceMethod(type(of: w), maskSelector) else { return false }
        return method_getImplementation(mine) != class_getInstanceMethod(NSWindow.self, maskSelector).map(method_getImplementation)
    }

    /// settings.json changed: every window asks for its mask again. Nothing to ask where the override isn't in place.
    static func refresh() {
        guard installed else { return }
        for w in NSApp.windows where w.responds(to: changedSelector) {
            w.perform(changedSelector)
            w.invalidateShadow()
            w.contentView?.superview?.needsDisplay = true
        }
    }
}

/// A window whose corners follow settings.json (where `WindowCorners.install` added the override).
class FileeWindow: NSWindow {}

/// A panel whose corners follow settings.json (where `WindowCorners.install` added the override).
class FileePanel: NSPanel {}
