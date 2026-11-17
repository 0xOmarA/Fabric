package import AppKit
package import FabricPresentation
internal import FabricStrings

/// The trust row (DESIGN.md 3.11.8's "Sending paused by trust policy", 3.14.6, drawn as the notice row's band): what an
/// encrypted conversation says about the trust of the people in it, at the top of the message box for as long as it holds.
///
/// - Someone's identity changed: the sentence says the user's messages wait until they verify the person again or choose
///   Send Anyway, and Review Devices… opens the first such person's profile, where Verify sits. The trust policy holds
///   every send to the conversation meanwhile (C69), so nothing reaches a new identity without the user having been told.
/// - Otherwise, Fabric could not get someone's devices from their server: the sentence says what is sent may not reach
///   them yet, and that Fabric keeps asking and sends the keys when their server answers. Nothing for the user to press.
/// - Otherwise, someone has devices they have not verified: the sentence says those devices cannot read what the user
///   sends, and what the user can do, ask them to verify the devices. It has no button: only the device's owner can
///   verify it.
///
/// The row is `exclamationmark.shield` (3.14.1's mark for an unverified device and a changed identity, in `metaText`)
/// and the sentence in the composer's text colour: the words carry the warning, never a colour, and VoiceOver reads the
/// sentence, then Review Devices… as a link. Never red, never a banner outside the composer.
package final class ComposerTrustRow: ComposerBandView {
    /// The shield.
    private let glyph = NSImageView()
    /// The sentence.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// Review Devices…, shown while someone's identity changed.
    package let review = ContentLinkButton(title: L10n.timelineFixReviewDevices(), font: FabricFont.font(.composerFillQuote))
    /// What the row says, if anything.
    package private(set) var shown: ComposerTrustCopy?

    /// An empty trust row.
    package init() {
        super.init(ruled: true)
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkShield, 13))
        glyph.contentTintColor = FabricColor.color(.metaText)
        glyph.hideFromVoiceOver()
        sentence.font = FabricFont.font(.composerFillQuote)
        sentence.textColor = FabricColor.color(.composerText)
        sentence.maximumNumberOfLines = 3
        sentence.lineBreakMode = .byTruncatingTail
        sentence.setVoiceOverRole(.staticText)
        review.isHidden = true
        addSubview(glyph)
        addSubview(sentence)
        addSubview(review)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `copy`.
    package func show(_ copy: ComposerTrustCopy) {
        shown = copy
        sentence.stringValue = copy.sentence
        sentence.setVoiceOverLabel(copy.sentence)
        review.isHidden = !copy.offersReview
        needsLayout = true
    }

    /// How many lines the sentence takes at the row's `width`: two or three.
    package func lines(forWidth width: CGFloat) -> Int {
        let height = sentence.attributedStringValue.boundingRect(
            with: CGSize(width: textWidth(forWidth: width), height: 1_000), options: [.usesLineFragmentOrigin]
        ).height
        return height > 36 ? 3 : 2
    }

    /// The text's leading edge: after the shield, which sits at the text's inset.
    private static let textLeading: CGFloat = ComposerLayout.textInset + 16 + 8

    /// The sentence's width in a row `width` wide: up to the link, or the trailing inset.
    private func textWidth(forWidth width: CGFloat) -> CGFloat {
        let link = review.isHidden ? 0 : review.intrinsicContentSize.width + 12
        return max(width - Self.textLeading - ComposerLayout.textInset - link, 1)
    }

    /// The shield at the text's inset, the sentence after it, Review Devices… at the trailing edge, centred above the rule;
    /// measured from the leading edge.
    override package func layout() {
        super.layout()
        let inner = bounds.height - 1
        glyph.frame = CGRect(x: ComposerLayout.textInset, y: (inner - 16) / 2, width: 16, height: 16)
        let width = textWidth(forWidth: bounds.width)
        let height = sentence.attributedStringValue.boundingRect(with: CGSize(width: width, height: 1_000), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        sentence.frame = CGRect(x: Self.textLeading, y: ((inner - height) / 2).rounded(), width: width, height: height)
        let link = review.intrinsicContentSize
        review.frame = CGRect(x: bounds.width - ComposerLayout.textInset - link.width, y: ((inner - link.height) / 2).rounded(), width: link.width, height: link.height)
        LayoutMirror(self).apply(to: [glyph, sentence, review])
    }
}

/// The trust row's words for a conversation's statement, or nil where it says nothing.
nonisolated package struct ComposerTrustCopy: Sendable, Equatable {
    /// The sentence.
    package let sentence: String
    /// Whether Review Devices… is offered (someone's identity changed).
    package let offersReview: Bool

    /// The words of `trust`: a changed identity first, since it holds the user's messages; then devices Fabric could not
    /// get, which may miss what is sent; then devices their owner has not verified; then devices a server listed wrongly,
    /// which nothing the user does changes; nil when it is quiet.
    package init?(_ trust: ConversationTrust) {
        if let first = trust.changed.first {
            switch trust.changed.count {
            case 1: sentence = L10n.composerTrustIdentityChangedOne(person: first.name)
            case 2: sentence = L10n.composerTrustIdentityChangedTwo(first: first.name, second: trust.changed[1].name)
            default: sentence = L10n.composerTrustIdentityChangedMany(count: trust.changed.count)
            }
            offersReview = true
            return
        }
        if let first = trust.unreadDevices.first {
            switch trust.unreadDevices.count {
            case 1: sentence = L10n.composerTrustUnreadDevicesOne(person: first.name)
            case 2: sentence = L10n.composerTrustUnreadDevicesTwo(first: first.name, second: trust.unreadDevices[1].name)
            default: sentence = L10n.composerTrustUnreadDevicesMany(count: trust.unreadDevices.count)
            }
            offersReview = false
            return
        }
        guard let first = trust.unsigned.first else {
            guard let wrong = trust.wronglyListed.first else {
                return nil
            }
            switch trust.wronglyListed.count {
            case 1 where wrong.devices == 1: sentence = L10n.composerTrustWronglyListedOne(person: wrong.name)
            case 1: sentence = L10n.composerTrustWronglyListedOneMany(person: wrong.name, count: wrong.devices)
            case 2: sentence = L10n.composerTrustWronglyListedTwo(first: wrong.name, second: trust.wronglyListed[1].name)
            default: sentence = L10n.composerTrustWronglyListedMany(count: trust.wronglyListed.count)
            }
            offersReview = false
            return
        }
        switch trust.unsigned.count {
        case 1 where first.devices == 1: sentence = L10n.composerTrustUnsignedOne(person: first.name)
        case 1: sentence = L10n.composerTrustUnsignedOneMany(person: first.name, count: first.devices)
        case 2: sentence = L10n.composerTrustUnsignedTwo(first: first.name, second: trust.unsigned[1].name)
        default: sentence = L10n.composerTrustUnsignedMany(count: trust.unsigned.count)
        }
        offersReview = false
    }
}
