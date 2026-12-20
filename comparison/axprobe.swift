// axprobe: the Accessibility and pasteboard helper of compare.py. It reads and presses other apps' menus, windows and
// dialogs, and never changes a file. Every command prints 1 JSON document.
//
//   axprobe menus <bundleId>                        every menu item: path, key, enabled
//   axprobe press <bundleId> <menu> <item prefix>   presses the first item of <menu> whose title starts with the prefix
//   axprobe windows <bundleId>                      the app's on-screen windows: id, title, frame
//   axprobe frame <bundleId> <x> <y> <w> <h>        moves and sizes the app's main window
//   axprobe audit <bundleId>                        the main window's Accessibility tree: roles, controls, unlabelled ones
//   axprobe dialog <bundleId>                       sheets and dialogs: title, texts, buttons
//   axprobe click <bundleId> <button title>         presses that button in a sheet or dialog
//   axprobe key <bundleId> <escape|return>          sends the key to the app (dismisses a dialog)
//   axprobe pbfiles <path...>                       puts these files on the general pasteboard, as Finder's Copy does
//   axprobe pbsave <file> | pbrestore <file>        saves and restores the whole general pasteboard
//   axprobe luma <png>                              mean luminance (0-1) of an image
//   axprobe trusted                                 whether this process has Accessibility access

import AppKit
import ApplicationServices

func out(_ value: Any) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}

func fail(_ message: String) -> Never {
    out(["ok": false, "error": message])
    exit(1)
}

func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

func str(_ el: AXUIElement, _ name: String) -> String {
    (attr(el, name) as? String) ?? ""
}

func children(_ el: AXUIElement) -> [AXUIElement] {
    (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func appElement(_ bundleId: String) -> (AXUIElement, NSRunningApplication) {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else { fail("not running: \(bundleId)") }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(el, 3)
    return (el, app)
}

func frame(_ el: AXUIElement) -> [String: Double]? {
    guard let p = attr(el, kAXPositionAttribute), let s = attr(el, kAXSizeAttribute) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return ["x": Double(pt.x), "y": Double(pt.y), "w": Double(sz.width), "h": Double(sz.height)]
}

func keyName(_ item: AXUIElement) -> String {
    let char = str(item, kAXMenuItemCmdCharAttribute)
    if char.isEmpty { return "" }
    let mods = (attr(item, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
    var s = ""
    if mods & 4 != 0 { s += "⌃" }
    if mods & 2 != 0 { s += "⌥" }
    if mods & 1 != 0 { s += "⇧" }
    if mods & 8 == 0 { s += "⌘" }
    return s + char
}

func walkMenu(_ menu: AXUIElement, path: [String], into items: inout [[String: Any]], depth: Int) {
    if depth > 6 { return }
    for item in children(menu) {
        let title = str(item, kAXTitleAttribute)
        if title.isEmpty { continue }  // separators
        let p = path + [title]
        let sub = children(item).first { str($0, kAXRoleAttribute) == kAXMenuRole }
        items.append(["path": p, "key": keyName(item), "enabled": (attr(item, kAXEnabledAttribute) as? Bool) ?? false, "submenu": sub != nil])
        if let sub = sub { walkMenu(sub, path: p, into: &items, depth: depth + 1) }
    }
}

func menus(_ bundleId: String) {
    let (el, _) = appElement(bundleId)
    guard let bar = attr(el, kAXMenuBarAttribute) else { fail("no menu bar (Accessibility access?)") }
    var items: [[String: Any]] = []
    for top in children(bar as! AXUIElement) {
        let title = str(top, kAXTitleAttribute)
        if title.isEmpty || title == "Apple" { continue }
        for menu in children(top) { walkMenu(menu, path: [title], into: &items, depth: 0) }
    }
    out(["ok": true, "items": items])
}

func topMenu(_ el: AXUIElement, _ name: String) -> AXUIElement? {
    guard let bar = attr(el, kAXMenuBarAttribute) else { return nil }
    for top in children(bar as! AXUIElement) where str(top, kAXTitleAttribute) == name {
        return children(top).first
    }
    return nil
}

func press(_ bundleId: String, _ menuName: String, _ prefix: String) {
    let (el, _) = appElement(bundleId)
    guard let menu = topMenu(el, menuName) else { fail("no menu \(menuName)") }
    let lower = prefix.lowercased()
    for item in children(menu) {
        let title = str(item, kAXTitleAttribute)
        guard title.lowercased().hasPrefix(lower) else { continue }
        let enabled = (attr(item, kAXEnabledAttribute) as? Bool) ?? false
        if !enabled { out(["ok": false, "title": title, "error": "disabled"]); exit(1) }
        let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
        out(["ok": r == .success, "title": title])
        exit(r == .success ? 0 : 1)
    }
    fail("no item starting with \(prefix) in \(menuName)")
}

func cgWindows(_ pid: pid_t) -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { w in
        guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
              let b = w[kCGWindowBounds as String] as? [String: CGFloat], b["Width"]! > 150, b["Height"]! > 100 else { return nil }
        return ["id": w[kCGWindowNumber as String] as! Int, "title": w[kCGWindowName as String] as? String ?? "",
                "x": b["X"]!, "y": b["Y"]!, "w": b["Width"]!, "h": b["Height"]!]
    }
}

func mainWindow(_ el: AXUIElement) -> AXUIElement? {
    if let w = attr(el, kAXMainWindowAttribute) { return (w as! AXUIElement) }
    if let w = attr(el, kAXFocusedWindowAttribute) { return (w as! AXUIElement) }
    return (attr(el, kAXWindowsAttribute) as? [AXUIElement])?.first
}

func setFrame(_ bundleId: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
    let (el, _) = appElement(bundleId)
    guard let win = mainWindow(el) else { fail("no window") }
    var pt = CGPoint(x: x, y: y), sz = CGSize(width: w, height: h)
    let p = AXValueCreate(.cgPoint, &pt)!, s = AXValueCreate(.cgSize, &sz)!
    let r1 = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p)
    let r2 = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, s)
    out(["ok": r1 == .success && r2 == .success, "frame": frame(win) ?? [:]])
}

let controlRoles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField",
                                 "AXSearchField", "AXSlider", "AXComboBox", "AXDisclosureTriangle", "AXIncrementor", "AXLink"]

