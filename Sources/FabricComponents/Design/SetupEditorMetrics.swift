package import AppKit

/// The sign-in field and region select measurements of DESIGN 3.22.2 and 3.22.5.
nonisolated package enum SetupEditorMetrics {
    /// The visible face, shared by the field and select.
    package static let height: CGFloat = 46
    /// The face's corner on the centred sign-in page.
    package static let radius: CGFloat = 12
    /// The face's corner for a leading-aligned onboarding step.
    package static let stepRadius: CGFloat = 8
    /// The text inset on either side.
    package static let inset: CGFloat = 12
    /// The room around the face for focus and refusal.
    package static let halo: CGFloat = 4
    /// The measured inner edge.
    package static let edge: CGFloat = 1
    /// Standard focused and refused halo opacity.
    package static let focusAlpha: CGFloat = 0.3
    /// Slack's refusal halo over a white card.
    package static let refusalAlpha: CGFloat = 0.52
    /// The trailing room around the select's native chevron image.
    package static let chevronInset: CGFloat = 9
    /// The chevron point size.
    package static let chevronPointSize: CGFloat = 11
    /// The reserved slot when an appearance has no chevron image.
    package static let chevronFallback = CGSize(width: 12, height: 8)
    /// Minimum space between the native title and the chevron.
    package static let popupChevronClearance: CGFloat = 8
    /// The native cell's leading inset for a borderless popup.
    package static let popupTitleInset: CGFloat = 7
    /// The share of a field's text room a suffix may occupy.
    package static let suffixShare: CGFloat = 0.5
    /// The native line's text opacity when it cannot be edited.
    package static let disabledTextAlpha: CGFloat = 0.5
    /// The title and chevron's retained opacity while disabled.
    package static let disabledAlpha: CGFloat = 0.45
}

/// The native field line that the setup controls align to their face.
@MainActor
package enum SetupEditorLine {
    /// AppKit's text measurement uses its field editor's layout manager.
    private static let measure = NSLayoutManager()

    /// The native line height at the configured field font.
    package static func height(of font: NSFont) -> CGFloat {
        measure.defaultLineHeight(for: font)
    }

    /// Aligns the editor's line and resting text. Secure fields use the centre of the bullet line.
    package static func centre(of font: NSFont, secure: Bool) -> CGFloat {
        if secure {
            return height(of: font) / 2
        }
        return (height(of: font) / 2 + font.ascender - font.capHeight / 2) / 2
    }

    /// The distance from the top of `field` to the baseline its setup line cell (`SetupLineTextCell`) and its field
    /// editor draw its text on: the cell's top inset, then the line's ascent.
    package static func baseline(in field: NSTextField) -> CGFloat {
        let font = field.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        return (field.cell?.drawingRect(forBounds: SetupTextMetrics.probeRect).minY ?? 0) + measure.defaultBaselineOffset(for: font)
    }

    /// The top, on the 2× pixel grid, of a line of `font` whose capitals and insertion point belong in the middle of a
    /// box whose middle is `middle`: of the two grid positions around the exact one (`centre(of:secure:)`), the one
    /// that keeps the farther of the two from `middle` nearer, so neither strays half a point; for a secure field the
    /// bullets' middle, half the x-height above the baseline, takes the capitals' place.
    package static func top(of font: NSFont, secure: Bool, middle: CGFloat) -> CGFloat {
        let exact = middle - centre(of: font, secure: secure)
        let baseline = measure.defaultBaselineOffset(for: font)
        let capitals = secure ? baseline - font.xHeight / 2 : baseline - font.capHeight / 2
        let caret = height(of: font) / 2
        let candidates = [(exact * 2).rounded(.down) / 2, (exact * 2).rounded(.up) / 2]
        return candidates.min { first, second in
            let worst = { (top: CGFloat) in max(abs(top + capitals - middle), abs(top + caret - middle)) }
            return worst(first) < worst(second)
        } ?? halfPoint(exact)
    }

    /// Aligns a frame to the 2× pixel grid.
    package static func halfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    /// Includes both the native cell's inset and the field editor's line fragment padding.
    package static func textInset(of field: NSTextField) -> CGFloat {
        (field.cell?.drawingRect(forBounds: SetupTextMetrics.probeRect).minX ?? 0) + SetupTextMetrics.lineFragmentPadding
    }

    /// Draws `text` in `rect` on one line in `cell`'s alignment, a line longer than the rectangle clipped as the cell
    /// clips it (or cut as the cell's line break mode says, a suffix's middle), dimmed while `cell` is disabled.
    package static func draw(_ shown: (text: NSAttributedString, drop: CGFloat), in rect: NSRect, cell: NSCell) {
        let text = shown.text
        guard text.length > 0 else {
            return
        }
        let line = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.alignment = cell.alignment
        style.lineBreakMode = cell.lineBreakMode == .byWordWrapping || cell.lineBreakMode == .byCharWrapping ? .byClipping : cell.lineBreakMode
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        if !cell.isEnabled {
            NSGraphicsContext.current?.cgContext.setAlpha(SetupEditorMetrics.disabledTextAlpha)
        }
        line.draw(with: rect.insetBy(dx: SetupTextMetrics.lineFragmentPadding, dy: 0).offsetBy(dx: 0, dy: shown.drop), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Recolours the native popup title after the host resolves the region field's ink.
    package static func selectTitle(_ title: NSAttributedString, ink: NSColor) -> NSAttributedString {
        let drawn = NSMutableAttributedString(attributedString: title)
        drawn.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: drawn.length))
        return drawn
    }
}
