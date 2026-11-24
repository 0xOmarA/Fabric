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
open class RingInvitationCard: NSView {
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
        sentence.lineBreakMode = .byWordWrapping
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

    /// The card requires its resolved presentation facts.
    public required init?(coder: NSCoder) { nil }

    /// Fits the invitation together with the account before handing the copy to the label.
    package func showInvitation(caller: String, account: String?, spoken: String, invitation: (String) -> String) {
        let width = max(0, bounds.width - 2 * (RingInvitationMetrics.padding + RingInvitationMetrics.textSidePadding))
        let ink = resolvedColours.ink
        let full = text(caller: caller, account: account, ink: ink, invitation: invitation)
        if measuredHeight(full, width: width) <= textHeight {
            sentence.attributedStringValue = full
        } else {
            let callerWord = max(1, caller.prefix(while: { !$0.isWhitespace }).count)
            let firstWord = Self.shortened(caller, limit: callerWord)
            let firstAccountCharacter = account.map { Self.shortened($0, limit: 1) }
            let wordFits = measuredHeight(text(caller: firstWord, account: firstAccountCharacter, ink: ink, invitation: invitation), width: width) <= textHeight
            let shortestCaller = wordFits ? firstWord : Self.shortened(caller, limit: 1)
            let visibleAccount = account.map { account in
                Self.longestPrefix(of: account) {
                    measuredHeight(text(caller: shortestCaller, account: $0, ink: ink, invitation: invitation), width: width) <= textHeight
                }
            }
            let visibleCaller = Self.longestPrefix(of: caller) {
                measuredHeight(text(caller: $0, account: visibleAccount, ink: ink, invitation: invitation), width: width) <= textHeight
            }
            sentence.attributedStringValue = text(caller: visibleCaller, account: visibleAccount, ink: ink, invitation: invitation)
        }
        setAccessibilityLabel(account.map { spoken + " \u{00B7} " + $0 } ?? spoken)
        paint()
        needsLayout = true
    }

    /// Resolves display roles in the context of this card.
    private var resolvedColours: (background: NSColor, ink: NSColor) {
        colours(effectiveAppearance)
    }

    /// Gives the localized invitation the measured hanging indent and bold caller.
    private func text(caller: String, account: String?, ink: NSColor, invitation: (String) -> String) -> NSAttributedString {
        var words = invitation(caller)
        if let account {
            words += " \u{00B7} " + account
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = RingInvitationMetrics.avatarSide + RingInvitationMetrics.avatarGap
        paragraph.headIndent = paragraph.firstLineHeadIndent
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString(string: words, attributes: [.font: fonts.body, .foregroundColor: ink, .paragraphStyle: paragraph])
        if let range = words.range(of: caller), !caller.isEmpty {
            text.addAttribute(.font, value: fonts.caller, range: NSRange(range, in: words))
        }
        return text
    }

    /// Height of the same two lines the label can draw.
    private var textHeight: CGFloat {
        let layout = NSLayoutManager()
        let height = max(layout.defaultLineHeight(for: fonts.body), layout.defaultLineHeight(for: fonts.caller))
        return ceil(CGFloat(RingInvitationMetrics.lineCount) * height) + RingInvitationMetrics.textVerticalPadding
    }

    /// Measures the full copy at the label's actual width.
    private func measuredHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
    }

    /// Keeps the longest prefix that fits without slicing graphemes.
    private static func longestPrefix(of name: String, fits: (String) -> Bool) -> String {
        guard !fits(name) else { return name }
        var lower = 1
        var upper = max(1, name.count - 1)
        while lower < upper {
            let middle = lower + (upper - lower + 1) / 2
            if fits(shortened(name, limit: middle)) {
                lower = middle
            } else {
                upper = middle - 1
            }
        }
        return shortened(name, limit: lower)
    }

    /// Adds an ellipsis only if the identity was shortened.
    private static func shortened(_ name: String, limit: Int) -> String {
        name.count <= limit ? name : String(name.prefix(limit)) + "…"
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
