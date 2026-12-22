import AppKit
import FileeCore

/// QA for roadmap item 25: a copy's bar and the panel around it, sampled on screen every 10 ms.
enum ProgressQA {
    private struct Sample {
        let shown: Double, reported: Double, height: CGFloat, sliding: Bool
    }

    /// Runs a made-up copy through the panel: it opens, glides, pauses, ends, holds and closes; then a failed one, and a
    /// panel that turns round half way.
    static func run(_ panel: TransferPanel, motion: Bool, _ done: @escaping (_ problems: [String], _ seen: [String: Any]) -> Void) {
        var problems: [String] = []
        var seen: [String: Any] = [:]
        func check(_ ok: Bool, _ what: String) { if !ok { problems.append(what) } }
        func progress(_ f: Double) -> OperationProgress {
            OperationProgress(title: "Copying", currentName: "Hero loop.mp4", itemsDone: 0, itemsTotal: 1,
                              bytesDone: Int64(f * 1_000_000_000), bytesTotal: 1_000_000_000)
        }
        func row(_ key: NSObject) -> TransferPanel.Row? { panel.rows[ObjectIdentifier(key)] }
        /// Looks every 10 ms for `time` seconds.
        func watch(_ key: NSObject, _ time: TimeInterval, _ then: @escaping ([Sample]) -> Void) {
            var out: [Sample] = []
            let end = ProcessInfo.processInfo.systemUptime + time
            func look() {
                let bar = row(key)?.bar
                out.append(Sample(shown: bar?.shownFraction ?? -1, reported: bar?.fraction ?? -1, height: panel.height, sliding: panel.isSliding))
                if ProcessInfo.processInfo.systemUptime >= end { return then(out) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: look)
            }
            look()
        }
        /// Values strictly between 2 ends, each counted once.
        func between(_ values: [Double], _ a: Double, _ b: Double) -> Int {
            Set(values.filter { $0 > min(a, b) + 0.002 && $0 < max(a, b) - 0.002 }.map { ($0 * 1000).rounded() }).count
        }
        let full = 1 + TransferPanel.rowHeight
        /// The panel slides in steps. A slow Mac (GitHub's) draws fewer, so there are fewer to see: then nearly every look
        /// while it slides finds it somewhere new, and at least 1 does.
        func slides(_ s: [Sample]) -> Bool {
            let steps = between(s.map { Double($0.height) }, 0, Double(full))
            guard motion else { return steps == 0 && !s.contains(where: \.sliding) }
            return steps >= min(3, max(1, s.filter(\.sliding).count - 2))
        }
        func rising(_ v: [Double]) -> Bool { zip(v, v.dropFirst()).allSatisfy { $0 <= $1 + 0.001 } }

        let key = NSObject(), failed = NSObject(), next = NSObject()

        func open() {
            check(panel.targetHeight == 0, "the panel wasn't empty")
            panel.update(key, progress(0.1), place: "Videos") {}
            watch(key, 0.4) { s in
                let h = s.map { Double($0.height) }
                seen["opening"] = between(h, 0, Double(full))
                seen["openingLooks"] = s.filter(\.sliding).count
                check(h.last == Double(full), "the panel isn't open")
                check(rising(h), "the panel goes back while it opens")
                check(slides(s), "the panel's opening")
                glide()
            }
        }
        func glide() {
            panel.update(key, progress(0.4), place: "Videos") {}
            // The glide starts with the next frame: before it, the layer's copy on screen can't be read.
            CATransaction.flush()
            watch(key, 0.7) { s in
                let v = s.map(\.shown)
                seen["glide"] = between(v, 0.1, 0.4)
                seen["glideStart"] = v.prefix(6).map { ($0 * 1000).rounded() / 1000 }
                seen["glideDrop"] = zip(v, v.dropFirst()).map { $0 - $1 }.max() ?? 0
                check(s.allSatisfy { $0.shown <= $0.reported + 0.001 }, "the bar runs ahead of the copy")
                check(rising(v), "the bar goes back")
                check(abs((v.last ?? 0) - 0.4) < 0.01, "the bar ends at \(v.last ?? 0), not 0.4")
                check(motion ? between(v, 0.1, 0.4) >= 5 : between(v, 0.1, 0.4) == 0, "the bar's steps")
                pause()
            }
        }
        func pause() {
            panel.update(key, progress(0.8), place: "Videos") {}
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                panel.hold(key, title: "Paused", detail: "", fraction: 0.8) {}
                check(row(key)?.bar.isGliding == false, "a paused bar still moves")
                watch(key, 0.2) { s in
                    check(s.allSatisfy { abs($0.shown - 0.8) < 0.01 }, "a paused bar isn't still at 0.8")
                    panel.release(key)
                    panel.update(key, progress(0.9), place: "Videos") {}
                    end()
                }
            }
        }
        func end() {
            panel.finish(key, .done, text: "✅ Copied 1 item to Videos")
            watch(key, 1.5) { s in
                // Done holds: the whole bar, the whole panel.
                check(abs((s.last?.shown ?? 0) - 1) < 0.01, "a finished bar isn't full")
                check(s.allSatisfy { $0.height == full }, "the panel doesn't hold while it says Done")
                watch(key, 1.2) { s in
                    let h = s.map { Double($0.height) }
                    seen["closing"] = between(h, 0, Double(full))
                    seen["closingLooks"] = s.filter(\.sliding).count
                    check(h.last == 0 && panel.isHidden && !panel.isSliding, "the panel isn't closed")
                    check(rising(h.reversed()), "the panel comes back while it closes")
                    check(slides(s), "the panel's closing")
                    fail()
                }
            }
        }
        func fail() {
            panel.update(failed, progress(0.2), place: "Videos") {}
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                panel.update(failed, progress(0.7), place: "Videos") {}
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    panel.finish(failed, .failed, text: "Copy failed", reason: "The disk was ejected", sticky: true)
                    check(row(failed)?.bar.isGliding == false && row(failed)?.bar.isFilled == false, "a failed bar isn't empty at once")
                    turnRound()
                }
            }
        }
        func turnRound() {
            row(failed)?.onDismiss?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                let before = panel.height
                panel.update(next, progress(0.5), place: "Videos") {}
                seen["turnedAt"] = Double(before)
                watch(next, 0.4) { s in
                    let h = s.map { Double($0.height) }
                    // The timer may be late on a busy Mac: the panel is then closed already, and opens from 0.
                    check((h.first ?? 0) >= Double(before) - 1 || !motion, "the panel jumps when it turns round")
                    check(rising(h) && h.last == Double(full), "the panel doesn't open again")
                    panel.finish(next, .cancelled, text: "Cancelled", sticky: true)
                    row(next)?.onDismiss?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        check(panel.isHidden && panel.rows.isEmpty, "the panel stays")
                        done(problems, seen)
                    }
                }
            }
        }
        open()
    }
}
