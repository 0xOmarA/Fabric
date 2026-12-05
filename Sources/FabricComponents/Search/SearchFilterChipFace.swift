package import AppKit

/// The measured plate and bounded text of a search results filter.
package struct SearchFilterChipFace {
    /// The filter controls resolve the measured layout from the search page's tokens.
    package struct Metrics {
        /// Padding before the glyph.
        let inset: CGFloat
        /// Padding after the words when no mark ends the chip.
        let trailingInset: CGFloat
        /// Padding after the ending mark.
        let markInset: CGFloat
        /// The leading symbol's side and its gap to the text.
        let symbol: CGFloat
        /// Space between the leading glyph and the words.
        let symbolGap: CGFloat
        /// The ending symbol's size.
        let mark: CGFloat
        /// The space before a disclosure.
        let disclosureGap: CGFloat
        /// The space before a removal mark.
        let removalGap: CGFloat
        /// The plate's corner radius and line thickness.
        let radius: CGFloat
        /// Width of the unselected border.
        let stroke: CGFloat

        /// The filter's measured slots and outline.
        package init(
            inset: CGFloat, trailingInset: CGFloat? = nil, markInset: CGFloat? = nil, symbol: CGFloat, symbolGap: CGFloat, mark: CGFloat,
            disclosureGap: CGFloat, removalGap: CGFloat, radius: CGFloat, stroke: CGFloat
        ) {
            self.inset = inset
            self.trailingInset = trailingInset ?? inset
            self.markInset = markInset ?? inset
            self.symbol = symbol
            self.symbolGap = symbolGap
            self.mark = mark
            self.disclosureGap = disclosureGap
            self.removalGap = removalGap
            self.radius = radius
            self.stroke = stroke
        }
    }

    /// The trailing action the chip needs to leave reachable.
    package enum End {
        /// Opens the next level of choices.
        case disclosure
        /// Removes the applied filter.
        case removal
    }

    /// The geometry shared by the chip's portrait, label and ending mark.
    package struct Slots {
        /// The leading symbol or portrait.
        package let leading: CGRect
        /// The single line of fitted text.
        package let words: CGRect
        /// The separate ending mark.
        package let mark: CGRect?
    }

    /// The measurements and font of this chip family.
    private let metrics: Metrics
    /// The words and their measured advance.
    private let font: NSFont

    /// A face with the host's resolved styling.
    package init(metrics: Metrics, font: NSFont) {
        self.metrics = metrics
        self.font = font
    }

    /// The width when the label fits in full.
    package func width(words: String, end: End?) -> CGFloat {
        let textWidth = (words as NSString).size(withAttributes: [.font: font]).width
        return metrics.inset + metrics.symbol + metrics.symbolGap + textWidth + endSpace(end) + closingInset(end)
    }

    /// Fits the label after reserving the trailing mark and its padding, in either direction.
    package func slots(words: String, end: End?, in bounds: CGRect, rightToLeft: Bool) -> Slots {
        let natural = (words as NSString).size(withAttributes: [.font: font])
        let start = metrics.inset + metrics.symbol + metrics.symbolGap
        let available = max(bounds.width - closingInset(end) - start - endSpace(end), 0)
        let width = min(available, natural.width)
        let leading = CGRect(x: metrics.inset, y: (bounds.height - metrics.symbol) / 2, width: metrics.symbol, height: metrics.symbol)
        let label = CGRect(x: start, y: (bounds.height - natural.height) / 2, width: width, height: natural.height)
        let mark = end.map {
            CGRect(x: start + width + gap($0), y: (bounds.height - metrics.mark) / 2, width: metrics.mark, height: metrics.mark)
        }
        let place: (CGRect) -> CGRect = { rect in
            let left = rightToLeft ? bounds.maxX - rect.maxX : bounds.minX + rect.minX
            return CGRect(x: left, y: bounds.minY + rect.minY, width: rect.width, height: rect.height)
        }
        return Slots(leading: place(leading), words: place(label), mark: mark.map(place))
    }

    /// Draws the plate, supplied artwork, and a single line that ends with an ellipsis if needed.
    package func draw(
        in bounds: CGRect, words: String, end: End?, images: (leading: NSImage?, mark: NSImage?), rightToLeft: Bool,
        ink: NSColor, fill: NSColor, edge: NSColor?
    ) {
        let outside = edge == nil ? 0 : metrics.stroke / 2
        let radius = metrics.radius - outside
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: outside, dy: outside), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let edge {
            edge.setStroke()
            path.lineWidth = metrics.stroke
            path.stroke()
        }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        path.addClip()
        let slots = slots(words: words, end: end, in: bounds, rightToLeft: rightToLeft)
        draw(images.leading, centeredIn: slots.leading)
        if let mark = slots.mark { draw(images.mark, centeredIn: mark) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = rightToLeft ? .right : .left
        (words as NSString).draw(
            with: slots.words, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
    }

    /// Places the symbol's drawn size within its measured box.
    private func draw(_ image: NSImage?, centeredIn slot: CGRect) {
        guard let image else { return }
        let size = image.size
        image.draw(in: CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// The padding that closes the chip, after its mark or its words.
    private func closingInset(_ end: End?) -> CGFloat {
        end == nil ? metrics.trailingInset : metrics.markInset
    }

    /// The gap and full ending mark are reserved before the text is measured.
    private func endSpace(_ end: End?) -> CGFloat {
        end.map { gap($0) + metrics.mark } ?? 0
    }

    /// Disclosure and removal use their respective measured gaps.
    private func gap(_ end: End) -> CGFloat {
        end == .disclosure ? metrics.disclosureGap : metrics.removalGap
    }
}
