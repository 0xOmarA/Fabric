import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// What a person sees in the window when the server refuses this Mac's refresh token (EI 1.10, DESIGN 3.20.3, row A5):
/// the session's next request meets an expired access token, the app asks `POST /refresh` once, the server refuses the
/// refresh token with `soft_logout`, and the window's status card says "The server stopped renewing this session." with
/// Sign In Again, readable by an assistive tool, no later than one second of the app's clock after the refusal.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RefusedRefreshBannerCompositionTests {
    /// The answer to a request carrying a token that is only expired, and to a refresh token past its life (tuwunel with
    /// `refresh_token_hard_logout = false`).
    static let softUnknown = #"{"errcode":"M_UNKNOWN_TOKEN","error":"Token expired","soft_logout":true}"#

    /// The refused refresh shows its card in the window's status slot within a second of the refusal; one refresh is
    /// asked, and the card's sentence is what an assistive tool reads in the window.
    @Test func aRefusedRefreshTokenShowsTheStoppedRenewingCardInTheWindowAtOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, refresh: .issued(RefreshToken("scene-refresh-token")))
        let transport = open.scene.transport
        let window = try #require(open.composition.window)
        transport.answer(.post, "/_matrix/client/v3/refresh", status: 401, body: Self.softUnknown)
        transport.answer(.get, "/_matrix/client/v3/sync", status: 401, body: Self.softUnknown)

        // Act
        await open.scene.time.advance(by: .seconds(5))
        await open.scene.settle { !transport.requests(.post, "/_matrix/client/v3/refresh").isEmpty }
        let refusedAt = open.scene.time.continuous.now
        await open.scene.settle { window.windowHealth.card.card?.title == Self.title }
        let shownAt = open.scene.time.continuous.now
        let card = window.windowHealth.card.card
        let slotted = window.slots.controller(in: .statusCard)?.view
        let read = slotted.map { Self.texts(in: $0) } ?? []
        let refreshes = transport.requests(.post, "/_matrix/client/v3/refresh").count
        await open.close()

        // Assert
        #expect(refreshes == 1)
        #expect(card?.title == Self.title)
        #expect(card.map { $0.title + " " + $0.body } == L10n.bannerSessionRenewalStopped())
        #expect(card?.buttons.contains(.reauthenticate) == true)
        #expect(slotted === window.windowHealth.card)
        #expect(read.contains { $0.contains(Self.title) }, "the status card reads \(read)")
        #expect(shownAt.offset - refusedAt.offset <= .seconds(1))
    }

    /// The card's first sentence.
    static let title = "The server stopped renewing this session."

    /// Every text the views under `root` show or give an assistive tool.
    static func texts(in root: NSView) -> [String] {
        let own = [(root as? NSTextField)?.stringValue, root.accessibilityLabel(), root.accessibilityValue() as? String].compactMap { $0 }
        return own + root.subviews.flatMap { texts(in: $0) }
    }
}
