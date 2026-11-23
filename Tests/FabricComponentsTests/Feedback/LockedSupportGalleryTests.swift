import AppKit
import FabricComponents
import Testing

/// The C38 blocking page keeps one support action only after the account offers it.
@MainActor
struct LockedSupportGalleryTests {
    /// Whether the account has established a usable public support route.
    enum Offer: CaseIterable, Sendable {
        /// The lookup has not resolved to a contact.
        case unknown
        /// The server has no contact.
        case absent
        /// A contact is available.
        case offered
    }

    /// Support sits below the full explanation and remains the only action.
    @Test(arguments: Offer.allCases, ComponentGalleryAppearance.allCases)
    func lockedPageReservesSpaceOnlyForPublishedSupport(_ offer: Offer, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "Your Account Is Locked")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let reason = NSTextField(wrappingLabelWithString: "example.org has locked @me:example.org. Your conversations and keys stay on this Mac.")
        reason.font = .systemFont(ofSize: 15)
        reason.textColor = .secondaryLabelColor
        reason.alignment = .center
        let lock = NSImage(systemSymbolName: "person.crop.circle.badge.exclamationmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 48, weight: .regular))
        let illustration = ContentStateView.makeIllustration(lock, color: .secondaryLabelColor)
        let green = appearance.increasedContrast
            ? NSColor(srgbRed: 0, green: 98 / 255, blue: 73 / 255, alpha: 1)
            : NSColor(srgbRed: 0, green: 122 / 255, blue: 90 / 255, alpha: 1)
        let support = TintedPushButtonView(title: "Contact Server Support…", size: .large, tint: { _ in green })
        support.keyEquivalent = "\r"
        let controls = offer == .offered ? [support] : []
        let page = ContentStateView(
            placement: .blockingPage, spokenText: title.stringValue + ", " + reason.stringValue,
            illustration: illustration, heading: title, details: [reason], actions: controls)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 800, height: 600), appearance: appearance) { _ in
            page.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                page.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return page
        })
        try FrameGalleryPicture.write(bitmap, named: "locked-account-\(offer)-\(appearance)")
        let action = page.subviews.compactMap { $0 as? NSButton }

        // Assert
        #expect(bitmap.pixelsWide == 1600)
        #expect(action == controls)
        if offer == .offered {
            #expect(support.frame.minY == reason.frame.maxY + 20 && abs(support.frame.midX - 400) <= 0.5)
            #expect(support.title == "Contact Server Support…" && support.keyEquivalent == "\r")
        } else {
            #expect(abs(illustration.frame.minY + reason.frame.maxY - 600) <= 2)
        }
    }
}
