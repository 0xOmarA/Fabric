package import AppKit

/// The measured warning band above the message field (DESIGN.md 3.11.8 and 3.14.6).
package final class ComposerNoticeBand: FlippedProgrammaticView {
    /// The existing line policies for editing feedback and conversation trust.
    package enum Kind {
        /// A validation sentence occupies one or two rows of text.
        case validation
        /// A trust explanation keeps all of its text visible.
        case trust
    }

    /// Resuming an earlier draft is safe anywhere on its preview. Combining
    /// two messages or acting on a warning takes the explicit link.
    package enum Content {
        case notice, draft, resumeDraft, switchDrafts
    }

    package private(set) var content: Content = .notice
    /// The resume link can light its whole preview, including the excerpt.
    package var actionFill: NSColor? {
        didSet { if oldValue != actionFill { needsDisplay = true } }
    }

    /// The colour roles of the surrounding composer.
    package struct Look {
        /// The toolbar's fill, if the appearance has one.
        package let fill: NSColor
        /// The rule separating the notice from the field below.
        package let rule: NSColor
        /// The warning symbol.
        package let glyph: NSColor
        /// The composer's text ink.
        package let text: NSColor
        /// A saved excerpt outside the active editor.
        let excerpt: NSColor

        /// The resolved roles used by this band.
        package init(fill: NSColor, rule: NSColor, glyph: NSColor, text: NSColor, excerpt: NSColor? = nil) {
            self.fill = fill
            self.rule = rule
            self.glyph = glyph
            self.text = text
            self.excerpt = excerpt ?? text
        }
    }

    /// The composer context band's measured sizes in points.
    nonisolated private enum Metrics {
        /// Side of the warning symbol's box.
        static let glyphSide: CGFloat = 16
        /// Space from the symbol to the sentence and from the link to the close control.
        static let glyphGap: CGFloat = 8
        /// Space reserved between the sentence and its link.
        static let linkGap: CGFloat = 12
        /// Side of the close target.
        static let closeSide: CGFloat = 24
        /// The composer edge at the foot of the band.
        static let ruleThickness: CGFloat = 1
        /// Height for the first line, including its surrounding band.
        static let firstLineBand: CGFloat = 36
        /// Height added per additional line.
        static let extraLine: CGFloat = 16
        /// The boundary between a one-line and two-line validation sentence.
        static let validationWrap: CGFloat = 20
        /// The minimum usable trust text column beside the actions.
        static let trustColumn: CGFloat = 152
        /// Space below the sentence when the actions need their own row.
        static let actionGap: CGFloat = 4
    }

    /// The warning symbol sits in a 16 pt slot.
    package static let glyphSize: CGFloat = 13
    /// The warning symbol is decorative and precedes the sentence.
    package let glyph = NSImageView()
    /// The visible sentence and its VoiceOver label.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// The toolbar edge, drawn above the band's fill.
    package let rule = NSView()
    /// The relevant line policy for this host.
    private let kind: Kind
    /// The measured composer text inset, shared with the field.
    private let inset: CGFloat
    /// The actual native control the composer can offer.
    private let review: NSButton?
    /// The optional separately focusable close control.
    private let close: NSButton?
    /// Reads the dynamic colour roles.
    private let look: () -> Look
    /// Help supplied by the host, independent of any visible truncation.
    private var help: String?
    private var keycap: EnterKeycapView?
    private var draftActionWidth: CGFloat = 0
    /// Creates a band with the caller's symbol, font, and available native controls.
    package init(kind: Kind, inset: CGFloat, image: NSImage?, font: NSFont, look: @escaping () -> Look, review: NSButton? = nil, close: NSButton? = nil) {
        self.kind = kind
        self.inset = inset
        self.review = review
        self.close = close
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        rule.wantsLayer = true
        glyph.image = image
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        sentence.font = font
        setVoiceOverRole(.staticText)
        addSubview(rule)
        addSubview(glyph)
        addSubview(sentence)
        if let review {
            addSubview(review)
        }
        if let close {
            addSubview(close)
        }
        refreshInk()
        show("")
    }

    /// Keep the excerpt still when the first keystroke replaces Resume and its keycap with Combine.
    package func sizeDraftActions(resume: String, key: EnterKeycapView, writing: String) {
        guard let font = sentence.font else { return }
        func width(_ title: String) -> CGFloat { ceil((title as NSString).size(withAttributes: [.font: font]).width) }
        draftActionWidth = max(width(resume) + Metrics.glyphGap + key.width, width(writing))
    }

    /// Updates the sentence, its optional help, and which controls are reachable.
    package func show(
        _ text: String, help: String? = nil, actionTitle: String? = nil, dismissible: Bool = false,
        content: Content = .notice, keycap: EnterKeycapView? = nil, spokenText: String? = nil
    ) {
        if self.keycap !== keycap {
            self.keycap?.removeFromSuperview()
            self.keycap = keycap
            if let keycap { addSubview(keycap, positioned: .below, relativeTo: review) }
        }
        if self.content != content {
            self.content = content
            rule.isHidden = content != .notice
            layer?.cornerRadius = content == .notice ? 0 : 6
            needsDisplay = true
            refreshInk()
        }
        sentence.stringValue = text
        sentence.setAccessibilityLabel(spokenText ?? text)
        sentence.cell?.setAccessibilityLabel(spokenText ?? text)
        self.help = help
        sentence.toolTip = help
        sentence.setAccessibilityHelp(help)
        sentence.cell?.setAccessibilityHelp(help)
        sentence.maximumNumberOfLines = content == .notice ? (kind == .validation ? 2 : 0) : 1
        sentence.lineBreakMode = content == .notice ? .byWordWrapping : .byTruncatingTail
        glyph.isHidden = content != .notice && actionTitle != nil
        review?.isHidden = actionTitle == nil
        if let actionTitle, review?.title != actionTitle {
            review?.title = actionTitle
        }
        close?.isHidden = !dismissible
        needsLayout = true
    }

    /// The height used by the composer's fill stack.
    nonisolated package static func height(lines: Int) -> CGFloat {
        Metrics.firstLineBand + CGFloat(max(lines - 1, 0)) * Metrics.extraLine
    }

    /// The number of lines reserved at the band's current available width.
    package func lines(forWidth width: CGFloat) -> Int {
        // Changing Resume to Insert when typing must not shift the conversation.
        if content != .notice { return 1 }
        let textWidth = max(availableTextWidth(in: width), 1)
        switch kind {
        case .validation:
            return sentenceHeight(at: textWidth, rounding: false) > Metrics.validationWrap ? 2 : 1
        case .trust:
            let height = sentenceHeight(at: textWidth, rounding: true) + actionSpace(in: width)
            let additional = Int(max(0, (height - Metrics.validationWrap) / Metrics.extraLine).rounded(.up))
            return max(close?.isHidden == false ? 1 : 2, 1 + additional)
        }
    }

    /// Resolves dynamic colour roles for the layer-backed band and its edge.
    override package var wantsUpdateLayer: Bool { true }

    /// Refreshes all ink after the appearance changes.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshInk()
        needsDisplay = true
    }

    /// Resolves the outer layer colours against this view's appearance.
    override package func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = look()
            let background = content == .resumeDraft ? actionFill ?? .clear : .clear
            layer?.backgroundColor = (content == .notice ? palette.fill : background).cgColor
            rule.layer?.backgroundColor = palette.rule.cgColor
        }
    }

    /// Places the sentence and its native controls from the leading edge.
    override package func layout() {
        super.layout()
        let inner = max(bounds.height - Metrics.ruleThickness, 0)
        let width = max(availableTextWidth(in: bounds.width), kind == .validation ? 0 : 1)
        let measured = sentenceHeight(at: max(width, 1), rounding: true)
        let extra = content == .notice ? Metrics.extraLine : 0
        let height = kind == .validation ? min(measured, Metrics.validationWrap + extra, inner) : measured
        let below = actionSpace(in: bounds.width)
        let textTop = ((inner - height - below) / 2).rounded()
        let actionsY = textTop + height + Metrics.actionGap
        let glyphTop = kind == .validation ? textTop + max(min(height, Metrics.validationWrap) - Metrics.glyphSide, 0) / 2 : (inner - Metrics.glyphSide) / 2
        if kind == .validation {
            sentence.toolTip = help ?? (measured > height ? sentence.stringValue : nil)
        }
        rule.frame = CGRect(x: 0, y: inner, width: bounds.width, height: Metrics.ruleThickness)
        glyph.frame = placed(CGRect(x: inset, y: glyphTop, width: Metrics.glyphSide, height: Metrics.glyphSide))
        let leading = glyph.isHidden ? max(inset, bounds.width - inset - width) : textLeading
        sentence.frame = placed(CGRect(x: leading, y: textTop, width: width, height: height))
        if let close, !close.isHidden {
            // A wrapped sentence keeps its close beside its first line, as its link is.
            let firstLine = NSLayoutManager().defaultLineHeight(for: sentence.font ?? NSFont.systemFont(ofSize: 13))
            let y = below > 0 ? actionsY : (sentence.frame.minY + (firstLine - Metrics.closeSide) / 2).rounded()
            close.frame = placed(CGRect(x: bounds.width - inset - Metrics.closeSide, y: y, width: Metrics.closeSide, height: Metrics.closeSide))
        }
        if let review, !review.isHidden {
            if content != .notice {
                // Keep the choice next to the insertion point, even in a wide window.
                review.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
                // Both actions get the height of the band, but only resuming
                // into an empty box also accepts a click on the excerpt.
                let available = max(0, bounds.width - 2 * inset)
                let reach = content == .resumeDraft ? available : min(available, review.intrinsicContentSize.width + Metrics.linkGap)
                review.frame = placed(CGRect(x: inset, y: 0, width: reach, height: inner))
                if let keycap {
                    let space = keycapSpace(in: bounds.width)
                    keycap.isHidden = space == 0
                    keycap.frame = placed(CGRect(
                        x: inset + review.intrinsicContentSize.width + Metrics.glyphGap,
                        y: ((inner - keycap.height) / 2).rounded(), width: keycap.width, height: keycap.height))
                }
                return
            }
            review.alignment = .center
            let link = review.intrinsicContentSize
            review.frame = placed(CGRect(x: bounds.width - inset - closingWidth - link.width, y: 0, width: link.width, height: link.height))
            review.frame.origin.y = below > 0 ? actionsY + (below - Metrics.actionGap - link.height) / 2 :
                sentence.frame.minY + sentence.firstBaselineOffsetFromTop - review.contentTitleBaselineFromTop
        }
    }

    /// Gives the label's role to the control and its VoiceOver cell.
    private func setVoiceOverRole(_ role: NSAccessibility.Role) {
        sentence.setAccessibilityRole(role)
        sentence.cell?.setAccessibilityRole(role)
    }

    /// Sets the native controls' ink. Dynamic colours resolve inside the controls as well.
    private func refreshInk() {
        let palette = look()
        glyph.contentTintColor = content == .notice ? palette.glyph : palette.text
        sentence.textColor = content == .notice ? palette.text : palette.excerpt
    }

    /// Draft actions take the place of the warning mark.
    private var textLeading: CGFloat { glyph.isHidden ? inset : inset + Metrics.glyphSide + Metrics.glyphGap }

    /// The close control and its preceding separation can both collapse.
    private var closingWidth: CGFloat { close?.isHidden == false ? Metrics.closeSide + Metrics.glyphGap : 0 }

    /// Space between the symbol and the trailing controls.
    private func availableTextWidth(in width: CGFloat) -> CGFloat {
        let whole = width - textLeading - inset
        let inline = inlineTextWidth(in: width)
        return actionSpace(in: width) > 0 ? whole : inline
    }

    /// The remaining width after placing both actions beside the sentence.
    private func inlineTextWidth(in width: CGFloat) -> CGFloat {
        let available = width - textLeading - inset - closingWidth
        guard let review, !review.isHidden else { return available }
        let label = review.intrinsicContentSize.width + keycapSpace(in: width)
        // On narrow fields save space for the words themselves.
        let reserve = content == .notice ? 0 : min(draftActionWidth, available - Metrics.trustColumn)
        return available - max(reserve, label) - Metrics.linkGap
    }

    private func keycapSpace(in width: CGFloat) -> CGFloat {
        guard let keycap, let review,
              width - textLeading - inset - review.intrinsicContentSize.width > Metrics.trustColumn else { return 0 }
        return keycap.width + Metrics.glyphGap
    }

    /// Reserves a separate action row if the trailing controls would squeeze the warning.
    private func actionSpace(in width: CGFloat) -> CGFloat {
        guard kind == .trust, let review, !review.isHidden, inlineTextWidth(in: width) < Metrics.trustColumn else { return 0 }
        return Metrics.actionGap + max(review.intrinsicContentSize.height, close?.isHidden == false ? Metrics.closeSide : 0)
    }

    /// Uses each band's existing native text measurement.
    private func sentenceHeight(at width: CGFloat, rounding: Bool) -> CGFloat {
        let height: CGFloat
        switch kind {
        case .validation:
            let measured = NSMutableAttributedString(attributedString: sentence.attributedStringValue)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            measured.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: measured.length))
            height = measured.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height
        case .trust:
            height = sentence.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        return rounding ? height.rounded(.up) : height
    }

    /// Reflects a placement in a right-to-left composer.
    private func placed(_ frame: CGRect) -> CGRect {
        guard userInterfaceLayoutDirection == .rightToLeft else {
            return frame
        }
        return CGRect(x: bounds.minX + bounds.maxX - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }
}
