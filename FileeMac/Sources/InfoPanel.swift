import AppKit
import AVFoundation
import CoreServices
import FileeCore
import ImageIO

/// Get Info (⌘I): 1 panel for the selection. The main thread shows what 1 stat gives;
/// folder sizes, size on disk, media, Spotlight and Launch Services details fill in from the background.
final class InfoPanel: NSObject, NSTextViewDelegate, NSWindowDelegate {
    static let shared = InfoPanel()

    private let panel = FileePanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 480), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
    private let text = NSTextView()
    private var generation = 0
    private var token = CancelToken()
    private var title = ""
    private var values: [String: String] = [:]
    /// The items shown: what the links at the bottom act on.
    private var paths: [String] = []

    /// 1 item shown: its path, whether it's a regular file (it has a checksum) or a folder (x follows read).
    private var single: (path: String, isFile: Bool, isFolder: Bool, isLink: Bool)?
    /// The single item's mode and owners, from the stat on the main thread; nil for a selection of several.
    private var mode: FileMode?
    private var ownerName = ""
    private var groupName = ""
    private var ownerID: Int?

    /// The Checksum row (SPEC 3, Get Info): worked out only when asked, on a background queue, cancelled by a new Get Info.
    private enum ChecksumState: Equatable {
        case idle
        case running(Double)
        case done(String)
        case failed(String)
    }
    private var checksumAlgorithm = ChecksumAlgorithm.sha256
    private var checksum = ChecksumState.idle
    private var checksumToken = CancelToken()
    private var checksumGen = 0
    /// The last check of the digest against the clipboard: true matches, false differs, nil the clipboard has no digest.
    private var clipboardMatch: Bool??

    /// The rows in the order they show. A row shows once it has a value.
    private static let order = [
        "Items", "Kind", "Where", "Size", "On disk", "Files", "Folders",
        "Created", "Modified", "Added", "Last opened",
        "Dimensions", "Video", "Duration", "Pages", "Camera", "Taken", "Version",
        "Opens with", "Tags", "Where from", "Points to", "Checksum", "Permissions", "Owner", "Group", "Everyone",
        "Executable", "Flags", "Volume",
    ]
    /// Rows drawn from the panel's own state (links and menus), not from `values`.
    private static let richRows: Set<String> = ["Checksum", "Owner", "Group", "Everyone", "Executable"]
    private static let calculating = "Calculating…"
    /// Get Info's smallest size: the labels and a short value still fit on 1 line.
    static let minSize = NSSize(width: 320, height: 240)

    override init() {
        super.init()
        panel.title = "Info"
        panel.isFloatingPanel = true
        // Stays while another app is in front: its values can be read and copied next to that app.
        panel.hidesOnDeactivate = false
        // Resizable: a long path or a list of tags reads on fewer lines. The size is kept in state.json.
        panel.contentMinSize = Self.minSize
        if let size = AppDelegate.shared.panelSize("info", min: Self.minSize, window: panel) { panel.setContentSize(size) }
        panel.delegate = self
        let scroll = NSScrollView(frame: panel.contentRect(forFrameRect: panel.frame))
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        text.isEditable = false
        text.isSelectable = true
        text.delegate = self
        text.isRichText = true
        text.setAccessibilityLabel("Info")
        text.textContainerInset = NSSize(width: Theme.Space.m, height: Theme.Space.m)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        text.backgroundColor = Theme.surface
        panel.contentView = scroll
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        AppDelegate.shared.rememberPanelSize("info", panel.contentRect(forFrameRect: panel.frame).size)
    }

    func show(_ items: [FileItem]) {
        generation += 1
        token.cancel()
        token = CancelToken()
        values = [:]
        resetChecksum()
        checksumAlgorithm = ChecksumAlgorithm(rawValue: Theme.settings.infoChecksumAlgorithm) ?? .sha256
        single = items.count == 1 ? (items[0].path, items[0].kind == .file, items[0].kind == .directory, items[0].kind == .symlink) : nil
        mode = nil
        ownerID = nil
        title = items.count == 1 ? items[0].name : Format.items(items.count)
        paths = items.map(\.path)
        if items.count == 1 { fillOne(items[0]) } else { fillMany(items) }
        render()
        if !panel.isVisible {
            if let w = NSApp.keyWindow { panel.setFrameTopLeftPoint(NSPoint(x: w.frame.maxX - panel.frame.width - 20, y: w.frame.maxY - 60)) }
            panel.orderFront(nil)
        }
        let gen = generation, token = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.loadDetails(items, gen: gen, token: token)
        }
    }

    // MARK: Main thread: what the listing and 1 stat give

    private func fillOne(_ it: FileItem) {
        values["Kind"] = Format.kind(it)
        values["Where"] = ArchiveCache.shared.displayPath(it.parent).abbreviatingHome
        let attrs = (try? FileManager.default.attributesOfItem(atPath: it.path)) ?? [:]
        if it.kind == .directory {
            values["Size"] = Self.calculating
        } else {
            values["Size"] = Format.size(it.size, base1000: Theme.settings.sizeUnitBase1000)
        }
        if let c = attrs[.creationDate] as? Date { values["Created"] = Format.dateAndTime(c.timeIntervalSince1970) }
        if let m = attrs[.modificationDate] as? Date { values["Modified"] = Format.dateAndTime(m.timeIntervalSince1970) }
        if it.added > 0 { values["Added"] = Format.dateAndTime(it.added) }
        // The full mode (special bits too), without following a link: attributesOfItem's posixPermissions drops nothing
        // there, but lstat is what setMode reads back.
        if let m = FileOps.mode(it.path) ?? (attrs[.posixPermissions] as? Int).map({ FileMode($0) }) {
            mode = m
            ownerName = attrs[.ownerAccountName] as? String ?? ""
            groupName = attrs[.groupOwnerAccountName] as? String ?? ""
            ownerID = (attrs[.ownerAccountID] as? NSNumber)?.intValue
            values["Permissions"] = Self.modeText(m, folder: it.kind == .directory)
        }
        var flags: [String] = []
        if attrs[.immutable] as? Bool == true { flags.append("Locked") }
        if it.isHidden { flags.append("Invisible") }
        if !flags.isEmpty { values["Flags"] = flags.joined(separator: " · ") }
        if it.kind == .symlink, let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: it.path) { values["Points to"] = ArchiveCache.shared.displayPath(dest) }
    }

    private func fillMany(_ items: [FileItem]) {
        let folders = items.filter { $0.kind == .directory }.count
        values["Items"] = Format.items(items.count)
        let parents = Set(items.map(\.parent))
        if parents.count == 1, let p = parents.first { values["Where"] = ArchiveCache.shared.displayPath(p).abbreviatingHome }
        values["Size"] = folders > 0 ? Self.calculating : Format.size(items.reduce(0) { $0 + max(0, $1.size) }, base1000: Theme.settings.sizeUnitBase1000)
    }

    // MARK: Background

    private func loadDetails(_ items: [FileItem], gen: Int, token: CancelToken) {
        let items = items.filter { !ArchiveCache.shared.leavesArchive($0.path) }
        let one = items.count == 1 ? items[0] : nil
        if let one, one.kind != .directory {
            let v = try? one.url.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            if let a = v?.totalFileAllocatedSize { post(["On disk": Format.size(Int64(a), base1000: Theme.settings.sizeUnitBase1000)], gen) }
        }
        if let one { loadMetadata(one, gen: gen) }

        // Sizes: the files' own sizes plus a walk of each folder.
        guard items.contains(where: { $0.kind == .directory }) else { return }
        var total = DirectoryLister.Usage()
        var looseFiles: [URL] = []
        for it in items where it.kind != .directory {
            total.files += 1
            total.bytes += max(0, it.size)
            looseFiles.append(it.url)
        }
        for url in looseFiles {
            total.allocated += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        let folders = items.filter { $0.kind == .directory }
        total.folders += items.count > 1 ? folders.count : 0
        for f in folders {
            let before = total
            let u = DirectoryLister.usage(f.path, cancelled: { token.isCancelled }, progress: { [weak self] part in
                self?.post(Self.sizeRows(before + part, done: false), gen)
            })
            if token.isCancelled { return }
            total = total + u
        }
        post(Self.sizeRows(total, done: true), gen)
    }

    private static func sizeRows(_ u: DirectoryLister.Usage, done: Bool) -> [String: String] {
        let more = done ? "" : " so far"
        return [
            "Size": Format.size(u.bytes, base1000: Theme.settings.sizeUnitBase1000) + more,
            "On disk": Format.size(u.allocated, base1000: Theme.settings.sizeUnitBase1000) + more,
            "Files": u.files.formatted() + more,
            "Folders": u.folders.formatted() + more,
        ]
    }

    private func loadMetadata(_ it: FileItem, gen: Int) {
        let url = it.url
        var rows: [String: String] = [:]
        let v = try? url.resourceValues(forKeys: [.tagNamesKey, .volumeLocalizedNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let tags = v?.tagNames, !tags.isEmpty { rows["Tags"] = tags.joined(separator: ", ") }
        if let name = v?.volumeLocalizedName {
            rows["Volume"] = v.flatMap(URL.freeSpace).map { "\(name) · \(Format.size($0, base1000: Theme.settings.sizeUnitBase1000)) free" } ?? name
        }
        if let md = MDItemCreateWithURL(nil, url as CFURL) {
            if let used = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date { rows["Last opened"] = Format.dateAndTime(used.timeIntervalSince1970) }
            if let from = MDItemCopyAttribute(md, kMDItemWhereFroms) as? [String], let first = from.first(where: { !$0.isEmpty }) { rows["Where from"] = first }
        }
        if it.ext == "app", let info = Bundle(url: url)?.infoDictionary {
            let short = info["CFBundleShortVersionString"] as? String
            let build = info["CFBundleVersion"] as? String
            if let short { rows["Version"] = build.map { $0 == short ? short : "\(short) (\($0))" } ?? short }
        }
        if it.kind != .directory, let app = NSWorkspace.shared.urlForApplication(toOpen: url) {
            rows["Opens with"] = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        }
        if it.kind == .file {
            rows.merge(Self.imageRows(url)) { $1 }
            if it.ext == "pdf", let doc = CGPDFDocument(url as CFURL) { rows["Pages"] = doc.numberOfPages.formatted() }
        }
        post(rows, gen)
        if ["mp4", "mov", "m4v", "mp3", "wav", "m4a", "aac", "mkv", "aif", "aiff", "flac"].contains(it.ext) {
            Task { [weak self] in
                let rows = await Self.mediaRows(url)
                self?.post(rows, gen)
            }
        }
    }

    private static func imageRows(_ url: URL) -> [String: String] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return [:] }
        var rows = ["Dimensions": "\(w) × \(h) px"]
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = (tiff[kCGImagePropertyTIFFMake] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let model = (tiff[kCGImagePropertyTIFFModel] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let camera = model.hasPrefix(make) ? model : [make, model].filter { !$0.isEmpty }.joined(separator: " ")
            if !camera.isEmpty { rows["Camera"] = camera }
        }
        // EXIF dates read "2026:10:08 14:05:01".
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String, taken.count >= 19 {
            // The camera's clock has no time zone: read as this Mac's.
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let d = f.date(from: String(taken.prefix(19))) { rows["Taken"] = Format.dateAndTime(d.timeIntervalSince1970) }
        }
        return rows
    }

    private static func mediaRows(_ url: URL) async -> [String: String] {
        let asset = AVURLAsset(url: url)
        var rows: [String: String] = [:]
        if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 {
            let s = Int(d.seconds)
            rows["Duration"] = String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions) {
            let (size, transform, fps, formats) = loaded
            let shown = size.applying(transform)
            var parts = ["\(Int(abs(shown.width))) × \(Int(abs(shown.height)))"]
            if fps > 0 { parts.append(fps.rounded() == fps ? "\(Int(fps)) fps" : String(format: "%.2f fps", fps)) }
            if let f = formats.first { parts.append(codecName(CMFormatDescriptionGetMediaSubType(f))) }
            rows["Video"] = parts.joined(separator: " · ")
        }
        return rows
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let s = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .ascii) ?? "?"
        switch s {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "apcn", "apcs", "apco", "apch", "ap4h", "ap4x": return "ProRes"
        default: return s.trimmingCharacters(in: .whitespaces)
        }
    }

    /// "drwxr-xr-x (755)".
    private static func modeText(_ m: FileMode, folder: Bool) -> String { "\(m.symbolic(folder: folder)) (\(m.octal))" }

    // MARK: Checksum

    private func resetChecksum() {
        checksumGen += 1
        checksumToken.cancel()
        checksumToken = CancelToken()
        checksum = .idle
        clipboardMatch = nil
    }

    private var showsChecksum: Bool { single?.isFile == true }

    /// Works out the digest off the main thread; progress every 0.1 s. A new Get Info or a Cancel stops it between chunks.
    func startChecksum() {
        guard showsChecksum, let path = single?.path else { return }
        resetChecksum()
        checksum = .running(0)
        render()
        let gen = checksumGen, token = checksumToken, algorithm = checksumAlgorithm
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: ChecksumState
            do {
                let digest = try Checksum.file(path, algorithm: algorithm, cancelled: { token.isCancelled }, progress: { done, size in
                    let f = size > 0 ? Double(done) / Double(size) : 1
                    DispatchQueue.main.async { [weak self] in
                        guard let self, gen == self.checksumGen, case .running = self.checksum else { return }
                        self.checksum = .running(f)
                        self.render()
                    }
                })
                result = .done(digest)
            } catch ChecksumError.cancelled {
                result = .idle
            } catch {
                result = .failed(error.localizedDescription)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.checksumGen else { return }
                self.checksum = result
                if case .done = result { self.compareWithClipboard(quiet: true) }
                self.render()
            }
        }
    }

    private func cancelChecksum() {
        resetChecksum()
        render()
    }

    /// The digest against the clipboard's text. `quiet`: right after a calculation, a clipboard with no digest shows nothing.
    private func compareWithClipboard(quiet: Bool) {
        guard case .done(let digest) = checksum else { return }
        let match = Checksum.matches(digest, clipboard: Clipboard.board.string(forType: .string) ?? "")
        clipboardMatch = quiet && match == nil ? nil : .some(match)
    }

    // MARK: Permissions

    private var readOnly: Bool { ProcessInfo.processInfo.environment["FILEE_READONLY"] == "1" }

    /// Whether the Permissions rows take clicks: 1 item that isn't a link, and an owner who is us (or root).
    private var editsPermissions: Bool {
        guard let single, !single.isLink, mode != nil, !readOnly, !ArchiveCache.shared.isInsideResolved(single.path) else { return false }
        let uid = Int(getuid())
        return uid == 0 || ownerID == nil || ownerID == uid
    }

    /// The mode as it is on disk now: an Undo (⌘Z) or another app may have changed it since the panel opened.
    /// Operations calls it after an Undo or Redo of a permissions change.
    func refreshMode() {
        guard let path = single?.path, mode != nil, let now = FileOps.mode(path), now != mode else { return }
        mode = now
        values["Permissions"] = Self.modeText(now, folder: single?.isFolder == true)
        render()
    }

    private func setMode(_ new: FileMode) {
        guard let path = single?.path, let old = mode, new != old else { return }
        guard OperationCenter.shared.setMode(path, new) != nil else { return }
        mode = FileOps.mode(path) ?? new
        if let m = mode { values["Permissions"] = Self.modeText(m, folder: single?.isFolder == true) }
        render()
    }

    @objc private func pickAccess(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2, let who = Int(pair[0]).flatMap({ FileMode.Who(rawValue: $0) }),
              let access = PermissionAccess(rawValue: pair[1]) else { return }
        refreshMode()
        guard let m = mode else { return }
        setMode(m.setting(access, for: who, folder: single?.isFolder == true))
    }

    @objc private func pickExecutable(_ sender: NSMenuItem) {
        refreshMode()
        guard let m = mode else { return }
        setMode(m.settingExecutable(sender.tag == 1))
    }

    @objc private func pickAlgorithm(_ sender: NSMenuItem) {
        guard let a = (sender.representedObject as? String).flatMap({ ChecksumAlgorithm(rawValue: $0) }) else { return }
        checksumAlgorithm = a
        // The next Get Info starts with it.
        AppDelegate.shared.updateSettings { $0.infoChecksumAlgorithm = a.rawValue }
        // Picking 1 is asking for it.
        startChecksum()
    }

    /// The menu a ▾ link opens: algorithms, an access level, or executable.
    private func menu(for url: URL) -> NSMenu? {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        refreshMode()
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch parts?.path ?? "" {
        case "algorithm":
            for a in ChecksumAlgorithm.allCases {
                let item = NSMenuItem(title: a.title, action: #selector(pickAlgorithm(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = a.rawValue
                item.state = a == checksumAlgorithm ? .on : .off
                menu.addItem(item)
            }
        case "access":
            guard let raw = parts?.queryItems?.first(where: { $0.name == "who" })?.value,
                  let who = FileMode.Who.allCases.first(where: { "\($0)" == raw }), let m = mode else { return nil }
            // Write only is a folder's drop box; a file has no use for it (Finder doesn't offer it either).
            for a in PermissionAccess.allCases where a != .writeOnly || single?.isFolder == true || m.access(who) == .writeOnly {
                let item = NSMenuItem(title: a.title, action: #selector(pickAccess(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ["\(who.rawValue)", a.rawValue]
                item.state = m.access(who) == a ? .on : .off
                menu.addItem(item)
            }
        case "executable":
            guard let m = mode else { return nil }
            for (title, tag) in [("Yes: runs as a program", 1), ("No", 0)] {
                let item = NSMenuItem(title: title, action: #selector(pickExecutable(_:)), keyEquivalent: "")
                item.target = self
                item.tag = tag
                item.state = m.isExecutable == (tag == 1) ? .on : .off
                menu.addItem(item)
            }
        default: return nil
        }
        return menu
    }

    /// Opens a ▾ link's menu under the link's text.
    private func popMenu(_ menu: NSMenu, at charIndex: Int) {
        var point = text.convert(text.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        if let lm = text.layoutManager, let tc = text.textContainer, charIndex < (text.textStorage?.length ?? 0) {
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: charIndex, length: 1), actualCharacterRange: nil)
            let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            point = NSPoint(x: rect.minX + text.textContainerOrigin.x, y: rect.maxY + text.textContainerOrigin.y + 2)
        }
        menu.popUp(positioning: nil, at: point, in: text)
    }

    // MARK: Rich rows

    private func link(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents()
        c.scheme = "filee-info"
        c.path = path
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.url!
    }

    /// A row drawn from state: pieces of text, each with an optional link, colour and font. Nil hides the row.
    private func richValue(_ k: String) -> [(String, URL?, NSColor?, NSFont?)]? {
        let dot: (String, URL?, NSColor?, NSFont?) = ("  ·  ", nil, Theme.muted, nil)
        switch k {
        case "Checksum":
            guard showsChecksum else { return nil }
            let name: (String, URL?, NSColor?, NSFont?) = ("\(checksumAlgorithm.title) ▾", link("algorithm"), nil, nil)
            switch checksum {
            case .idle:
                return [name, dot, ("Calculate", link("checksum"), nil, Theme.ui(.body, weight: .semibold))]
            case .running(let f):
                return [name, dot, ("Calculating… \(Int((f * 100).rounded(.down)))%", nil, Theme.muted, nil), dot, ("Cancel", link("cancelChecksum"), nil, nil)]
            case .failed(let why):
                return [name, dot, (why, nil, Theme.warning, nil), dot, ("Try Again", link("checksum"), nil, nil)]
            case .done(let digest):
                var out: [(String, URL?, NSColor?, NSFont?)] = [name, ("\u{2028}", nil, nil, nil),
                    (digest, nil, nil, Theme.mono(.caption)), ("\u{2028}", nil, nil, nil),
                    ("Copy", link("copyChecksum"), nil, nil), dot, ("Compare with Clipboard", link("compare"), nil, nil)]
                switch clipboardMatch {
                case .some(.some(true)): out += [dot, ("✓ Matches the clipboard", nil, Theme.success, Theme.ui(.body, weight: .semibold))]
                case .some(.some(false)): out += [dot, ("✗ Doesn't match the clipboard", nil, Theme.dangerText, Theme.ui(.body, weight: .semibold))]
                case .some(.none): out += [dot, ("No \(checksumAlgorithm.title) on the clipboard", nil, Theme.muted, nil)]
                case .none: break
                }
                return out
            }
        case "Owner", "Group", "Everyone":
            guard let m = mode else { return nil }
            let who: FileMode.Who = k == "Owner" ? .owner : k == "Group" ? .group : .everyone
            var out: [(String, URL?, NSColor?, NSFont?)] = []
            if who == .owner, !ownerName.isEmpty {
                out += [(ownerName + (ownerID == Int(getuid()) ? " (you)" : ""), nil, nil, nil), dot]
            }
            if who == .group, !groupName.isEmpty { out += [(groupName, nil, nil, nil), dot] }
            let access = m.access(who).title
            out.append(editsPermissions ? ("\(access) ▾", link("access", ["who": "\(who)"]), nil, nil) : (access, nil, nil, nil))
            return out
        case "Executable":
            guard let single, single.isFile, let m = mode else { return nil }
            let v = m.isExecutable ? "Yes" : "No"
            return [editsPermissions ? ("\(v) ▾", link("executable"), nil, nil) : (v, nil, nil, nil)]
        default:
            return nil
        }
    }

    // MARK: Showing

    private func post(_ rows: [String: String], _ gen: Int) {
        guard !rows.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, gen == self.generation else { return }
            self.values.merge(rows) { $1 }
            self.render()
        }
    }

    private func render() {
        let out = NSMutableAttributedString(string: title + "\n\n", attributes: [.font: Theme.ui(.title, weight: .bold), .foregroundColor: Theme.fg])
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 110)]
        para.headIndent = 110
        para.paragraphSpacing = Theme.Space.xs
        for k in Self.order {
            if Self.richRows.contains(k) {
                guard let pieces = richValue(k) else { continue }
                out.append(NSAttributedString(string: "\(k)\t", attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted, .paragraphStyle: para]))
                for (s, url, colour, font) in pieces {
                    var attrs: [NSAttributedString.Key: Any] = [.font: font ?? Theme.ui(.body), .foregroundColor: colour ?? Theme.fg, .paragraphStyle: para]
                    if let url { attrs[.link] = url }
                    out.append(NSAttributedString(string: s, attributes: attrs))
                }
                out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: para]))
                continue
            }
            guard let v = values[k] else { continue }
            let pending = v == Self.calculating || v.hasSuffix(" so far")
            out.append(NSAttributedString(string: "\(k)\t", attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted, .paragraphStyle: para]))
            var attrs: [NSAttributedString.Key: Any] = [.font: Theme.ui(.body), .foregroundColor: pending ? Theme.muted : Theme.fg, .paragraphStyle: para]
            // Where and Points to are links: a click shows that folder in Filee.
            if k == "Where" || k == "Points to" {
                var c = URLComponents()
                c.scheme = "filee-info"
                c.path = "show"
                c.queryItems = [URLQueryItem(name: "path", value: k == "Where" ? (paths.first.map { ($0 as NSString).deletingLastPathComponent } ?? "/")
                    : paths.first.flatMap(FileOps.linkTarget) ?? v.expandingHome)]
                attrs[.link] = c.url
            }
            out.append(NSAttributedString(string: "\(v)\n", attributes: attrs))
        }
        // Actions as links, one click each: values themselves can be selected and copied (⌘C).
        out.append(NSAttributedString(string: "\n"))
        let actions = [("Copy Path", "copy"), ("Show in Filee", "reveal"), ("Reveal in Finder", "finder")]
        for (i, (title, id)) in actions.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "   ·   ", attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted])) }
            out.append(NSAttributedString(string: title, attributes: [.font: Theme.ui(.body, weight: .semibold), .link: URL(string: "filee-info:" + id)!]))
        }
        text.textStorage?.setAttributedString(out)
        text.linkTextAttributes = [.foregroundColor: Theme.accentText, .cursor: NSCursor.pointingHand]
    }

    /// QA: every link in the panel, and a click on one.
    var qaLinks: [URL] {
        var links: [URL] = []
        guard let storage = text.textStorage else { return links }
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
            if let u = v as? URL { links.append(u) }
        }
        return links
    }

    func qaClick(_ link: URL) -> Bool { textView(text, clickedOnLink: link, at: 0) }

    /// QA: a ▾ link's menu ("algorithm", "access?who=owner", "executable") and the titles in it, the checked 1 first marked ✓.
    func qaMenuTitles(_ link: URL) -> [String] {
        (menu(for: link)?.items ?? []).map { ($0.state == .on ? "✓ " : "") + $0.title }
    }

    /// QA: picks the item of a ▾ link's menu whose title starts with `title`, as a click in the open menu would.
    func qaPick(_ link: URL, _ title: String) -> Bool {
        guard let item = menu(for: link)?.items.first(where: { $0.title.hasPrefix(title) }), let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    /// QA: the checksum row's state ("idle", "running", "done", "failed") and the digest or the reason.
    var qaChecksum: (state: String, value: String) {
        switch checksum {
        case .idle: return ("idle", "")
        case .running(let f): return ("running", "\(f)")
        case .done(let d): return ("done", d)
        case .failed(let why): return ("failed", why)
        }
    }

    /// QA: the single item's mode bits as shown.
    var qaMode: Int? { mode?.bits }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.scheme == "filee-info", let w = AppDelegate.shared.activeWindow else { return false }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let action = parts?.path ?? ""
        switch action {
        case "copy":
            Clipboard.board.clearContents()
            Clipboard.board.setString(paths.map { ArchiveCache.shared.displayPath($0) }.joined(separator: "\n"), forType: .string)
            w.showMessage("📋 Copied \(paths.count == 1 ? "path" : "\(paths.count) paths")", detail: paths.first.map { ArchiveCache.shared.displayPath($0).abbreviatingHome })
        case "reveal":
            guard let first = paths.first else { return true }
            w.activePane.navigate(to: (first as NSString).deletingLastPathComponent, select: paths)
            w.window?.makeKeyAndOrderFront(nil)
        case "finder":
            guard !OperationCenter.shared.refuseIfReadOnly(paths) else { return true }
            w.revealInFinder(paths)
        case "checksum": startChecksum()
        case "cancelChecksum": cancelChecksum()
        case "copyChecksum":
            guard case .done(let digest) = checksum else { return true }
            Clipboard.board.clearContents()
            Clipboard.board.setString(digest, forType: .string)
            clipboardMatch = .some(true)
            render()
            w.showMessage("📋 Copied \(checksumAlgorithm.title)", detail: digest)
        case "compare":
            compareWithClipboard(quiet: false)
            render()
        case "algorithm", "access", "executable":
            guard action == "algorithm" || editsPermissions else { return true }
            guard let menu = menu(for: url) else { return true }
            popMenu(menu, at: charIndex)
        case "show":
            let folder = parts?.queryItems?.first { $0.name == "path" }?.value ?? "/"
            if let message = single.flatMap({ ArchiveUI.linkMessage($0.path) }) { w.showMessage(message, error: true); return true }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), !isDir.boolValue {
                w.activePane.navigate(to: (folder as NSString).deletingLastPathComponent, select: [folder])
            } else {
                w.activePane.navigate(to: folder)
            }
            w.window?.makeKeyAndOrderFront(nil)
        default: return false
        }
        return true
    }

    /// QA: the panel's text.
    var shownText: String { text.string }

    func close() { panel.orderOut(nil) }

    /// QA screenshots of the panel.
    var qaContentView: NSView? { panel.contentView }

    /// QA: the panel's content size, set as a drag of its edge would (and remembered, as the drag's end is).
    func qaResize(to size: NSSize) {
        panel.setContentSize(NSSize(width: max(size.width, Self.minSize.width), height: max(size.height, Self.minSize.height)))
        windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
    }

    var qaContentSize: NSSize { panel.contentRect(forFrameRect: panel.frame).size }
}

extension DirectoryLister.Usage {
    static func + (a: Self, b: Self) -> Self {
        var c = a
        c.bytes += b.bytes
        c.allocated += b.allocated
        c.files += b.files
        c.folders += b.folders
        return c
    }
}
