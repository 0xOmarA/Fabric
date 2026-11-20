package import AppKit
package import FabricCore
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
/// - Otherwise, someone has devices they have not verified: one line names them
///   ("Ava and Ben have devices they haven't verified"), its tooltip and VoiceOver help say those devices cannot read
///   what the user sends and only their owners can verify them, Show Devices… opens the Members tab listing only those
///   people with their devices, and its close control hides it in this conversation on this Mac until another such
///   device appears (the lead's decision of 2026-11-17). It never holds a send.
///
/// The row is `exclamationmark.shield` (3.14.1's mark for an unverified device and a changed identity, in `metaText`)
/// and the sentence in the composer's text colour: the words carry the warning, never a colour, and VoiceOver reads the
/// sentence, then the link. Never red, never a banner outside the composer.
package final class ComposerTrustRow: ComposerBandView {
    /// The shield.
    private let glyph = NSImageView()
    /// The sentence.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// The row's link: Review Devices… while someone's identity changed, Show People… while three or more people have
    /// devices they have not verified.
    package let review = ContentLinkButton(title: L10n.timelineFixReviewDevices(), font: FabricFont.font(.composerFillQuote))
    /// The close control of the line about devices their owners have not verified.
    package let close = ComposerSymbolButton(symbol: SymbolUse(.xmark, 12), tint: .composerGlyph, label: L10n.composerTrustClose())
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
        sentence.lineBreakMode = .byWordWrapping
        sentence.cell?.truncatesLastVisibleLine = true
        sentence.setVoiceOverRole(.staticText)
        review.isHidden = true
        close.isHidden = true
        addSubview(glyph)
        addSubview(sentence)
        addSubview(review)
        addSubview(close)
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
        sentence.maximumNumberOfLines = copy.closable ? 1 : 3
        sentence.lineBreakMode = copy.closable ? .byTruncatingTail : .byWordWrapping
        sentence.toolTip = copy.help
        sentence.setAccessibilityHelp(copy.help)
        review.isHidden = !copy.offersReview && copy.showsPeople.isEmpty
        let title = copy.offersReview ? L10n.timelineFixReviewDevices() : L10n.composerTrustShowPeople()
        if review.title != title {
            review.title = title
        }
        close.isHidden = !copy.closable
        needsLayout = true
    }

    /// How many lines the sentence takes at the row's `width`: one for the closable line about devices their owners have
    /// not verified, which truncates, else two or three.
    package func lines(forWidth width: CGFloat) -> Int {
        if shown?.closable == true {
            return 1
        }
        let height = sentenceHeight(at: textWidth(forWidth: width))
        return height > 36 ? 3 : 2
    }

    /// The close control's side, as the reply row's.
    private static let closeSize: CGFloat = 24

    /// The text's leading edge: after the shield, which sits at the text's inset.
    private static let textLeading: CGFloat = ComposerLayout.textInset + 16 + 8

    /// The sentence's width in a row `width` wide: up to the link, or the trailing inset.
    private func textWidth(forWidth width: CGFloat) -> CGFloat {
        let link = review.isHidden ? 0 : review.intrinsicContentSize.width + 12
        let closing = close.isHidden ? 0 : Self.closeSize + 8
        return max(width - Self.textLeading - ComposerLayout.textInset - link - closing, 1)
    }

    /// The height the label needs at its actual text width.
    private func sentenceHeight(at width: CGFloat) -> CGFloat {
        sentence.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
    }

    /// Centres the sentence above the rule and aligns the trailing action with its first baseline.
    override package func layout() {
        super.layout()
        let inner = bounds.height - 1
        glyph.frame = CGRect(x: ComposerLayout.textInset, y: (inner - 16) / 2, width: 16, height: 16)
        let width = textWidth(forWidth: bounds.width)
        let height = sentenceHeight(at: width)
        sentence.frame = CGRect(x: Self.textLeading, y: ((inner - height) / 2).rounded(), width: width, height: height)
        let closing = close.isHidden ? 0 : Self.closeSize + 8
        close.frame = CGRect(
            x: bounds.width - ComposerLayout.textInset - Self.closeSize, y: ((inner - Self.closeSize) / 2).rounded(), width: Self.closeSize,
            height: Self.closeSize)
        let link = review.intrinsicContentSize
        review.frame = CGRect(
            x: bounds.width - ComposerLayout.textInset - closing - link.width, y: 0, width: link.width, height: link.height)
        if !review.isHidden {
            let baseline = sentence.frame.minY + sentence.firstBaselineOffsetFromTop
            review.frame.origin.y = baseline - review.contentTitleBaselineFromTop
        }
        LayoutMirror(self).apply(to: [glyph, sentence, review, close])
    }
}

/// The trust row's words for a conversation's statement, or nil where it says nothing.
nonisolated package struct ComposerTrustCopy: Sendable, Equatable {
    /// The sentence.
    package let sentence: String
    /// Whether Review Devices… is offered (someone's identity changed).
    package let offersReview: Bool
    /// Whether the person can close the row: the one line about devices their owners have not verified. A changed
    /// identity and devices Fabric could not get keep their rows.
    package let closable: Bool
    /// The tooltip and VoiceOver help, nil for none.
    package let help: String?
    /// The devices ("user|device") a close of the row records, so it comes back only when another joins them.
    package let covers: Set<String>
    /// The people Show Devices… lists: those with devices they have not verified; empty for the other rows.
    package let showsPeople: [UserId]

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
            closable = false
            help = nil
            covers = []
            showsPeople = []
            return
        }
        if let first = trust.unreadDevices.first {
            switch trust.unreadDevices.count {
            case 1: sentence = L10n.composerTrustUnreadDevicesOne(person: first.name)
            case 2: sentence = L10n.composerTrustUnreadDevicesTwo(first: first.name, second: trust.unreadDevices[1].name)
            default: sentence = L10n.composerTrustUnreadDevicesMany(count: trust.unreadDevices.count)
            }
            offersReview = false
            closable = false
            help = nil
            covers = []
            showsPeople = []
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
            // Nothing the user does changes a wrong listing, and closing the line would hide devices that cannot read.
            offersReview = false
            closable = false
            help = nil
            covers = []
            showsPeople = []
            return
        }
        switch trust.unsigned.count {
        case 1 where first.devices == 1: sentence = L10n.composerTrustUnsignedOne(person: first.name)
        case 1: sentence = L10n.composerTrustUnsignedOneMany(person: first.name, count: first.devices)
        case 2: sentence = L10n.composerTrustUnsignedTwo(first: first.name, second: trust.unsigned[1].name)
        case 3: sentence = L10n.composerTrustUnsignedThree(first: first.name, second: trust.unsigned[1].name, third: trust.unsigned[2].name)
        default: sentence = L10n.composerTrustUnsignedMany(first: first.name, second: trust.unsigned[1].name, count: trust.unsigned.count - 2)
        }
        offersReview = false
        closable = true
        help = L10n.composerTrustUnsignedHelp()
        covers = Set(trust.unsigned.flatMap { owner in owner.deviceIDs.map { "\(owner.user.rawValue)|\($0.rawValue)" } })
        showsPeople = trust.unsigned.map(\.user)
    }
}
