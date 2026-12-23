import AppKit

/// Wraps the Terminal commands README.md documents for "make Filee the default file
/// viewer" and Path Finder's "hide Finder's desktop" / "quit Finder" toggles.
enum FinderIntegration {
    static var filleeBundleID: String { Bundle.main.bundleIdentifier ?? "com.nicolasdeville.filee" }

    static func isDefaultFileViewer() -> Bool {
        preference("NSFileViewer", kCFPreferencesAnyApplication) as? String == filleeBundleID
    }

    static func setDefaultFileViewer(_ on: Bool) {
        if on {
            defaultsRun(["write", "-g", "NSFileViewer", filleeBundleID])
        } else {
            defaultsRun(["delete", "-g", "NSFileViewer"])
        }
    }

    static func isDesktopHidden() -> Bool {
        let v = preference("CreateDesktop", "com.apple.finder" as CFString)
        return (v as? NSNumber)?.boolValue == false || ["0", "false", "no"].contains((v as? String)?.lowercased())
    }

    static func setDesktopHidden(_ hidden: Bool) {
        defaultsRun(["write", "com.apple.finder", "CreateDesktop", "-bool", hidden ? "false" : "true"])
        relaunchFinder()
    }

    static func quitFinder() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.terminate()
    }

    private static func relaunchFinder() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Finder"]
        try? p.run()
        p.waitUntilExit()
    }

    /// What another program (or Terminal) set, as it is now; nil if it isn't set. Read in this process: Settings asks each time
    /// it opens or comes forward, and running `defaults` for each answer kept the window waiting.
    private static func preference(_ key: String, _ app: CFString) -> Any? {
        CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(key as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func defaultsRun(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
    }
}
