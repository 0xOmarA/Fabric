import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// A ring mirrored while the account is still being opened (DESIGN.md 3.25.3, 3.20.4): the account's opening wait, a
/// session read of "interaction required" alone, which the credential store answers while this process has not opened
/// the account's store, counts against the ring only once the window shows it (`OpeningWaitHold`, a second). Right after
/// a launch the first session read can land before the store is opened: the mirror was taken away and drawn again a
/// moment later, with Join and Window › Answer Call (traces of 2026-11-18, `CallShellCompositionTests`'s footer test
/// holding the panel taken away). The order is forced here: the store is let go while the call rings, and the session
/// is read again at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RingStandingOpeningTests {
    /// The session reads the opening wait while the call rings: the mirror stays, the same panel, and Join stays.
    @Test func anOpeningWaitTheWindowDoesNotShowYetKeepsTheMirror() async throws {
        // Arrange
        let opening = try await Self.ringing()
        let panel = try #require(opening.calls.coordinator.ringPanel(for: opening.room))

        // Act
        try await Self.readWhileOpening(opening)
        let standing = opening.health.ringStanding
        let kept = opening.calls.coordinator.ringPanel(for: opening.room)
        let told = opening.calls.coordinator.standing
        await opening.open.close()

        // Assert
        #expect(standing.sending == .maySend)
        #expect(told.sending == .maySend)
        #expect(kept === panel)
    }

    /// The opening wait lasts until the window shows it: then the account cannot send, the mirror goes with the window's
    /// opening line, and nothing offers what the server could not honour.
    @Test func anOpeningWaitTheWindowShowsTakesTheMirrorAway() async throws {
        // Arrange
        let opening = try await Self.ringing()
        try await Self.readWhileOpening(opening)

        // Act
        await opening.open.scene.time.advance(by: OpeningWaitHold.openingSettle)
        await opening.open.scene.settle { opening.calls.coordinator.ringPanel(for: opening.room) == nil }
        let standing = opening.health.ringStanding
        let lines = opening.health.tiers.lines
        let mirror = opening.calls.coordinator.ringPanel(for: opening.room)
        await opening.open.close()

        // Assert
        #expect(standing.sending == .cannotSend)
        #expect(lines.contains(.openingAccount), "\(lines)")
        #expect(mirror == nil)
    }

    /// The window, the account's calls and health, and the room whose call rings.
    struct Opening {
        /// The window.
        let open: OpenWindow
        /// The account's calls.
        let calls: AccountCalls
        /// The account's health.
        let health: AccountHealthBanner
        /// The conversation whose call rings.
        let room: RoomId
    }

    /// The window with Alice's call ringing in its one conversation, the account read as able to send.
    static func ringing() async throws -> Opening {
        let open = try await OpenWindow.launch(rooms: 1)
        let calls = open.session.calls
        let health = open.session.health
        let room = open.rooms[0]
        await open.scene.settle { if case .account(.active) = health.sessionState { true } else { false } }
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle { calls.coordinator.ringPanel(for: room) != nil }
        return Opening(open: open, calls: calls, health: health, room: room)
    }

    /// Lets the account's store go from the process's credentials, as before this process opens it, and has the session
    /// read again at once; returns once the window's health holds the opening wait.
    static func readWhileOpening(_ opening: Opening) async throws {
        let process = try #require(opening.open.composition.process)
        await process.environment.credentials.detach(opening.open.account.key)
        process.signals.post(.accountsChanged)
        let health = opening.health
        await opening.open.scene.settle { health.sessionState == .account(.credentialsUnavailable(.interactionRequired)) }
    }
}
