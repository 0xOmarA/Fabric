public import AppKit

/// The C67 channel details card and the §3.13.3 profile section.
nonisolated package enum DetailsSectionMetrics {
    /// The rounded surface around a channel's detail rows.
    package static let radius: CGFloat = 9
    /// The rule at each edge or between two rows.
    package static let rule: CGFloat = 1
    /// The line reserved for the caption.
    package static let captionLine: CGFloat = 22
    /// The profile section's space above the caption.
    package static let sectionPadding: CGFloat = 16
}

/// A bordered conversation card or a ruled section of the profile pane.
open class DetailsSection: NSView {
    /// Whether the rows have their own surface or sit directly in the profile pane.
    nonisolated package enum Style: Equatable {
        /// A rounded and bordered card, with rules between rows.
        case card
        /// A profile section with a full-width top rule and an inset caption.
        case section(inset: CGFloat)
    }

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

    /// The card or section anatomy.
    package let style: Style
    /// The caption over the rows.
    private let caption: NSTextField?
    /// The rows in their reading order.
    private var rows: [Row]
    /// The surface under the rows.
    private let surface = NSView()
    /// The rule between adjacent rows or at the top of a profile section.
    private var rules: [CALayer] = []
    /// The host's inside edge component.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor?) -> Void

    /// Installs the card once with the native row views and optional caption.
    package init(
        style: Style, caption: NSTextField?, rows: [Row], edgeLayer: CALayer,
        placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    ) {
        self.style = style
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
        let count = style == .card ? max(rows.count - 1, 0) : 1
        if rules.count > count {
            rules[count...].forEach { $0.removeFromSuperlayer() }
            rules.removeLast(rules.count - count)
        }
        let host = style == .card ? surface.layer : layer
        for _ in rules.count..<count {
            let rule = CALayer()
            host?.addSublayer(rule)
            rules.append(rule)
        }
    }

    /// The caption and body flow down from the top.
    override public var isFlipped: Bool { true }

    /// The caption takes its own line and, in a section, space above it.
    private var captionHeight: CGFloat {
        switch style {
        case .card: caption == nil ? 0 : DetailsSectionMetrics.captionLine
        case .section:
            caption == nil ? foot : DetailsSectionMetrics.sectionPadding + DetailsSectionMetrics.captionLine
        }
    }

    /// The space below a section's last row.
    private var foot: CGFloat {
        style == .card ? 0 : DetailsSectionMetrics.sectionPadding / 2
    }

    /// The first row starts just inside the card's drawn edge.
    private var topEdge: CGFloat {
        style == .card ? DetailsSectionMetrics.rule : 0
    }

    /// The complete height of the caption, rows and other reserved space.
    package func height(forWidth width: CGFloat) -> CGFloat {
        captionHeight + topEdge + rows.reduce(0) { $0 + $1.height(width) } + foot
    }

    /// Places the caption, fill and rules in the active appearance.
    package func layoutSection(fill: NSColor, rule: NSColor, captionInk: NSColor) {
        let width = bounds.width
        if let caption {
            caption.sizeToFit()
            let height = caption.frame.height
            switch style {
            case .card:
                caption.frame = CGRect(x: 0, y: 0, width: width, height: height)
            case .section(let inset):
                let top = DetailsSectionMetrics.sectionPadding + ((DetailsSectionMetrics.captionLine - height) / 2).rounded()
                caption.frame = CGRect(x: inset, y: top, width: max(width - 2 * inset, 0), height: height)
            }
            caption.textColor = captionInk
        }
        surface.frame = CGRect(x: 0, y: captionHeight, width: width, height: max(bounds.height - captionHeight - foot, 0))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bordered = style == .card
        let bottom = surface.bounds.height
        var y = topEdge
        for (index, row) in rows.enumerated() {
            let height = row.height(width)
            row.view.frame = CGRect(x: 0, y: bottom - y - height, width: width, height: height)
            y += height
            if bordered, rules.indices.contains(index) {
                rules[index].frame = CGRect(x: 0, y: bottom - y, width: width, height: DetailsSectionMetrics.rule)
            }
        }
        if !bordered {
            rules.first?.frame = CGRect(x: 0, y: 0, width: width, height: DetailsSectionMetrics.rule)
        }
        for line in rules {
            line.backgroundColor = rule.cgColor
        }
        surface.layer?.backgroundColor = bordered ? fill.cgColor : nil
        placeEdge(surface.bounds, DetailsSectionMetrics.radius, DetailsSectionMetrics.rule, bordered ? rule.cgColor : nil)
        CATransaction.commit()
    }
}
