public import AppKit

/// A C67 card fits AppKit rows on a continuous, edged surface.
open class AppKitContentCardView: AppKitFormSurface {
    /// Rows with a two-line byline or a single centred line.
    package enum RowStyle {
        /// A label above a value, with an optional edit action beside the label.
        case labelAndValue
        /// A label with an optional trailing value.
        case inline
    }

    /// The input structure already configured by the form.
    package struct Row {
        /// How the supplied content fits into the row.
        package let style: RowStyle
        /// Existing text and accessibility elements, in reading order.
        package let view: NSView

        /// A fitted row of supplied controls or labels.
        package init(style: RowStyle, view: NSView) {
            self.style = style
            self.view = view
        }
    }

    /// The rows in reading order.
    private let content: [Row]
    /// One view per row.
    package var rowViews: [NSView] { content.map(\.view) }
    /// The separators.
    private var separators: [CALayer] = []
    /// Mounts existing styled controls in the shared bordered surface.
    package init(rows: [Row], width: CGFloat, radius: CGFloat, palette: @escaping (NSAppearance) -> (fill: NSColor, edge: NSColor)) {
        content = rows
        super.init(radius: radius) { appearance in
            let inks = palette(appearance)
            return (inks.fill, inks.edge, nil)
        }
        translatesAutoresizingMaskIntoConstraints = true
        frame = CGRect(x: 0, y: 0, width: width, height: CGFloat(rows.count) * Self.minimumRow)
        rowViews.forEach(addSubview)
        updateLayer()
    }

    /// The form supplies its rows when creating the view.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Minimum height of any row.
    package static let minimumRow: CGFloat = 44
    /// Side inset for rows and separators.
    package static let inset: CGFloat = 16

    /// Lays out each row at least 44 pt with its separators.
    override public func layout() {
        super.layout()
        separators.forEach { $0.removeFromSuperlayer() }
        separators = []
        var y: CGFloat = 0
        let palette = colours(effectiveAppearance)
        for (index, row) in content.enumerated() {
            let view = row.view
            let labels = view.subviews
            let width = bounds.width - 2 * Self.inset
            var height: CGFloat = 0
            switch row.style {
            case .labelAndValue:
                var inner: CGFloat = 10
                for (labelIndex, label) in labels.enumerated() where labelIndex < 2 {
                    let size = label.fittingSize
                    label.frame = CGRect(x: Self.inset, y: inner, width: min(width, size.width), height: size.height)
                    inner += size.height + 2
                }
                if labels.count > 2 {
                    let edit = labels[2]
                    edit.frame = CGRect(origin: CGPoint(x: bounds.width - Self.inset - edit.fittingSize.width, y: 10), size: edit.fittingSize)
                }
                height = max(Self.minimumRow, inner + 8)
            case .inline:
                height = Self.minimumRow
                for (labelIndex, label) in labels.enumerated() {
                    let size = label.fittingSize
                    let x = labelIndex == 0 ? Self.inset : bounds.width - Self.inset - size.width
                    label.frame = CGRect(x: x, y: ((height - size.height) / 2).rounded(), width: min(width, size.width), height: size.height)
                }
            }
            view.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
            if index < content.count - 1 {
                let line = CALayer()
                line.frame = CGRect(x: Self.inset, y: y - 0.5, width: bounds.width - 2 * Self.inset, height: 1)
                line.backgroundColor = palette.edge?.cgColor
                layer?.addSublayer(line)
                separators.append(line)
            }
        }
        if abs(frame.height - y) > 0.5 {
            setFrameSize(NSSize(width: frame.width, height: y))
        }
        updateLayer()
    }
}
