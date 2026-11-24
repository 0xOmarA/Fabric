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

    /// How much shorter than its native line a text field's line is kept (`tightHeight(of:)`): twice the distance the
    /// capitals' middle lies below the line's middle, in whole points. The field editor's caret spans its line, so on
    /// the native line it stood that far above the typed capitals (0.54 pt for Lato 15, measured in
    /// `CenteredTextTests`); a line that much shorter, trimmed from its top, puts the caret's middle on the capitals'.
    package static func trim(of font: NSFont) -> CGFloat {
        let below = measure.defaultBaselineOffset(for: font) - font.capHeight / 2 - height(of: font) / 2
        return max(0, (2 * below).rounded())
    }

    /// The line height a text field keeps (the native line less `trim(of:)`).
    package static func tightHeight(of font: NSFont) -> CGFloat {
        height(of: font) - trim(of: font)
    }

    /// The paragraph style that keeps a field's line `tightHeight(of:)` tall, for its field editor and for the text its
    /// cell draws at rest.
    package static func tightStyle(of font: NSFont) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = tightHeight(of: font)
        style.maximumLineHeight = tightHeight(of: font)
        return style
    }

    /// Gives `editor` the tight line for `font` (`tightStyle(of:)`), for the text it holds and what is typed; `nil`
    /// gives it back the native line, as a shared field editor must be for the next field.
    package static func tighten(_ editor: NSText, font: NSFont?) {
        guard let text = editor as? NSTextView else { return }
        let style = font.map(tightStyle(of:))
        text.defaultParagraphStyle = style
        text.typingAttributes[.paragraphStyle] = style ?? NSParagraphStyle.default
        if let storage = text.textContentStorage?.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: style ?? NSParagraphStyle.default, range: NSRange(location: 0, length: storage.length))
        }
        // An empty editor's insertion point stands on the line its typing attributes make: laid out again with them.
        if let layout = text.textLayoutManager {
            layout.invalidateLayout(for: layout.documentRange)
            layout.ensureLayout(for: layout.documentRange)
        }
    }

    /// The top, on the 2× pixel grid, of a line of `font` whose capitals and insertion point belong in the middle of a
    /// box whose middle is `middle`: of the two grid positions around the exact one, the one that keeps the farther of
    /// the two from `middle` nearer, so neither strays half a point. With `tight` the line is the tight one
    /// (`tightHeight(of:)`, trimmed from its top); a secure field keeps AppKit's line, and its bullets' middle, from the
    /// bullet glyph's own drawn bounds, takes the capitals' place.
    package static func top(of font: NSFont, secure: Bool, middle: CGFloat, tight: Bool = false) -> CGFloat {
        let trimmed = tight && !secure ? trim(of: font) : 0
        let baseline = measure.defaultBaselineOffset(for: font) - trimmed
        let capitals = baseline - (secure ? bulletMiddle(of: font) : font.capHeight / 2)
        let caret = (height(of: font) - trimmed) / 2 + (secure ? secureEditorDrop : 0)
        let exact = middle - (capitals + caret) / 2
        let candidates = [(exact * 2).rounded(.down) / 2, (exact * 2).rounded(.up) / 2]
        return candidates.min { first, second in
            let worst = { (top: CGFloat) in max(abs(top + capitals - middle), abs(top + caret - middle)) }
            return worst(first) < worst(second)
        } ?? halfPoint(exact)
    }

    /// How far below the top of a line of `font`, drawn from its line fragment origin, the capitals' middle lies: the
    /// text system's baseline less half the capital height.
    package static func capitalsMiddle(of font: NSFont) -> CGFloat {
        measure.defaultBaselineOffset(for: font) - font.capHeight / 2
    }

    /// How far below its cell's frame a secure field's editor is placed: AppKit's secure field editor draws its bullets
    /// 1 pt above the line its cell draws them on at rest (`CenteredTextTests`), so the bullets would jump when the
    /// field is clicked.
    package static let secureEditorDrop: CGFloat = 1

    /// The character a secure field shows for each it holds.
    package static let bullet = "\u{25CF}"

    /// How far above the baseline the middle of `font`'s bullet glyph (the one a secure field shows) is drawn: without a
    /// line fragment origin, the rectangle's origin is the baseline.
    package static func bulletMiddle(of font: NSFont) -> CGFloat {
        let bounds = (bullet as NSString).boundingRect(
            with: CGSize(width: 100, height: 100), options: [.usesDeviceMetrics], attributes: [.font: font])
        return bounds.midY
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
    /// clips it (or cut as the cell's line break mode says, a suffix's middle), dimmed while `cell` is disabled; on the
    /// tight line of `tight`'s font when given, as the field editor of a tightened field types (`tighten(_:font:)`).
    package static func draw(_ shown: (text: NSAttributedString, drop: CGFloat), in rect: NSRect, cell: NSCell, tight: NSFont? = nil) {
        let text = shown.text
        guard text.length > 0 else {
            return
        }
        let line = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.alignment = cell.alignment
        style.lineBreakMode = cell.lineBreakMode == .byWordWrapping || cell.lineBreakMode == .byCharWrapping ? .byClipping : cell.lineBreakMode
        if let tight {
            style.minimumLineHeight = tightHeight(of: tight)
            style.maximumLineHeight = tightHeight(of: tight)
        }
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
