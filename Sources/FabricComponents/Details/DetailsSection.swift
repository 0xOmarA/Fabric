public import AppKit

/// The bordered details card shared by conversations and profiles.
nonisolated package enum DetailsSectionMetrics {
    /// The rounded surface around a channel's detail rows.
    package static let radius: CGFloat = 12
    /// The rule at each edge or between two rows.
    package static let rule: CGFloat = 1
    /// The line reserved for the caption.
    package static let captionLine: CGFloat = 22
}

/// A bordered card containing details rows with an optional caption.
open class DetailsSection: NSView {
    /// A native row and its height at the available width.
    package struct Row {
        /// The rendered row.
        package let view: NSView
        /// Measures this row at the available width.
        package let height: (CGFloat) -> CGFloat

        /// Pairs the row with its own fitting policy.
        package init(_ view: NSView, height: @escaping (CGFloat) -> CGFloat) {
            self.view = view
            self.height = height
        }
    }

    /// The caption over the rows.
    private let caption: NSTextField?
    /// The rows in their reading order.
    private var rows: [Row]
    /// The surface under the rows.
    private let surface = NSView()
    /// The rules between adjacent rows.
    private var rules: [CALayer] = []
    /// The host's inside edge component.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    /// Whether the rows sit in the bordered card; unframed rows lie on the host's surface, as a profile section's do.
    package var framed = true {
        didSet { needsLayout = true }
    }

    /// Installs the card once with the native row views and optional caption.
    package init(
        caption: NSTextField?, rows: [Row], edgeLayer: CALayer,
        placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    ) {
        self.caption = caption
        self.rows = rows
        self.placeEdge = placeEdge
        super.init(frame: .zero)
        wantsLayer = true
        surface.wantsLayer = true
        surface.layer?.cornerRadius = DetailsSectionMetrics.radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.addSublayer(edgeLayer)
        if let caption {
            addSubview(caption)
        }
        addSubview(surface)
        for row in rows {
            surface.addSubview(row.view)
        }
        fitRules()
        setAccessibilityElement(false)
    }

    /// Sections are supplied with their rows in code.
    public required init?(coder: NSCoder) { nil }

    /// Inserts and removes rows without detaching retained controls from the window's focus chain.
    package func replaceRows(_ next: [Row]) {
        let mounted = Set(rows.map { ObjectIdentifier($0.view) })
        let kept = Set(next.map { ObjectIdentifier($0.view) })
        for row in rows where !kept.contains(ObjectIdentifier(row.view)) {
            row.view.removeFromSuperview()
        }
        var following: NSView?
        for row in next.reversed() {
            if !mounted.contains(ObjectIdentifier(row.view)) {
                surface.addSubview(row.view, positioned: .below, relativeTo: following)
            }
            following = row.view
        }
        rows = next
        fitRules()
        needsLayout = true
    }

    /// Keeps one rule per boundary between rows.
    private func fitRules() {
        let count = max(rows.count - 1, 0)
        if rules.count > count {
            rules[count...].forEach { $0.removeFromSuperlayer() }
            rules.removeLast(rules.count - count)
        }
        for _ in rules.count..<count {
            let rule = CALayer()
            surface.layer?.addSublayer(rule)
            rules.append(rule)
        }
    }

    /// The caption and body flow down from the top.
    override public var isFlipped: Bool { true }

    /// The caption takes its own line above the card.
    private var captionHeight: CGFloat {
        caption == nil ? 0 : DetailsSectionMetrics.captionLine
    }

    /// The complete height of the caption, rows and other reserved space.
    package func height(forWidth width: CGFloat) -> CGFloat {
        captionHeight + DetailsSectionMetrics.rule + rows.reduce(0) { $0 + $1.height(width) }
    }

    /// Places the caption, fill and rules in the active appearance.
    package func layoutSection(fill: NSColor, rule: NSColor, captionInk: NSColor) {
        let width = bounds.width
        if let caption {
            caption.sizeToFit()
            // An unframed section's caption lines up with its rows' words, centred on its line.
            let x = framed ? 0 : DetailsRowMetrics.rowInset
            let y = framed ? 0 : max((DetailsSectionMetrics.captionLine - caption.frame.height) / 2, 0)
            caption.frame = CGRect(x: x, y: y, width: width - x, height: caption.frame.height)
            caption.textColor = captionInk
        }
        surface.frame = CGRect(x: 0, y: captionHeight, width: width, height: max(bounds.height - captionHeight, 0))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bottom = surface.bounds.height
        var y = DetailsSectionMetrics.rule
        for (index, row) in rows.enumerated() {
            let height = row.height(width)
            row.view.frame = CGRect(x: 0, y: bottom - y - height, width: width, height: height)
            y += height
            if rules.indices.contains(index) {
                rules[index].frame = CGRect(x: 0, y: bottom - y, width: width, height: DetailsSectionMetrics.rule)
            }
        }
        for line in rules {
            line.backgroundColor = rule.cgColor
            line.isHidden = !framed
        }
        surface.layer?.backgroundColor = framed ? fill.cgColor : nil
        placeEdge(surface.bounds, DetailsSectionMetrics.radius, framed ? DetailsSectionMetrics.rule : 0, framed ? rule.cgColor : nil)
        CATransaction.commit()
    }
}
