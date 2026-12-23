import AppKit

/// A copy's bar (SPEC 5.7, roadmap item 25). It glides from one report to the next, and never past the last one: what
/// it shows has been copied. A bar that stops (paused, failed, cancelled) stands still at once. `vertical`: from the top
/// down, for the line between the panes (SPEC 3, The Spine).
final class ProgressBar: NSView {
    /// The longest a glide takes, however far apart 2 reports are: the bar stays close to the truth.
    static let longestGlide: TimeInterval = 0.5

    var color: NSColor { didSet { recolour() } }
    /// False: an empty track (a failed or cancelled copy).
    var isFilled = true { didSet { withoutActions { fill.isHidden = !isFilled } } }
    /// The last report, 0 to 1.
    private(set) var fraction: Double = 0

    private let vertical: Bool
    private let fill = CALayer()
    private var lastReport: TimeInterval?
    /// The glide under way: Core Animation's own copy lags until its first frame is on screen, so a 2nd report in the
    /// same moment works from these numbers.
    private var run: (from: CGFloat, to: CGFloat, start: TimeInterval, time: TimeInterval)?
    private var placedSize = NSSize.zero
    private static let glide = "glide"

    init(_ color: NSColor, vertical: Bool = false) {
        self.color = color
        self.vertical = vertical
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // It grows from its left edge, or its top.
        fill.anchorPoint = vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0, y: 0.5)
        if !vertical {
            layer?.cornerRadius = Theme.radius(.small)
            fill.cornerRadius = Theme.radius(.small)
        }
        layer?.addSublayer(fill)
        // The row's words say how far the copy is.
        setAccessibilityElement(false)
        recolour()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A report from the copy. `gliding` false: the bar goes there at once and stands still.
    func report(_ value: Double, gliding: Bool = true) {
        let shown = lengthNow
        let next = min(1, max(0, value))
        let now = ProcessInfo.processInfo.systemUptime
        let since = lastReport.map { now - $0 } ?? 0
        lastReport = gliding ? now : nil
        // The same number again: a glide under way goes on.
        if gliding, next == fraction { return }
        fraction = next
        let least = Theme.duration(.feedback)
        guard gliding, least > 0, room > 0, length(next) > shown else { return place() }
        // As long as the reports are apart, so the bar moves evenly instead of in steps.
        let time = min(Self.longestGlide, max(least, since))
        place()
        let a = CABasicAnimation(keyPath: vertical ? "bounds.size.height" : "bounds.size.width")
        a.fromValue = shown
        a.toValue = length(next)
        a.duration = time
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        fill.add(a, forKey: Self.glide)
        run = (shown, length(next), now, time)
    }

    /// Empty again, for another copy.
    func restart() {
        fraction = 0
        lastReport = nil
        place()
    }

    private var room: CGFloat { vertical ? bounds.height : bounds.width }
    private func length(of r: CGRect) -> CGFloat { vertical ? r.height : r.width }

    /// A sliver shows from the start, so a copy that has just begun has a bar.
    private func length(_ f: Double) -> CGFloat { room > 0 ? max(8, room * CGFloat(f)) : 0 }

    /// Where the glide is now, by the clock.
    private var lengthNow: CGFloat {
        guard let run, isGliding else { return length(of: fill.bounds) }
        let done = min(1, max(0, (ProcessInfo.processInfo.systemUptime - run.start) / run.time))
        return run.from + (run.to - run.from) * CGFloat(done)
    }

    /// QA: the length on screen now, in the middle of a glide too.
    private var shownLength: CGFloat {
        guard fill.animation(forKey: Self.glide) != nil, let p = fill.presentation() else { return length(of: fill.bounds) }
        return length(of: p.bounds)
    }

    /// QA: the share of the bar that shows filled now.
    var shownFraction: Double { room > 0 ? Double(shownLength / room) : 0 }
    var isGliding: Bool { fill.animation(forKey: Self.glide) != nil }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// The fill at the last report, standing still.
    private func place() {
        placedSize = bounds.size
        fill.removeAnimation(forKey: Self.glide)
        run = nil
        withoutActions {
            let long = length(fraction)
            fill.bounds = CGRect(x: 0, y: 0, width: vertical ? bounds.width : long, height: vertical ? long : bounds.height)
            fill.position = vertical ? CGPoint(x: bounds.midX, y: bounds.maxY) : CGPoint(x: 0, y: bounds.midY)
        }
    }

    override func layout() {
        super.layout()
        if bounds.size != placedSize { place() }
    }

    /// Layer colours are fixed CGColors: resolved in this view's appearance, again on a theme or accent switch.
    func recolour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            withoutActions {
                layer?.backgroundColor = (vertical ? Theme.line2 : Theme.line).cgColor
                fill.backgroundColor = color.cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolour()
    }
}