func audit(_ bundleId: String) {
    let (el, _) = appElement(bundleId)
    guard let win = mainWindow(el) else { fail("no window") }
    var roles: [String: Int] = [:]
    var controls = 0
    var unlabelled: [[String: Any]] = []
    var nodes = 0
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    while nodes < 6000, let item = stack.popLast() {
        let (node, depth) = item
        nodes += 1
        let role = str(node, kAXRoleAttribute)
        roles[role, default: 0] += 1
        if controlRoles.contains(role) {
            controls += 1
            let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute]
                .map { str(node, $0) }.first { !$0.isEmpty }
            let titled = attr(node, kAXTitleUIElementAttribute) != nil
            if label == nil && !titled {
                unlabelled.append(["role": role, "subrole": str(node, kAXSubroleAttribute), "frame": frame(node) ?? [:]])
            }
        }
        if depth < 40 { for c in children(node) { stack.append((c, depth + 1)) } }
    }
    out(["ok": true, "nodes": nodes, "roles": roles, "controls": controls, "unlabelled": unlabelled.count,
         "unlabelled_items": Array(unlabelled.prefix(40))])
}

func findButton(_ el: AXUIElement, _ title: String, depth: Int = 0) -> AXUIElement? {
    if depth > 12 { return nil }
    for c in children(el) {
        if str(c, kAXRoleAttribute) == "AXButton" && str(c, kAXTitleAttribute).lowercased() == title.lowercased() { return c }
        if let b = findButton(c, title, depth: depth + 1) { return b }
    }
    return nil
}

