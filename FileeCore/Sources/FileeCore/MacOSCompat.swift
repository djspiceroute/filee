import Foundation

/// What Filee does differently on each macOS release, in 1 place so it can be tested without AppKit.
public enum MacOSCompat {
    /// A macOS version ("27.3", "26.1.2"): major, minor, patch.
    public struct Version: Comparable, CustomStringConvertible, Sendable {
        public let major: Int, minor: Int, patch: Int

        public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        /// "27.3" or "27.3.1"; nil for anything else.
        public init?(_ text: String) {
            let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count) else { return nil }
            let n = parts.map { Int($0) }
            guard n.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
            self.init(n[0]!, n.count > 1 ? n[1]! : 0, n.count > 2 ? n[2]! : 0)
        }

        public init(_ v: OperatingSystemVersion) { self.init(v.majorVersion, v.minorVersion, v.patchVersion) }

        public static func < (a: Version, b: Version) -> Bool {
            (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
        }

        public var description: String { patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)" }
    }

    /// The Mac this runs on. Under QA, `FILEE_QA_MACOS` ("27.4") stands in for it, so the fallbacks can be tested on
    /// the Mac at hand; outside QA the variable does nothing.
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Version {
        if environment["FILEE_QA"] != nil, let fake = environment["FILEE_QA_MACOS"].flatMap(Version.init) { return fake }
        return Version(ProcessInfo.processInfo.operatingSystemVersion)
    }

    // MARK: Square window corners

    /// The first macOS where AppKit asks a window for its corner mask (`_cornerMask`): earlier systems draw their own.
    public static let squareCornersFirst = Version(26, 0)
    /// The first macOS the square-corner override has NOT been tested on. The last release before it (27.3.x) ran
    /// qa.py's corners suite (every Filee window and panel, resize, theme switch, settings switch) without a crash.
    /// A later macOS keeps the system's rounded corners until the suite passes there and this moves up.
    public static let squareCornersUntested = Version(27, 4)

    /// Whether Filee may answer AppKit's private corner-mask question on this macOS. Outside the tested range the
    /// override is never installed: the windows keep the rounded corners macOS draws, and nothing else changes.
    public static func squareCornersAllowed(on v: Version) -> Bool {
        v >= squareCornersFirst && v < squareCornersUntested
    }

    /// Settings' note beside the Square choice when it isn't allowed; nil when it is.
    public static func squareCornersNote(on v: Version) -> String? {
        if squareCornersAllowed(on: v) { return nil }
        if v < squareCornersFirst { return "Square corners need macOS \(squareCornersFirst.major) or later. Windows keep their rounded corners." }
        return "Square corners aren't tested on macOS \(v) yet. Windows keep the system's rounded corners."
    }

    // MARK: Menu images

    /// Where a menu shows. macOS 27 hides menu item images unless an app says otherwise (`preferredImageVisibility`).
    public enum MenuPlace: Sendable { case menuBar, contextMenu }

    /// Filee's rule (roadmap item 6): text only in the menu bar, icons in right-click and pop-up menus.
    public static func menuImagesVisible(in place: MenuPlace) -> Bool { place == .contextMenu }

    /// From macOS 27, menus hide images by default, so Filee says what it wants on each item.
    public static let menuImageVisibilityFirst = Version(27, 0)

    // MARK: Quick Look

    /// From macOS 27.3 Quick Look draws Markdown itself (headings, lists, code), so the side preview shows it rendered;
    /// earlier systems show the plain text or the file's icon.
    public static let quickLookMarkdownFirst = Version(27, 3)

    public static func quickLookRendersMarkdown(on v: Version) -> Bool { v >= quickLookMarkdownFirst }
}
