package import AppKit

/// A one-line label that truncates in its assigned frame while the row supplies its VoiceOver text.
package final class RowLabel: NSTextField {
    /// Whether clicks pass through the label to the view below it (the list header's space name over its button).
    package var passesClicks = false

    /// The label, unless clicks pass through it.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        passesClicks ? nil : super.hitTest(point)
    }

    /// An empty label.
    package init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        maximumNumberOfLines = 1
        cell?.truncatesLastVisibleLine = true
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Labels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Fits a room name by keeping a useful ending in whole words and adding leading context.
nonisolated package enum SidebarNameFit {
    /// Returns a shortened title, or nil if the native label should fit it.
    package static func shortened(_ title: String, fits: (String) -> Bool) -> String? {
        let words = title.split(whereSeparator: \.isWhitespace)
        guard words.count > 1 else { return nil }
        var start = words.count
        var tail = ""
        for index in (1..<words.count).reversed() {
            let candidate = words[index...].joined(separator: " ")
            guard fits("… " + candidate) else { break }
            start = index
            tail = candidate
        }
        guard start < words.count else { return nil }
        if tail.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) {
            var low = 1
            var high = title.count - 1
            var prefix: String?
            while low <= high {
                let count = (low + high) / 2
                let candidate = title.prefix(count).trimmingCharacters(in: .whitespaces) + "…"
                if fits(candidate) {
                    prefix = candidate
                    low = count + 1
                } else {
                    high = count - 1
                }
            }
            return prefix
        }
        var fitted = "… " + tail
        for end in 1..<start {
            let candidate = words.prefix(end).joined(separator: " ") + " … " + tail
            guard fits(candidate) else { break }
            fitted = candidate
        }
        return fitted
    }
}

/// Slack's section caret: a filled triangle 7 pt wide and 4.5 pt deep pointing down, or the same pointing toward the
/// name for a collapsed section (right, or left in a right-to-left language), centred in a 10 pt square, in the section
/// name's colour.
package final class SectionCaretView: NSView {
    /// The square the caret is centred in.
    nonisolated package static let side: CGFloat = 10
    /// Whether the caret points toward the name (a collapsed section); a new direction turns the caret at once, ending a
    /// turn under way, and the same direction again leaves a turn under way to go on.
    package var pointsAhead = false {
        didSet {
            guard pointsAhead != oldValue else {
                return
            }
            turning?.cancel()
            turning = nil
            turn = pointsAhead ? 1 : 0
        }
    }
    /// How far the caret has turned from pointing down (0) to pointing toward the name (1); a gallery sets it to draw
    /// a moment of the turn.
    package var turn: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    /// How the turn waits between its steps, on its owner's clock (the sidebar's, or a test's manual one); with none
    /// given the caret swaps at once.
    package var pause: (@MainActor (Duration) async throws -> Void)?
    /// The turn under way, if any.
    private var turning: Task<Void, Never>?

    /// Whether the caret is turning now (tests read it back).
    package var isTurning: Bool {
        turning != nil
    }

    /// How many steps a turn of `duration` seconds takes: one a display frame, at 60 a second.
    nonisolated package static func steps(for duration: TimeInterval) -> Int {
        max(1, Int((duration * 60).rounded(.up)))
    }

    /// Points the caret toward the name or down, turning through 90° over `duration` seconds (DESIGN §2.10's 150 ms
    /// for a person's fold, B-24), easing out, one step a display frame; zero, as Reduce Motion asks, swaps it at once.
    /// The turn starts where the caret is, or at `start` when its owner read the caret before giving it the new
    /// direction (the sidebar header restyles before it asks for the turn); a caret already pointing the new way does not
    /// turn. `ended` runs when the caret points its new way.
    package func point(
        ahead: Bool, turningFor duration: TimeInterval, from start: CGFloat? = nil, ended: @escaping @MainActor () -> Void = {}
    ) {
        let target: CGFloat = ahead ? 1 : 0
        let from = start ?? turn
        turning?.cancel()
        turning = nil
        pointsAhead = ahead
        turn = target
        guard duration > 0, from != target, let pause else {
            ended()
            return
        }
        turn = from
        let steps = Self.steps(for: duration)
        let step = Duration.seconds(duration / Double(steps))
        turning = ComponentTask.start { [weak self] in
            for index in 1...steps {
                do {
                    try await pause(step)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else {
                    return
                }
                let progress = Double(index) / Double(steps)
                self.turn = from + (target - from) * CGFloat(1 - (1 - progress) * (1 - progress))
            }
            self?.turning = nil
            ended()
        }
    }
    /// The direction changed: a collapsed caret points the other way.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }
    /// The caret's colour, the section name's; nothing is drawn before the header gives it.
    package var colour: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A caret pointing down.
    package init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks reach the header.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The triangle.
    package override func draw(_ dirtyRect: NSRect) {
        guard let colour else {
            return
        }
        let mid = NSPoint(x: bounds.midX, y: bounds.midY)
        let half: CGFloat = 3.5
        let depth: CGFloat = 4.5
        // The caret pointing down (y grows downward here), turned by `turn` of a quarter toward the name: to the right
        // in a left-to-right layout, to the left in a right-to-left one.
        let ahead: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? 1 : -1
        let angle = ahead * min(max(turn, 0), 1) * .pi / 2
        let sine = sin(angle)
        let cosine = cos(angle)
        let shape: [NSPoint] = [NSPoint(x: -half, y: -depth / 2), NSPoint(x: half, y: -depth / 2), NSPoint(x: 0, y: depth / 2)]
        var corners: [NSPoint] = []
        for point in shape {
            corners.append(NSPoint(x: mid.x + point.x * cosine - point.y * sine, y: mid.y + point.x * sine + point.y * cosine))
        }
        let path = NSBezierPath()
        path.move(to: corners[0])
        path.line(to: corners[1])
        path.line(to: corners[2])
        path.close()
        colour.setFill()
        path.fill()
    }
}

/// A view that is one colour, drawn by its layer.
@MainActor
package final class SidebarDropLayerView: NSView {
    /// The insertion rule's thickness between rows.
    private nonisolated static let ruleThickness: CGFloat = 2

    /// The rule fits the row's horizontal inset and centres over the drop boundary.
    nonisolated package static func insertionFrame(in section: CGRect, at y: CGFloat, inset: CGFloat) -> CGRect {
        CGRect(x: section.minX + inset, y: y - ruleThickness / 2, width: max(section.width - 2 * inset, 0), height: ruleThickness)
    }

    /// The colour.
    package var fill: NSColor = .clear {
        didSet {
            layer?.backgroundColor = fill.cgColor
        }
    }

    /// A layer-backed view.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Never takes the pointer: the rows under it stay the drop's and the click's.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Not an element for VoiceOver: the drop look is decoration.
    package override func isAccessibilityElement() -> Bool {
        false
    }
}
