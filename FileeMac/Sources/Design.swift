import AppKit

/// The design rules (SPEC 3, Design rules): the few sizes every view takes its spacing, text, corners and motion from.
/// A new view picks from these and never types its own number. What the user sets still scales on top: the file list, tabs
/// and sidebar keep their own font sizes (`listSize`, `SidebarMetrics`), `cornerRadius` scales the corners, and
/// `calmMotion` and macOS's Reduce motion turn the motion off.
extension Theme {
    /// Gaps and margins, in points.
    enum Space {
        /// Between things that belong together: an icon and its text, a title and its caption.
        static let xs: CGFloat = 4
        /// Between controls in a row, and rows in a group.
        static let s: CGFloat = 8
        /// Inside a card, a bar or a pane's edge.
        static let m: CGFloat = 12
        /// Between groups, and a sheet's margin.
        static let l: CGFloat = 16
        /// A Settings page's margin, and around a pane's message.
        static let xl: CGFloat = 24
    }

    /// The interface's text sizes, in points.
    enum TextSize: CGFloat, CaseIterable {
        /// Paths, counts, hints and captions.
        case caption = 11
        /// Details, values and status text: most text.
        case body = 12
        /// Names, fields and buttons.
        case control = 13
        /// Messages: the pill at the bottom of the window.
        case message = 14
        /// A sheet's or a panel's title, and the command palette's field.
        case title = 16
    }

    /// Corner radii at the default `cornerRadius` of 4.
    enum Corner: CGFloat, CaseIterable {
        /// Rows, tabs, buttons, key caps and progress bars.
        case small = 4
        /// Thumbnails, cards and drop rings.
        case medium = 6
        /// Things that float over the window: messages.
        case large = 10
    }

    /// How long a change takes, in seconds. Never a bounce.
    enum Motion: TimeInterval, CaseIterable {
        /// Opening a folder or a tab: at once, always.
        case folder = 0
        /// The tint under the pointer, on the way in. Out is at once.
        case hover = 0.1
        /// An answer to an action: a dragged row lifts, a copy's progress grows, a message appears.
        case feedback = 0.15
        /// The sidebar, the preview and the transfer panel opening or closing.
        case panel = 0.18
        /// Sheets and the command palette.
        case sheet = 0.22
    }

    /// The interface font at one of the sizes.
    static func ui(_ size: TextSize, weight: NSFont.Weight = .regular) -> NSFont { ui(points: size.rawValue, weight: weight) }

    /// The fixed-width font at one of the sizes.
    static func mono(_ size: TextSize) -> NSFont { .monospacedSystemFont(ofSize: size.rawValue, weight: .regular) }

    /// The system font at one of the sizes: Settings and small standard controls, which use macOS's own look.
    static func system(_ size: TextSize, weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size.rawValue, weight: weight) }

    /// A corner radius, scaled by settings.json "cornerRadius" (0 draws square corners).
    static func radius(_ corner: Corner) -> CGFloat { corner.rawValue * CGFloat(settings.cornerRadius) / 4 }

    /// How long this change takes now: 0 with calm motion off or under Reduce motion.
    static func duration(_ kind: Motion) -> TimeInterval { motion ? kind.rawValue : 0 }

    /// Runs `changes` (on `animator()` proxies) for as long as its kind takes, easing out. With motion off the changes are
    /// still made, at once.
    static func animate(_ kind: Motion, _ changes: () -> Void, done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration(kind)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes()
        }, completionHandler: done)
    }
}

/// A label at one of the design rules' text sizes.
func label(_ text: String, size: Theme.TextSize = .body, weight: NSFont.Weight = .regular, color: NSColor = Theme.fg2) -> NSTextField {
    label(text, points: size.rawValue, weight: weight, color: color)
}
