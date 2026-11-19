package import FabricPresentation
internal import FabricStrings
package import AppKit
internal import FabricNotify
package import FabricRuntime

/// The notifications banner along the window's foot (DESIGN.md 3.20.2), Slack's permission banner (`states/038` light,
/// `dark-extra/004` dark): while Fabric may not show notifications, a 48 pt band under the list pane and the cards, from
/// the list pane's leading edge to the window's trailing gutter, 4 pt of field above and below it, radius 6, in
/// `footBanner`. Centred in it: Slack's bell, then the sentence in 15 pt Lato Bold `footBannerInk` and the link in 15 pt
/// Lato Bold `footBannerLink` (underlined in dark, as Slack's); the close ✕ trailing, centred 20 pt from the band's
/// trailing edge. The link carries out the fix; the ✕ hides the banner for this launch. It replaces the list pane's
/// "Notifications are off for Fabric" footer line. The link is the window's shared link (`ContentLinkButton`): the
/// pointing hand over it, underlined while the pointer is over it in light (always in dark, as Slack's), and it acts on
/// the first click from another app (asking for notifications shows nothing to anyone else); the ✕ shows its plate and
/// the hand (`ContentButton`).
///
/// ```swift
/// let banner = NotificationsBannerView(content: .of(.notificationsNotAuthorized(.denied))!) { … } close: { … }
/// shell.footBanner = banner
/// ```
package final class NotificationsBannerView: NSView {
    /// The band's height (`states/038`: 96 px at 2x).
    package static let height: CGFloat = 48
    /// The space between the bell and the sentence, and between the sentence and the link.
    static let gap: CGFloat = 6
    /// The close ✕'s centre from the band's trailing edge.
    static let closeCentre: CGFloat = 20
    /// The close ✕'s cell.
    static let closeSide: CGFloat = 28

    /// What the banner says and does.
    package let content: NotificationsBannerContent
    /// Slack's bell.
    package let bell = NSTextField(labelWithString: "\u{1F514}")
    /// The sentence.
    package let sentence = NSTextField(labelWithString: "")
    /// The link, which carries out the fix.
    package let link: ContentLinkButton
    /// The close ✕.
    package let close: ContentButton
    /// The link's press.
    private let onLink: () -> Void
    /// The close ✕'s press.
    private let onClose: () -> Void

    /// A banner saying `content`; the link calls `link`, the ✕ calls `close`.
    package init(content: NotificationsBannerContent, link: @escaping () -> Void, close: @escaping () -> Void) {
        self.content = content
        onLink = link
        onClose = close
        self.close = ContentButton(symbol: SymbolUse(.xmark, 14), label: BannerCopy.closeBanner, ink: .footBannerInk)
        self.link = ContentLinkButton(title: content.link, font: Self.font, ink: .fixed(.footBannerLink))
        super.init(frame: CGRect(x: 0, y: 0, width: 1_000, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.cardRadius]
        layer?.cornerCurve = .continuous
        bell.stringValue = content.glyph
        bell.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        bell.hideFromVoiceOver()
        sentence.font = Self.font
        sentence.lineBreakMode = .byTruncatingTail
        sentence.stringValue = content.sentence
        sentence.hideFromVoiceOver()
        self.link.target = self
        self.link.action = #selector(linkPressed)
        self.link.identifier = NSUserInterfaceItemIdentifier("notificationsBanner.link")
        self.close.target = self
        self.close.action = #selector(closePressed)
        self.close.identifier = NSUserInterfaceItemIdentifier("notificationsBanner.close")
        [bell, sentence, self.link, self.close].forEach(addSubview)
        identifier = NSUserInterfaceItemIdentifier("notificationsBanner")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.sentence)
        paint()
    }

    /// Banners are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The sentence's and the link's font: 15 pt Lato Bold.
    package static var font: NSFont {
        FabricFont.font(size: 15, weight: .bold, design: .standard)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Centres the bell, sentence and link in one line, leaving room for the trailing ✕.
    override package func layout() {
        super.layout()
        let height = bounds.height
        let closeX = bounds.width - Self.closeCentre - Self.closeSide / 2
        close.frame = CGRect(x: closeX, y: ((height - Self.closeSide) / 2).rounded(), width: Self.closeSide, height: Self.closeSide)
        let bellSize = bell.fittingSize
        let linkSize = link.intrinsicContentSize
        let groupEnd = closeX - FabricMetric[.space8]
        let fixed = bellSize.width + 2 * Self.gap + linkSize.width
        let room = max(0, groupEnd - FabricMetric[.space16] - fixed)
        let shown = sentenceFitting(width: room)
        sentence.stringValue = shown
        sentence.toolTip = shown == content.sentence ? nil : content.sentence
        let sentenceSize = sentence.fittingSize
        let sentenceWidth = min(ceil(sentenceSize.width), room)
        let total = fixed + sentenceWidth
        var x = min(((bounds.width - total) / 2).rounded(), groupEnd - total)
        bell.frame = CGRect(x: x, y: ((height - bellSize.height) / 2).rounded(), width: bellSize.width, height: bellSize.height)
        x = bell.frame.maxX + Self.gap
        sentence.frame = CGRect(x: x, y: ((height - sentenceSize.height) / 2).rounded(), width: sentenceWidth, height: sentenceSize.height)
        x = sentence.frame.maxX + Self.gap
        link.frame = CGRect(x: x, y: ((height - linkSize.height) / 2).rounded(), width: linkSize.width, height: linkSize.height)
    }

    /// The full sentence or its longest fitting prefix of whole words followed by an ellipsis.
    private func sentenceFitting(width: CGFloat) -> String {
        let full = content.sentence
        guard let measure = sentence.cell?.copy() as? NSCell else {
            return full
        }
        measure.stringValue = full
        guard ceil(measure.cellSize.width) > width else {
            return full
        }
        var shown = "…"
        full.enumerateSubstrings(in: full.startIndex..<full.endIndex, options: [.byWords, .localized, .substringNotRequired]) { _, word, _, stop in
            let candidate = String(full[..<word.upperBound]) + "…"
            measure.stringValue = candidate
            if ceil(measure.cellSize.width) <= width {
                shown = candidate
            } else {
                stop = true
            }
        }
        measure.stringValue = shown
        return ceil(measure.cellSize.width) <= width ? shown : ""
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Whether the link is underlined at rest: in dark, as Slack's white link on its deep blue band; in light only while
    /// the pointer is over it.
    package private(set) var linkUnderlined = false

    /// The band's fill, the words' and the ✕'s colours.
    private func paint() {
        let appearance = DesignAppearance(effectiveAppearance)
        layer?.backgroundColor = FabricColor.resolved(.footBanner, in: appearance).color.cgColor
        sentence.textColor = FabricColor.color(.footBannerInk)
        linkUnderlined = appearance == .dark || appearance == .highContrastDark
        link.underline = linkUnderlined ? .always : .onHover
        needsLayout = true
    }

    /// The link: the fix.
    @objc private func linkPressed() {
        onLink()
    }

    /// The ✕: the banner goes for this launch.
    @objc private func closePressed() {
        onClose()
    }
}

/// What the notifications banner says and what its link does, for a notifications permission problem.
nonisolated package struct NotificationsBannerContent: Sendable, Equatable {
    /// The sentence.
    package let sentence: String
    /// The link's words.
    package let link: String
    /// What the link does.
    package let fix: BannerButton
    /// The glyph before the sentence: Slack's bell for notifications, a lock for the encryption reminders.
    package var glyph = "\u{1F514}"

    /// The banner of a health fact drawn along the window's foot, or nil for a fact that is a card or a line: a
    /// notifications permission problem, an unverified Mac, an account without recovery.
    package static func of(_ banner: HealthBanner) -> NotificationsBannerContent? {
        switch banner {
        case .delivery(let problem):
            return of(problem)
        case .thisMacUnverified:
            var content = NotificationsBannerContent(sentence: L10n.bannerThisMacUnverified(), link: L10n.bannerVerifyThisMac(), fix: .verifyThisMac)
            content.glyph = "\u{1F512}"
            return content
        case .identitySetupNeedsYou:
            var content = NotificationsBannerContent(
                sentence: L10n.bannerIdentitySetupNeedsYou(), link: L10n.bannerContinueIdentitySetup(), fix: .continueIdentitySetup)
            content.glyph = "\u{1F512}"
            return content
        case .recoveryNotSetUp:
            var content = NotificationsBannerContent(sentence: L10n.bannerRecoveryNotSetUp(), link: L10n.bannerSetUpRecovery(), fix: .setUpRecovery)
            content.glyph = "\u{1F512}"
            return content
        case .recoveryKeyNotSaved:
            var content = NotificationsBannerContent(sentence: L10n.bannerRecoveryKeyNotSaved(), link: L10n.bannerShowRecoveryKey(), fix: .showRecoveryKey)
            content.glyph = "\u{1F512}"
            return content
        case .backupKeyNotHere:
            var content = NotificationsBannerContent(sentence: L10n.bannerBackupKeyNotHere(), link: L10n.bannerRestoreFromRecoveryKey(), fix: .restoreFromRecoveryKey)
            content.glyph = "\u{1F512}"
            return content
        case .storage, .session, .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount, .identityChanged, .changeNotSaved:
            return nil
        }
    }

    /// The banner of `problem`, or nil for any other problem: Fabric asks for the permission it was never given, and
    /// opens System Settings where the person turned notifications or their alerts off.
    package static func of(_ problem: DeliveryProblem) -> NotificationsBannerContent? {
        guard case .notificationsNotAuthorized(let authorization) = problem, let fix = BannerContent.button(for: problem) else {
            return nil
        }
        let sentence =
            switch authorization {
            case .notDetermined: BannerCopy.notificationsBannerAsk
            case .denied, .alertsOff, .authorized: BannerCopy.notificationsBannerOff
            }
        return NotificationsBannerContent(sentence: sentence, link: BannerCopy.notificationsBannerLink, fix: fix)
    }
}
