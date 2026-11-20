package import FabricPresentation
package import AppKit
internal import FabricNotify
package import FabricRuntime

/// The account reminder along the window's foot (DESIGN.md 3.20.2), Slack's permission banner (`states/038` light,
/// `dark-extra/004` dark): a 48 pt band under the list pane and the cards, from
/// the list pane's leading edge to the window's trailing gutter, 4 pt of field above and below it, radius 6, in
/// `footBanner`. Centred in it: Slack's bell, then the sentence in 15 pt Lato Bold `footBannerInk` and the link in 15 pt
/// Lato Bold `footBannerLink` (underlined in dark, as Slack's); the close ✕ trailing, centred 20 pt from the band's
/// trailing edge. The link carries out the fix. The ✕ dismisses the account fact under its reminder policy.
/// The link is the window's shared link (`ContentLinkButton`): the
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
    package static let height = FootBannerMetrics.height
    /// The space between the bell and the sentence, and between the sentence and the link.
    static let gap = FabricMetric[.space6]
    /// The close ✕'s centre from the band's trailing edge.
    static let closeCentre = FabricMetric[.space20]
    /// The close ✕'s cell.
    static let closeSide = FootBannerMetrics.closeSide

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
    /// Display contrast supplied by the host and followed while attached.
    private let options: DisplayOptionsSource
    /// The registration for changes to the display options.
    private var displayChanges: DisplayOptionsRegistration?
    /// The link's press.
    private let onLink: () -> Void
    /// The close ✕'s press.
    private let onClose: () -> Void

    /// A banner saying `content`; the link calls `link`, the ✕ calls `close`.
    package init(
        content: NotificationsBannerContent, options: DisplayOptionsSource = .shared,
        link: @escaping () -> Void, close: @escaping () -> Void
    ) {
        self.content = content
        self.options = options
        onLink = link
        onClose = close
        self.close = ContentButton(symbol: SymbolUse(.xmark, FootBannerMetrics.glyphSize), label: BannerCopy.closeBanner, ink: .footBannerInk)
        self.link = ContentLinkButton(title: content.link, font: Self.font, ink: .fixed(.footBannerLink))
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: 0, height: Self.height)))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.cardRadius]
        layer?.cornerCurve = .continuous
        bell.stringValue = content.glyph
        bell.font = FabricFont.font(size: FootBannerMetrics.glyphSize, weight: .regular, design: .standard)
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
        FabricFont.font(size: FootBannerMetrics.textSize, weight: .bold, design: .standard)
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

    /// Follows contrast while the band is part of a window.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        displayChanges?.cancel()
        displayChanges = nil
        if newWindow != nil {
            displayChanges = options.observe { [weak self] _ in self?.paint() }
            paint()
        }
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
        let appearance = DesignAppearance(effectiveAppearance, contrast: options.options.contrast)
        layer?.backgroundColor = FabricColor.resolved(.footBanner, in: appearance).color.cgColor
        sentence.textColor = FabricColor.resolved(.footBannerInk, in: appearance).color
        link.contrast = ContrastSetting(appearance)
        close.contrast = ContrastSetting(appearance)
        linkUnderlined = appearance.isDark
        link.underline = linkUnderlined ? .always : .onHover
        needsLayout = true
    }

    /// The link: the fix.
    @objc private func linkPressed() {
        onLink()
    }

    /// The ✕ dismisses the fact through the caller.
    @objc private func closePressed() {
        onClose()
    }
}

/// Foot-banner measurements in DESIGN §3.20.2, from the notifications band and its close cell.
private enum FootBannerMetrics {
    /// The band's height, 96 px at 2×.
    static let height: CGFloat = 48
    /// The close button's hit area.
    static let closeSide: CGFloat = 28
    /// The close glyph and the bell's type size.
    static let glyphSize: CGFloat = 14
    /// The sentence and link's bold type size.
    static let textSize: CGFloat = 15
}

/// The account fact that can occupy the window's foot band and its sidebar fallback.
/// Both placements use the same remedy. Notification permission has shorter sidebar copy.
nonisolated package struct NotificationsBannerContent: Sendable, Equatable {
    /// The sentence along the window's foot.
    package let sentence: String
    /// The remedy's link title.
    package let link: String
    /// What the link does.
    package let fix: BannerButton
    /// Bell for permission and lock for encryption reminders.
    package let glyph: String
    /// The same fact presented in the sidebar when another fact occupies the window's foot.
    package let sidebarLine: HealthLine

    /// The two placements of a reminder whose action is available.
    private init(
        sentence: String, link: String, fix: BannerButton, glyph: String, sidebarSentence: String? = nil,
        sidebarLink: String? = nil, sidebarDismissal: HealthBanner? = nil
    ) {
        self.sentence = sentence
        self.link = link
        self.fix = fix
        self.glyph = glyph
        sidebarLine = HealthLine(
            glyph: .attention, text: sidebarSentence ?? sentence, button: (sidebarLink ?? link, .fix(fix)), dismissal: sidebarDismissal)
    }

    /// The reminder for a chosen account fact, if it can occupy the window's foot.
    package static func of(_ banner: HealthBanner) -> NotificationsBannerContent? {
        switch banner {
        case .delivery(let problem):
            return of(problem)
        case .thisMacUnverified, .identitySetupNeedsYou, .recoveryNotSetUp, .recoveryKeyNotSaved, .backupKeyNotHere:
            guard let fix = BannerContent(banner).button else {
                return nil
            }
            let sentence = BannerCopy.text(of: banner)
            let link = BannerCopy.label(of: fix)
            let dismissal: HealthBanner? = switch banner {
            case .thisMacUnverified, .backupKeyNotHere: banner
            default: nil
            }
            return NotificationsBannerContent(
                sentence: sentence, link: link, fix: fix, glyph: "\u{1F512}", sidebarDismissal: dismissal)
        case .storage, .session, .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount, .identityChanged, .changeNotSaved:
            return nil
        }
    }

    /// Permission that was never asked for opens the system prompt. Permission that is off opens Settings.
    package static func of(_ problem: DeliveryProblem) -> NotificationsBannerContent? {
        guard case .notificationsNotAuthorized(let authorization) = problem, let fix = BannerContent.button(for: problem) else {
            return nil
        }
        let sentence = switch authorization {
        case .notDetermined: BannerCopy.notificationsBannerAsk
        case .denied, .alertsOff, .authorized: BannerCopy.notificationsBannerOff
        }
        return NotificationsBannerContent(
            sentence: sentence, link: BannerCopy.notificationsBannerLink, fix: fix, glyph: "\u{1F514}",
            sidebarSentence: "Notifications are off for Fabric", sidebarLink: "Turn On…")
    }
}
