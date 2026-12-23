import AppKit
import FileeCore

/// One drawing for both folders. The copy's filling line remains clear between the tick lanes.
final class DifferenceTicksView: NSView {
    struct Hit: Equatable {
        let side: Int
        let index: Int
    }
    private enum Metrics {
        static let lane = CGFloat(6)
        static let left = CGFloat(7)
        static let right = CGFloat(18)
        static let hoverHeight = CGFloat(5)
        static let slack = CGFloat(3)
        static let dragDistance = CGFloat(3)
    }
    /// How far the left ticks reach into the left pane, whose scroll bar moves clear of them.
    static let scrollBarRoom = (SpineView.width - 1) / 2 - Metrics.left
    unowned let session: CompareSession
    private(set) var ticks: [[DifferenceMap.Tick]] = [[], []]
    private(set) var intervals: [NSRect] = [.zero, .zero]
    private var pointed: Hit?
    private var pressed: (hit: Hit, item: String, event: NSEvent)?
    private var dragging = false
    private var tracking: NSTrackingArea?

    init(session: CompareSession) {
        self.session = session
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    /// Only vertical geometry matters; moving the divider sideways keeps the cached row positions.
    func reproject(force: Bool = false) {
        let next = session.window.panes.map { pane -> NSRect in
            // Beside the files only: not beside the column headings, nor the Size Browser's line of text.
            let scroll = pane.fileView.scroll, clip = scroll.contentView
            var area = clip.frame
            area.size.height -= clip.contentInsets.top
            if scroll.isFlipped { area.origin.y += clip.contentInsets.top }
            let r = convert(area, from: scroll)
            return NSRect(x: 0, y: max(bounds.minY, r.minY), width: bounds.width,
                          height: max(0, min(bounds.maxY, r.maxY) - max(bounds.minY, r.minY)))
        }
        guard next.count == 2, force || next != intervals else { return }
        intervals = next
        ticks = (0..<2).map { session.maps[$0].ticks(height: Double(intervals[$0].height)) }
        pointed = nil
        needsDisplay = true
        coverChanged()
    }

    /// The ticks moved, or Copy and Move came or went over them: the tooltips and the pointer follow.
    func coverChanged() {
        removeAllToolTips()
        for rect in hitRects { addToolTip(rect, owner: self, userData: nil) }
        window?.invalidateCursorRects(for: self)
        if let handle = session.window.spine.handle { window?.invalidateCursorRects(for: handle) }
    }

    override func layout() {
        super.layout()
        reproject()
    }

    private func lane(_ side: Int) -> NSRect {
        NSRect(x: side == 0 ? Metrics.left : Metrics.right, y: intervals[side].minY,
               width: Metrics.lane, height: intervals[side].height)
    }

    func drawnRect(_ hit: Hit) -> NSRect {
        let tick = ticks[hit.side][hit.index], area = lane(hit.side)
        let height = min(area.height, pointed == hit ? Metrics.hoverHeight : CGFloat(DifferenceMap.tickHeight))
        let width = tick.mark == .older ? Metrics.lane / 2 : Metrics.lane
        let x = hit.side == 0 ? area.maxX - width : area.minX
        let y = min(area.maxY - height, max(area.minY, area.minY + CGFloat(tick.centre) - height / 2))
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func lowerBound(_ y: CGFloat, side: Int) -> Int {
        var low = 0, high = ticks[side].count
        while low < high {
            let mid = (low + high) / 2
            if CGFloat(ticks[side][mid].centre) < y { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func hit(at point: NSPoint) -> Hit? {
        guard bounds.contains(point), session.window.spine.covered?.contains(point) != true else { return nil }
        let side = point.x < (bounds.width - 1) / 2 ? 0 : 1
        let area = lane(side)
        guard area.contains(point), !ticks[side].isEmpty else { return nil }
        let y = point.y - area.minY, at = lowerBound(y, side: side)
        var best: Hit?, distance = CGFloat.greatestFiniteMagnitude
        for index in (at - 2)...(at + 1) where ticks[side].indices.contains(index) {
            let d = abs(CGFloat(ticks[side][index].centre) - y)
            if d < distance {
                distance = d
                best = Hit(side: side, index: index)
            }
        }
        return distance <= CGFloat(DifferenceMap.tickHeight) / 2 + Metrics.slack ? best : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        hit(at: convert(point, from: superview)) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        let dirty = bounds.intersection(dirtyRect)
        for side in 0..<2 {
            let start = lowerBound(dirty.minY - intervals[side].minY - Metrics.hoverHeight, side: side)
            for index in start..<ticks[side].count {
                let h = Hit(side: side, index: index)
                let rect = drawnRect(h)
                if rect.minY > dirty.maxY { break }
                guard rect.intersects(dirty) else { continue }
                CompareMarks.tint(ticks[side][index].mark).setFill()
                rect.fill()
            }
        }
    }

    /// Cursor exclusions are geometric, so the central resize lane keeps its cursor even in dense folders.
    var hitRects: [NSRect] {
        var out: [NSRect] = []
        for side in 0..<2 {
            let area = lane(side)
            for tick in ticks[side] {
                let half = CGFloat(DifferenceMap.tickHeight) / 2 + Metrics.slack
                let r = NSRect(x: area.minX, y: area.minY + CGFloat(tick.centre) - half,
                               width: area.width, height: 2 * half).intersection(area)
                if let last = out.last, last.minX == r.minX, last.width == r.width, last.maxY >= r.minY {
                    out[out.count - 1] = last.union(r)
                } else { out.append(r) }
            }
        }
        guard let card = session.window.spine.covered else { return out }
        return out.flatMap { $0.subtracting(card) }
    }

    override func resetCursorRects() {
        for rect in hitRects { addCursorRect(rect, cursor: .pointingHand) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) {
        let next = hit(at: convert(event.locationInWindow, from: nil))
        if next != pointed { pointed = next; needsDisplay = true }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { pointed = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard let hit = hit(at: convert(event.locationInWindow, from: nil)) else { return }
        pressed = (hit, ticks[hit.side][hit.index].first, event)
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let dx = event.locationInWindow.x - pressed.event.locationInWindow.x
        let dy = event.locationInWindow.y - pressed.event.locationInWindow.y
        if !dragging, hypot(dx, dy) > Metrics.dragDistance {
            dragging = true
            session.window.spine.handle?.mouseDown(with: pressed.event)
        }
        if dragging { session.window.spine.handle?.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if let pressed, !dragging {
            let dx = event.locationInWindow.x - pressed.event.locationInWindow.x
            let dy = event.locationInWindow.y - pressed.event.locationInWindow.y
            if hypot(dx, dy) > Metrics.dragDistance { mouseDragged(with: event) }
        }
        defer { pressed = nil; dragging = false }
        guard let pressed else { return }
        if dragging {
            session.window.spine.handle?.mouseUp(with: event)
        } else {
            session.jump(side: pressed.hit.side, name: pressed.item)
        }
    }

    func words(for hit: Hit) -> String {
        let tick = ticks[hit.side][hit.index]
        if tick.count > 1 { return "\(tick.count.formatted()) differences, from “\(tick.first.singleLine)” to “\(tick.last.singleLine)”" }
        let pane = session.window.panes[hit.side]
        let path = (pane.path as NSString).appendingPathComponent(tick.first)
        let detail = CompareMarks.entry(for: path, owner: session.window)?.detail ?? tick.mark.title
        return tick.first.singleLine + ": " + detail
    }
    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let hit = hit(at: point) else { return "" }
        return words(for: hit)
    }
    override func accessibilityLabel() -> String? {
        "Differences: \(session.maps[0].differences.count.formatted()) in the left pane, \(session.maps[1].differences.count.formatted()) in the right"
    }
}

/// QA enters through hitTest and the same mouse events as a person; it never calls jump directly.
enum DifferenceTicksQA {
    private static var remembered: [[DifferenceMap.Tick]]?

    static func run(_ step: [String: Any], window wc: BrowserWindowController,
                    done: @escaping (Bool, [String: Any]) -> Void) {
        wc.root.layoutSubtreeIfNeeded()
        wc.compare?.flushMap()
        let map = wc.spine.map as? DifferenceTicksView
        var ok = true
        var extra: [String: Any] = [:]
        if let on = step["on"] as? Bool { ok = (map != nil) == on }
        if step["unmarked"] as? Bool == true {
            // The rows ready just out of view too: they scroll in as they are.
            for case let list as ListView in wc.panes.map(\.fileView) {
                list.outline.enumerateAvailableRowViews { rv, _ in
                    guard rv.numberOfColumns > 0, let cell = rv.view(atColumn: 0) as? NameCellView else { return }
                    ok = ok && cell.compare.isHidden
                }
            }
        }
        guard let map, let session = wc.compare else { done(ok && step["on"] as? Bool == false, extra); return }
        let action = step["action"] as? String ?? "check"
        if let counts = step["counts"] as? [Int] { ok = ok && session.maps.map { $0.differences.count } == counts }
        if let wanted = step["marks"] as? [String: [String: String]] {
            for (sideText, marks) in wanted {
                guard let side = Int(sideText), session.maps.indices.contains(side) else { ok = false; continue }
                for (name, mark) in marks {
                    ok = ok && CompareQA.markName(session.maps[side].items.first { $0.name == name }?.mark) == mark
                }
            }
        }
        if let positions = step["positions"] as? [String: [String: Double]] {
            for (sideText, positions) in positions {
                guard let side = Int(sideText), map.ticks.indices.contains(side) else { ok = false; continue }
                for (name, fraction) in positions {
                    guard let index = map.ticks[side].firstIndex(where: { $0.first == name }) else { ok = false; continue }
                    let rect = map.drawnRect(.init(side: side, index: index))
                    let expected = map.intervals[side].minY + CGFloat(fraction) * map.intervals[side].height
                    ok = ok && abs(rect.midY - expected) <= 1.5
                }
            }
        }
        for side in 0..<2 {
            for index in map.ticks[side].indices {
                let rect = map.drawnRect(.init(side: side, index: index))
                ok = ok && rect.minY >= map.intervals[side].minY && rect.maxY <= map.intervals[side].maxY
                ok = ok && (side == 0 ? rect.maxX <= 13 : rect.minX >= 18)
                let expectedWidth = map.ticks[side][index].mark == .older ? CGFloat(3) : CGFloat(6)
                ok = ok && rect.width == expectedWidth
            }
        }
        if let selected = step["selected"] as? [String: [String]] {
            for (text, names) in selected {
                guard let side = Int(text), wc.panes.indices.contains(side) else { ok = false; continue }
                ok = ok && Set(wc.panes[side].selectedItems.map(\.name)) == Set(names)
            }
        }
        if let visible = step["visible"] as? [String: [String]] {
            for (text, names) in visible {
                guard let side = Int(text), wc.panes.indices.contains(side) else { ok = false; continue }
                for name in names { ok = ok && isVisible(name, pane: wc.panes[side]) }
            }
        }
        if let hidden = step["offscreen"] as? [String: [String]] {
            for (text, names) in hidden {
                guard let side = Int(text), wc.panes.indices.contains(side) else { ok = false; continue }
                for name in names { ok = ok && !isVisible(name, pane: wc.panes[side]) }
            }
        }
        if action == "coalesce" {
            let builds = session.mapBuilds
            for _ in 0..<4 { session.invalidate(rows: true) }
            DispatchQueue.main.async {
                session.flushMap()
                done(ok && session.mapBuilds == builds + 1, ["buildsAdded": session.mapBuilds - builds])
            }
            return
        }
        if action == "remember" { remembered = map.ticks }
        if action == "changed" { ok = ok && remembered != nil && remembered != map.ticks }
        if action == "unchanged" { ok = ok && remembered == map.ticks }
        if let words = step["mergedWords"] as? String {
            let side = step["side"] as? Int ?? 0
            if let index = map.ticks[side].firstIndex(where: { $0.count > 1 }) {
                let rect = map.drawnRect(.init(side: side, index: index))
                let wordsShown = map.view(map, stringForToolTip: 0, point: NSPoint(x: rect.midX, y: rect.midY), userData: nil)
                extra["tooltip"] = wordsShown
                ok = ok && wordsShown.contains(words)
            } else { ok = false }
        }
        if let words = step["words"] as? String {
            let side = step["side"] as? Int ?? 0
            if let index = map.ticks[side].firstIndex(where: { $0.first == step["name"] as? String }) {
                ok = ok && map.words(for: .init(side: side, index: index)).contains(words)
            } else { ok = false }
        }
        if action == "offTick" {
            let pt = NSPoint(x: (map.bounds.width - 1) / 2 + 1, y: map.intervals[0].midY)
            ok = ok && wc.root.hitTest(map.convert(pt, to: wc.root.superview)) === wc.spine.handle
        }
        if action == "click" || action == "drag" || action == "doubleClick" || action == "hover" {
            let side = step["side"] as? Int ?? 0
            let name = step["name"] as? String
            guard let index = (step["index"] as? Int).flatMap({ map.ticks[side].indices.contains($0) ? $0 : nil })
                    ?? map.ticks[side].firstIndex(where: { name == nil || $0.first == name }) else {
                done(false, ["error": "no drawn tick for requested item"]); return
            }
            let tick = map.ticks[side][index]
            if step["halfHidden"] as? Bool == true {
                // Its row half under the column headings: the jump must bring it out whole.
                guard let row = fileRect(tick.first, pane: wc.panes[side]), let scroll = scrollView(wc.panes[side]) else {
                    done(false, ["error": "no row to half hide"]); return
                }
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: row.midY - clip.contentInsets.top))
                scroll.reflectScrolledClipView(clip)
                ok = ok && !isVisible(tick.first, pane: wc.panes[side])
            }
            let rect = map.drawnRect(.init(side: side, index: index))
            let point = NSPoint(x: rect.midX, y: rect.midY)
            guard let target = wc.root.hitTest(map.convert(point, to: wc.root.superview)), target === map,
                  let window = wc.window else { done(false, ["error": "drawn tick is covered or misses hitTest"]); return }
            let location = map.convert(point, to: nil)
            func event(_ type: NSEvent.EventType, at p: NSPoint, clicks: Int = 1) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
            }
            let other = wc.panes[1 - side]
            let otherSelected = other.selectedItems.map(\.path)
            let otherScroll = scrollView(other)?.contentView.bounds.origin
            let before = wc.paneSplit, builds = session.mapBuilds
            if action == "hover" {
                if let moved = event(.mouseMoved, at: location) {
                    map.mouseMoved(with: moved)
                    ok = ok && map.drawnRect(.init(side: side, index: index)).height == min(5, map.intervals[side].height)
                    map.mouseExited(with: moved)
                } else { ok = false }
                done(ok, ["hoverHeight": 5]); return
            }
            guard let down = event(.leftMouseDown, at: location, clicks: action == "doubleClick" ? 2 : 1) else { done(false, extra); return }
            target.mouseDown(with: down)
            var end = location
            if action == "drag" {
                end.x += 80
                guard let dragged = event(.leftMouseDragged, at: end) else { done(false, extra); return }
                target.mouseDragged(with: dragged)
            }
            if let up = event(.leftMouseUp, at: end) { target.mouseUp(with: up) } else { ok = false }
            wc.root.layoutSubtreeIfNeeded()
            session.flushMap()
            if action == "drag" { ok = ok && wc.paneSplit != before && session.mapBuilds == builds }
            if action == "doubleClick" { ok = ok && wc.paneSplit == before }
            if action == "click" {
                let pane = wc.panes[side]
                ok = ok && wc.activePaneIndex == side && pane.selectedItems.map(\.name) == [tick.first]
                ok = ok && window.firstResponder === pane.fileView.focusTarget
                ok = ok && isVisible(tick.first, pane: pane)
                if let twin = session.result.twin(of: tick.first, side: side) {
                    if session.maps[1 - side].row(of: twin) != nil {
                        ok = ok && other.selectedItems.map(\.name) == [twin] && isVisible(twin, pane: other)
                    } else {
                        ok = ok && other.selectedItems.map(\.path) == otherSelected
                            && scrollView(other)?.contentView.bounds.origin == otherScroll
                    }
                } else { ok = ok && other.selectedItems.map(\.path) == otherSelected }
                extra["jumped"] = tick.first
            }
        }
        if action == "scrollBar" {
            // The left pane's scroll bar and the left ticks lie side by side.
            if let scroll = scrollView(wc.panes[0]), let bar = scroll.verticalScroller {
                let edge = map.convert(NSPoint(x: bar.bounds.maxX, y: 0), from: bar).x
                extra["scrollBarEdge"] = edge
                extra["scrollerStyle"] = scroll.scrollerStyle == .legacy ? "legacy" : "overlay"
                ok = ok && edge <= 7.5
            } else { ok = false }
        }
        if action == "scroll" {
            let builds = session.mapBuilds
            let p = wc.activePane
            if let scroll = scrollView(p) {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            session.flushMap()
            ok = ok && session.mapBuilds == builds
        }
        if action == "measure" {
            let start = Profile.now
            for p in wc.panes { p.folderModel.load(sync: true) }
            session.flushMap()
            extra["reload_ms"] = (Profile.now - start) * 1000
            let compared = Profile.now
            session.refresh()
            extra["compare_ms"] = (Profile.now - compared) * 1000
            session.flushMap()
            extra["map_ms"] = session.mapMilliseconds
            if let budget = step["mapBudgetMs"] as? Double { ok = ok && session.mapMilliseconds <= budget }
        }
        extra["differences"] = session.maps.map { $0.differences.count }
        extra["drawnTicks"] = map.ticks.map(\.count)
        extra["builds"] = session.mapBuilds
        extra["map_ms"] = session.mapMilliseconds
        done(ok, extra)
    }

    private static func scrollView(_ pane: PaneController) -> NSScrollView? {
        if let view = pane.fileView as? ListView { return view.scroll }
        if let view = pane.fileView as? ColumnsView { return view.qaTables.first?.enclosingScrollView }
        if let view = pane.fileView as? ThumbnailsView { return view.scroll }
        return (pane.fileView as? SizeView)?.scroll
    }

    /// The whole row or tile in view, clear of the column headings.
    private static func isVisible(_ name: String, pane: PaneController) -> Bool {
        guard let rect = fileRect(name, pane: pane), let clip = scrollView(pane)?.contentView else { return false }
        let top = clip.bounds.minY + clip.contentInsets.top, bottom = clip.bounds.maxY - clip.contentInsets.bottom
        return rect.minY >= top - 0.5 && rect.maxY <= bottom + 0.5
    }

    private static func fileRect(_ name: String, pane: PaneController) -> NSRect? {
        if let view = pane.fileView as? ListView {
            for row in 0..<view.outline.numberOfRows {
                if let node = view.outline.item(atRow: row) as? ListNode, node.item.name == name { return view.outline.rect(ofRow: row) }
            }
            return nil
        }
        if let view = pane.fileView as? ColumnsView, let table = view.qaTables.first,
           let row = pane.folderModel.visible.firstIndex(where: { $0.name == name }) {
            return table.rect(ofRow: row)
        }
        if let view = pane.fileView as? ThumbnailsView,
           let row = pane.folderModel.visible.firstIndex(where: { $0.name == name }) {
            return view.grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame
        }
        if let view = pane.fileView as? SizeView, let row = view.rowNames.firstIndex(of: name) { return view.table.rect(ofRow: row) }
        return nil
    }
}
