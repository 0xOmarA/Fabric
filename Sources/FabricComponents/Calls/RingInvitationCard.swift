public import AppKit

/// The room's permission to show the answer response on an invitation.
nonisolated package enum RingAnswerRead {
    /// The first reading is still pending.
    case pending
    /// The room does not allow answering.
    case denied
    /// The room allows answering.
    case allowed

    /// Interprets the room's latest confirmed answer permission.
    package init(_ confirmed: Bool?) {
        switch confirmed {
        case nil: self = .pending
        case let allowed?: self = allowed ? .allowed : .denied
        }
    }
}

/// An incoming-call card with inline identity, a two-line invitation and the available responses.
open class RingInvitationCard: ProgrammaticView {
    /// The visible plate, identified separately for the design audit.
    package let card = NSView()
    /// The localized visible invitation.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// The inline sender portrait.
    private let portrait: NSView
    /// Response buttons in leading-to-trailing order, with their measured minimums.
    private let responses: [(view: NSButton, fittingWidth: () -> CGFloat)]
    /// The regular and bold invitation fonts.
    private let fonts: (body: NSFont, caller: NSFont)
    /// Resolves the card and text colours in the current appearance.
    private let colours: (NSAppearance) -> (background: NSColor, ink: NSColor)

    /// Supplies component children and the host's design roles.
    package init(
        portrait: NSView, responses: [(view: NSButton, fittingWidth: () -> CGFloat)], identifier: NSUserInterfaceItemIdentifier,
        bodyFont: NSFont, callerFont: NSFont, colours: @escaping (NSAppearance) -> (NSColor, NSColor)
    ) {
        self.portrait = portrait
        self.responses = responses
        self.fonts = (bodyFont, callerFont)
        self.colours = colours
        super.init(frame: CGRect(origin: .zero, size: RingInvitationMetrics.size))
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = RingInvitationMetrics.radius
        card.layer?.cornerCurve = .continuous
        card.identifier = identifier
        card.frame = bounds
        card.autoresizingMask = [.width, .height]
        sentence.maximumNumberOfLines = RingInvitationMetrics.lineCount
        sentence.lineBreakMode = .byTruncatingMiddle
        sentence.setAccessibilityElement(false)
        sentence.cell?.setAccessibilityElement(false)
        card.addSubview(portrait)
        card.addSubview(sentence)
        for response in responses {
            card.addSubview(response.view)
        }
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Reserve a separate line for the caller's address, even while Join is unavailable.
    package func showInvitation(caller: String, address: String? = nil, account: String?, kind: String, status: String? = nil, spoken: String) {
        let ink = resolvedColours.ink
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = RingInvitationMetrics.avatarSide + RingInvitationMetrics.avatarGap
        paragraph.headIndent = paragraph.firstLineHeadIndent
        paragraph.lineBreakMode = .byTruncatingMiddle
        let context = [kind, account].compactMap { $0 }.joined(separator: " · ")
        let words = [caller, address, context, status].compactMap { $0 }.joined(separator: "\n")
        let text = NSMutableAttributedString(string: words, attributes: [.font: fonts.body, .foregroundColor: ink, .paragraphStyle: paragraph])
        text.addAttribute(.font, value: fonts.caller, range: NSRange(location: 0, length: caller.utf16.count))
        sentence.attributedStringValue = text
        sentence.toolTip = words
        setAccessibilityLabel([spoken, address, account, status].compactMap { $0 }.joined(separator: " · "))
        paint()
        needsLayout = true
    }

    /// Resolves display roles in the context of this card.
    private var resolvedColours: (background: NSColor, ink: NSColor) {
        colours(effectiveAppearance)
    }

    /// Leave room for the caller, address, invitation and response status.
    private var textHeight: CGFloat {
        let layout = NSLayoutManager()
        let height = max(layout.defaultLineHeight(for: fonts.body), layout.defaultLineHeight(for: fonts.caller))
        return ceil(CGFloat(RingInvitationMetrics.lineCount) * height) + RingInvitationMetrics.textVerticalPadding
    }

    /// Measures the full copy at the label's actual width.
    private func measuredHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
    }

    /// Repacks only the responses the room permits.
    override public func layout() {
        super.layout()
        card.frame = bounds
        let inset = RingInvitationMetrics.padding
        let width = max(0, bounds.width - 2 * inset)
        let contentWidth = max(0, width - 2 * RingInvitationMetrics.textSidePadding)
        let height = min(textHeight, measuredHeight(sentence.attributedStringValue, width: contentWidth))
        let top = bounds.height - inset
        sentence.frame = CGRect(x: inset, y: top - height, width: width, height: height)
        let body = fonts.body
        let baselineLine = ceil(body.ascender - body.descender + body.leading)
        let side = RingInvitationMetrics.avatarSide
        portrait.frame = CGRect(x: inset + RingInvitationMetrics.avatarOffset, y: (top - (baselineLine + side) / 2).rounded(),
                                width: side, height: side)
        var trailing = bounds.width - RingInvitationMetrics.buttonInset
        for response in responses.reversed() where !response.view.isHidden {
            let buttonWidth = max(response.fittingWidth(), RingInvitationMetrics.buttonWidth)
            trailing -= buttonWidth
            response.view.frame = CGRect(x: trailing, y: RingInvitationMetrics.buttonInset, width: buttonWidth, height: RingInvitationMetrics.buttonHeight)
            trailing -= RingInvitationMetrics.buttonGap
        }
    }

    /// Re-resolves both the solid card and its invitation text.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Updates the displayed card and foreground without changing the fitted identities.
    private func paint() {
        let resolved = resolvedColours
        card.layer?.backgroundColor = resolved.background.cgColor
        let words = NSMutableAttributedString(attributedString: sentence.attributedStringValue)
        if words.length > 0 {
            words.addAttribute(.foregroundColor, value: resolved.ink, range: NSRange(location: 0, length: words.length))
            sentence.attributedStringValue = words
        }
    }
}