func dialogs(_ el: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = []
    for w in (attr(el, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        let sub = str(w, kAXSubroleAttribute)
        if sub == "AXDialog" || sub == "AXSystemDialog" || sub == "AXFloatingWindow" { found.append(w); continue }
        // Finder asks inside its small progress window ("Copy"), a standard window with the buttons in a scroll area.
        if let f = frame(w), f["w"]! < 640, f["h"]! < 320, findButton(w, "Stop") != nil || findButton(w, "Replace") != nil
            || findButton(w, "Keep Both") != nil || findButton(w, "Skip") != nil {
            found.append(w)
        }
        for c in children(w) where str(c, kAXRoleAttribute) == "AXSheet" { found.append(c) }
    }
    return found
}

func collect(_ el: AXUIElement, role: String, into: inout [String], depth: Int = 0) {
    if depth > 12 { return }
    for c in children(el) {
        if str(c, kAXRoleAttribute) == role {
            let t = role == "AXStaticText" ? ((attr(c, kAXValueAttribute) as? String) ?? "") : str(c, kAXTitleAttribute)
            if !t.isEmpty { into.append(t) }
        }
        collect(c, role: role, into: &into, depth: depth + 1)
    }
}

func dialog(_ bundleId: String) {
    let (el, _) = appElement(bundleId)
    let found = dialogs(el).map { d -> [String: Any] in
        var texts: [String] = [], buttons: [String] = [], boxes: [String] = []
        collect(d, role: "AXStaticText", into: &texts)
        collect(d, role: "AXButton", into: &buttons)
        collect(d, role: "AXCheckBox", into: &boxes)
        return ["title": str(d, kAXTitleAttribute), "role": str(d, kAXRoleAttribute), "texts": texts, "buttons": buttons, "checkboxes": boxes]
    }
    out(["ok": true, "dialogs": found])
}


func click(_ bundleId: String, _ title: String) {
    let (el, _) = appElement(bundleId)
    for d in dialogs(el) {
        if let b = findButton(d, title) {
            let r = AXUIElementPerformAction(b, kAXPressAction as CFString)
            out(["ok": r == .success]); exit(0)
        }
    }
    fail("no button \(title)")
}

func key(_ bundleId: String, _ name: String) {
    let (_, app) = appElement(bundleId)
    let code: CGKeyCode = name == "return" ? 36 : 53
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        e.postToPid(app.processIdentifier)
    }
    out(["ok": true])
}

func pbfiles(_ paths: [String]) {
    let pb = NSPasteboard.general
    pb.clearContents()
    let ok = pb.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
    out(["ok": ok, "count": paths.count])
}

func pbsave(_ file: String) {
    var items: [[String: Data]] = []
    for item in NSPasteboard.general.pasteboardItems ?? [] {
        var d: [String: Data] = [:]
        for t in item.types { if let v = item.data(forType: t) { d[t.rawValue] = v } }
        items.append(d)
    }
    let data = try! PropertyListSerialization.data(fromPropertyList: items, format: .binary, options: 0)
    try! data.write(to: URL(fileURLWithPath: file))
    out(["ok": true, "items": items.count])
}

func pbrestore(_ file: String) {
    guard let data = FileManager.default.contents(atPath: file),
          let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]] else { fail("unreadable") }
    let pb = NSPasteboard.general
    pb.clearContents()
    let objs = items.map { d -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (t, v) in d { item.setData(v, forType: NSPasteboard.PasteboardType(t)) }
        return item
    }
    out(["ok": objs.isEmpty || pb.writeObjects(objs), "items": objs.count])
}

func luma(_ file: String) {
    guard let img = NSImage(contentsOfFile: file), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fail("unreadable") }
    let w = 64, h = 64
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var sum = 0.0
    for i in stride(from: 0, to: px.count, by: 4) {
        sum += (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
    }
    out(["ok": true, "luma": (sum / Double(w * h) * 1000).rounded() / 1000])
}

let a = CommandLine.arguments
guard a.count >= 2 else { fail("usage: see the top of axprobe.swift") }
switch (a[1], a.count) {
case ("trusted", _): out(["ok": true, "trusted": AXIsProcessTrusted()])
case ("menus", 3...): menus(a[2])
case ("press", 5...): press(a[2], a[3], a[4])
case ("windows", 3...): out(["ok": true, "windows": cgWindows(appElement(a[2]).1.processIdentifier)])
case ("frame", 7...): setFrame(a[2], Double(a[3])!, Double(a[4])!, Double(a[5])!, Double(a[6])!)
case ("audit", 3...): audit(a[2])
case ("dialog", 3...): dialog(a[2])
case ("click", 4...): click(a[2], a[3])
case ("key", 4...): key(a[2], a[3])
case ("pbfiles", 3...): pbfiles(Array(a[2...]))
case ("pbsave", 3...): pbsave(a[2])
case ("pbrestore", 3...): pbrestore(a[2])
case ("luma", 3...): luma(a[2])
default: fail("unknown command \(a[1])")
}
