import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricStrings
import Foundation
import ImageIO
import Testing

@testable import FabricUI

/// What the app learns of a server's previews from the answers it gets (ES 1.5.8), the Settings rule it feeds, and the
/// card's geometry under text size and direction.
@MainActor
struct LinkPreviewSupportTests {
    /// An account.
    static let account = AccountKey.test("00112233445566778899aabbccddeeff")
    /// Another.
    static let other = AccountKey.test("ffeeddccbbaa99887766554433221100")

    /// A server that does not recognise the endpoint offers no previews at once; one that refuses three previews in a
    /// row does too, while two refusals and then a preview leave nothing known.
    @Test func serverOffersNoPreviewsAfterAnUnknownEndpointOrThreeRefusals() throws {
        // Arrange
        let support = LinkPreviewServerSupport(store: MemoryLinkPreviewSupportStore()) { ServerInstant(milliseconds: 1_000) }
        let refused = LinkPreviewOutcome.unavailable(.network(.rejected(.forbidden, status: 403)))

        // Act
        support.record(.unavailable(.network(.rejected(.unrecognized, status: 404))), for: Self.account)
        let unknownEndpoint = support.offersNone(Self.account)
        support.record(refused, for: Self.other)
        support.record(refused, for: Self.other)
        let afterTwo = support.support(of: Self.other)
        support.record(.unavailable(.empty), for: Self.other)
        support.record(refused, for: Self.other)
        let afterThree = support.offersNone(Self.other)
        support.record(.preview(try Self.preview()), for: Self.other)

        // Assert
        #expect(unknownEndpoint)
        #expect(afterTwo == .refused(2))
        #expect(afterThree)
        #expect(support.support(of: Self.other) == .unknown)
    }

    /// A server known to offer no previews is not asked for a week, then once again; the knowledge survives a new
    /// object over the same store, as across a relaunch.
    @Test func serverKnownToOfferNoneIsAskedAgainAfterAWeek() {
        // Arrange
        let store = MemoryLinkPreviewSupportStore()
        var now = ServerInstant(milliseconds: 10_000)
        let first = LinkPreviewServerSupport(store: store) { now }
        first.record(.unavailable(.network(.rejected(.unrecognized, status: 404))), for: Self.account)
        let relaunched = LinkPreviewServerSupport(store: store) { now }

        // Act
        let atOnce = relaunched.mayAsk(Self.account)
        now = ServerInstant(milliseconds: 10_000 + 7 * 86_400_000 - 1)
        let justBefore = relaunched.mayAsk(Self.account)
        now = ServerInstant(milliseconds: 10_000 + 7 * 86_400_000)
        let due = relaunched.mayAsk(Self.account)

        // Assert
        #expect(!atOnce)
        #expect(!justBefore)
        #expect(due)
        #expect(relaunched.mayAsk(Self.other))
    }

    /// Settings shows the rows while any full account's server may give previews, a guest line when every account is a
    /// guest, and a server line when every full account's server offers none.
    @Test func settingsRowsFollowTheAccountsAndTheirServers() {
        // Arrange
        let support = LinkPreviewServerSupport(store: MemoryLinkPreviewSupportStore()) { ServerInstant(milliseconds: 0) }
        support.record(.unavailable(.network(.rejected(.unrecognized, status: 404))), for: Self.account)

        // Act
        let none = LinkPreviewReach.of([], support: support)
        let guests = LinkPreviewReach.of([(Self.other, .guest)], support: support)
        let serverWithout = LinkPreviewReach.of([(Self.account, .member), (Self.other, .guest)], support: support)
        let oneWith = LinkPreviewReach.of([(Self.account, .member), (Self.other, .member)], support: support)

        // Assert
        #expect(none == .offered)
        #expect(guests == .guestsOnly)
        #expect(serverWithout == .notOfferedByServer)
        #expect(oneWith == .offered)
    }

    /// The card's text follows the transcript's text size: a larger size gives a taller card with larger fonts.
    @Test func cardTextFollowsTheTextSize() throws {
        // Arrange
        let card = LinkPreviewCard(try Self.preview(), image: nil)

        // Act
        let standard = LinkPreviewCardLayout(card, column: 600, scale: .standard)
        let larger = LinkPreviewCardLayout(card, column: 600, scale: .size21)
        let font = LinkPreviewCardLayout.attributes(role: .linkPreviewTitle, scale: .size21, colour: nil)[.font] as? NSFont

        // Assert
        #expect(larger.size.height > standard.size.height)
        #expect((font?.pointSize ?? 0) > 15)
    }

    /// In a right-to-left language the card mirrors: the thumbnail and the hide button sit at its left, the text at its
    /// right; VoiceOver reads the card's title, its site and its description, then reaches Hide Preview.
    @Test func cardMirrorsRightToLeftAndReadsTitleSiteThenHide() throws {
        // Arrange
        let card = LinkPreviewCard(try Self.preview(), image: try Self.image())
        let layout = LinkPreviewCardLayout(card, column: 600)
        let view = LinkPreviewCardView(frame: CGRect(origin: .zero, size: layout.size))
        view.show(card, layout: layout)

        // Act
        view.layout()
        let leftToRight = view.hideButton.frame
        view.userInterfaceLayoutDirection = .rightToLeft
        view.layout()
        let rightToLeft = view.hideButton.frame

        // Assert
        #expect(card.image?.placement == .thumbnail)
        #expect(leftToRight.minX > layout.size.width / 2)
        #expect(rightToLeft.maxX < layout.size.width / 2)
        #expect(view.accessibilityLabel() == L10n.linkPreviewLabelWithDescription(title: "A page", site: "Example", description: try #require(card.summary)))
        #expect((view.accessibilityChildren() ?? []).compactMap { ($0 as? any NSAccessibilityProtocol)?.accessibilityLabel() } == ["Hide Preview"])
    }

    /// A preview with a title, a site name and a description.
    static func preview() throws -> LinkPreview {
        let body = Data(
            #"{"og:title":"A page","og:site_name":"Example","og:description":"About it, at some length so it wraps onto a second line in the card at the standard size."}"#
                .utf8)
        return try #require(LinkPreview(url: try PreviewURL("https://example.com/a"), body: body))
    }

    /// A 1 × 1 image, decoded from a PNG: narrower than 400, so a card draws it as its thumbnail.
    static func image() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}

extension AccountKey {
    /// A key of the tests, from a literal known to be valid.
    static func test(_ text: String) -> AccountKey {
        guard let key = try? AccountKey(text) else {
            preconditionFailure("not an account key: \(text)")
        }
        return key
    }
}
