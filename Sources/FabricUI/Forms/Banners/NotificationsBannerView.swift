package import AppKit
package import FabricComponents

/// Supplies the kit's foot band with Fabric's existing controls, typography and display options.
/// The host keeps the resolved account fact for its actions and dismissal policy.
package final class NotificationsBannerView: AccountReminderView {
    /// The displayed account remedy.
    package let content: NotificationsBannerContent
    /// The shared remedy link.
    package let link: ContentLinkButton
    /// The shared close control.
    package let close: ContentButton

    /// Bridges the account presentation to the kit without performing account work.
    package init(
        content: NotificationsBannerContent, options: DisplayOptionsSource = .shared,
        link: @escaping () -> Void, close: @escaping () -> Void
    ) {
        self.content = content
        let linkButton = ContentLinkButton(title: content.link, font: Self.font, ink: .fixed(.footBannerLink))
        let closeButton = ContentButton(symbol: SymbolUse(.xmark, Self.glyphSize), label: BannerCopy.closeBanner, ink: .footBannerInk)
        self.link = linkButton
        self.close = closeButton
        super.init(
            sentence: content.sentence, shortSentence: content.shortSentence, glyph: content.glyph, font: Self.font,
            glyphFont: FabricFont.font(size: Self.glyphSize, weight: .regular, design: .standard),
            actionButton: linkButton, dismissButton: closeButton,
            look: { native in
                let appearance = DesignAppearance(native, contrast: options.options.contrast)
                linkButton.contrast = ContrastSetting(appearance)
                closeButton.contrast = ContrastSetting(appearance)
                linkButton.underline = appearance.isDark ? .always : .onHover
                return AccountReminderLook(
                    fill: FabricColor.resolved(.footBanner, in: appearance).color,
                    ink: FabricColor.resolved(.footBannerInk, in: appearance).color,
                    underlineLink: appearance.isDark)
            },
            observe: { changed in
                let registration = options.observe { _ in changed() }
                return { registration.cancel() }
            }, link: link, close: close)
    }

    /// The height contract used by the shell's foot slot.
    package static let height = AccountReminderView.bandHeight

    /// The existing dismiss affordance's hit size.
    package static let closeSide = AccountReminderView.dismissSide

    /// The displayed sentence, including the abbreviated copy while the window is narrow.
    package var sentence: NSTextField { sentenceLabel }

    /// Whether the shared link draws an underline at rest.
    package var linkUnderlined: Bool { link.underline == .always }

    /// The shared sentence and action typeface (DESIGN 3.20.2).
    package static var font: NSFont {
        FabricFont.font(size: textSize, weight: .bold, design: .standard)
    }

    /// The bridge requires a resolved account reminder.
    package required init?(coder: NSCoder) {
        nil
    }
}
