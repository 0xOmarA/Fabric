import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A refused request leads to one refresh, and the coordinator resends it once with the new token (EI 1.10). When the
/// server refuses that new token too, before any request with it was accepted and while its lifetime has not ended, it
/// refuses every fresh token: the session ends softly instead of refreshing again, so refused requests and refreshes
/// never loop. A token refused after it was accepted, or after its lifetime ended, is refreshed as any other.
@Suite(.scratchDirectory)
struct RefusedFreshTokenTests {
    /// The login's token is refused and refreshed; the new token is refused at once: the session ends softly, after one
    /// refresh request, and the registry shows the account soft logged out.
    @Test func aTokenARefusalLedToRefusedWithinItsLifetimeEndsTheSessionSoftly() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"), times: 2)

        // Act
        let first = await fixture.refresher.refresh(after: .initial, reported: .soft)
        let second = await fixture.refresher.refresh(after: try CredentialGeneration(1), reported: .soft)
        let stage = try await fixture.stage()

        // Assert
        #expect(first == .refreshed(try CredentialGeneration(1)))
        #expect(second == .ended(.softLoggedOut(.serverRequested)))
        #expect(fixture.sender.requests(.refresh).count == 1)
        #expect(stage == .softLoggedOut(.serverRequested))
    }

    /// A request resent with the token a refusal led to was accepted: that token works, so its next rejection, even
    /// within its lifetime, is an expiry the server chose, and it is refreshed.
    @Test func aTokenARefusalLedToThatWasAcceptedIsRefreshedAtItsNextRejection() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2"))

        // Act
        let first = await fixture.refresher.refresh(after: .initial, reported: .soft)
        await fixture.refresher.accepted(try CredentialGeneration(1))
        let second = await fixture.refresher.refresh(after: try CredentialGeneration(1), reported: .soft)

        // Assert
        #expect(first == .refreshed(try CredentialGeneration(1)))
        #expect(second == .refreshed(try CredentialGeneration(2)))
        #expect(fixture.sender.requests(.refresh).count == 2)
    }

    /// The token a refusal led to lives its 120 s and is refused after it: that is an expiry, and it is refreshed.
    @Test func aTokenARefusalLedToIsRefreshedAgainOnceItsLifetimeEnded() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2", date: ServerInstant(milliseconds: 1_221_000)))

        // Act
        let first = await fixture.refresher.refresh(after: .initial, reported: .soft)
        await fixture.time.advance(by: .seconds(121))
        let second = await fixture.refresher.refresh(after: try CredentialGeneration(1), reported: .soft)

        // Assert
        #expect(first == .refreshed(try CredentialGeneration(1)))
        #expect(second == .refreshed(try CredentialGeneration(2)))
        #expect(fixture.sender.requests(.refresh).count == 2)
    }
}
