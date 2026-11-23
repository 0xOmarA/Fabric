package import AppKit

/// A passive status label beside a search result's context, such as a result from the server.
package final class SearchResultBadge: NSTextField {
    /// The appearance's fill and label colours.
    private let colours: (NSAppearance) -> (fill: NSColor, text: NSColor)

    /// A one-line badge with the measured result metadata font and radius.
    package init(font: NSFont, radius: CGFloat, colours: @escaping (NSAppearance) -> (fill: NSColor, text: NSColor)) {
        self.colours = colours
        super.init(frame: .zero)
        self.font = font
        isBezeled = false
        isBordered = false
        isEditable = false
        isSelectable = false
        drawsBackground = false
        maximumNumberOfLines = 1
        lineBreakMode = .byTruncatingTail
        cell?.truncatesLastVisibleLine = true
        wantsLayer = true
        layer?.cornerRadius = radius
        paint()
    }

    /// The cell that puts the line's capitals on the badge's middle (`CentredLineCell`).
    override package class var cellClass: AnyClass? {
        get { CentredLineCell.self }
        set {}
    }

    /// The result supplies the badge's roles at construction.
    package required init?(coder: NSCoder) { nil }

    /// Changes appearance in place while retaining the displayed status.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Resolves the badge's current roles.
    private func paint() {
        let look = colours(effectiveAppearance)
        textColor = look.text
        layer?.backgroundColor = look.fill.cgColor
    }
}
