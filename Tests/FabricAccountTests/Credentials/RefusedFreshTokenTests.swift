import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// A refused request leads to one refresh, and the coordinator resends it once with the new token (EI 1.10). When the
/// server refuses that new token too, before any request with it was accepted, Fabric cannot tell a server that refuses
/// every fresh token from one that does not know the token yet, or from a rejection Fabric took for that token by
/// mistake; none of them is the server ending the session. So the session never ends there: the next refresh waits a
/// pace that grows with each such refusal in a row, and every request that waits for it is held with it. A token refused
/// after a request with it was accepted is an expiry and is refreshed at once.
///
/// On 2026-11-13 the rule was the opposite (the session ended softly at the second refusal), and the integration test
/// `concurrent401sProduceExactlyOneRefresh` ended three times in a soft logout after one refresh: the person was signed
/// out by Fabric's own reading of a rejection.
@Suite(.scratchDirectory)
struct RefusedFreshTokenTests {
    /// The login's token is refused and refreshed; the new token is refused at once: no request goes out for 2 s, the
    /// refresh then goes out once, and the session stays open. The token it led to is refused too: the next refresh waits
    /// 4 s. The registry never shows the account signed out.
    @Test func aTokenARefusalLedToRefusedBeforeAnyAcceptanceIsRefreshedAfterAGrowingPaceAndTheSessionStaysOpen() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2"))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-3", "refresh-3"))
        let refresher = fixture.refresher
        let one = try CredentialGeneration(1)
        let two = try CredentialGeneration(2)

        // Act
        let first = await refresher.refresh(after: .initial, reported: .soft)
        let second = Task { await refresher.refresh(after: one, reported: .soft) }
        await fixture.time.continuous.sleepers(atLeast: 1)
        await fixture.time.advance(by: .milliseconds(1_999))
        let beforeTheFirstPace = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let secondOutcome = await second.value
        let third = Task { await refresher.refresh(after: two, reported: .soft) }
        await fixture.time.continuous.sleepers(atLeast: 1)
        await fixture.time.advance(by: .milliseconds(3_999))
        let beforeTheSecondPace = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let thirdOutcome = await third.value
        let stage = try await fixture.stage()

        // Assert
        #expect(first == .refreshed(try CredentialGeneration(1)))
        #expect(beforeTheFirstPace == 1)
        #expect(secondOutcome == .refreshed(try CredentialGeneration(2)))
        #expect(beforeTheSecondPace == 2)
        #expect(thirdOutcome == .refreshed(try CredentialGeneration(3)))
        #expect(fixture.sender.requests(.refresh).count == 3)
        #expect(stage == .active)
    }

    /// Five requests rejected together with the token a refusal led to wait for one paced refresh, and all five get its
    /// generation: the pace is the flight's, never one per request. The pace ends only once all five are inside the
    /// flight, one running it asleep on the clock and four joined to it, so a caller that took another path (returned
    /// early, started a refresh of its own) shows in the outcomes or the request count instead of passing unseen; a caller
    /// that returns before the pace ends the wait for the others, so the test ends either way.
    @Test func requestsRefusedTogetherWaitForOnePacedRefresh() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2"))
        let refresher = fixture.refresher
        let one = try CredentialGeneration(1)
        _ = await refresher.refresh(after: .initial, reported: .soft)
        var joinedBeforeThePace = 0
        var returnedBeforeThePace = 0
        let returned = Mutex(0)

        // Act
        let outcomes = await withTaskGroup(of: RefreshOutcome.self) { group -> [RefreshOutcome] in
            for _ in 0..<5 {
                group.addTask {
                    let outcome = await refresher.refresh(after: one, reported: .soft)
                    returned.withLock { $0 += 1 }
                    refresher.joinChanges.notify()
                    return outcome
                }
            }
            await fixture.time.continuous.sleepers(atLeast: 1)
            while true {
                let generation = refresher.joinChanges.generation
                if await refresher.callersJoined() >= 4 || returned.withLock({ $0 }) > 0 {
                    break
                }
                await refresher.joinChanges.wait(since: generation)
            }
            returnedBeforeThePace = returned.withLock { $0 }
            joinedBeforeThePace = await refresher.callersJoined()
            await fixture.time.advance(by: .seconds(2))
            return await group.reduce(into: []) { $0.append($1) }
        }

        // Assert
        #expect(joinedBeforeThePace == 4)
        #expect(returnedBeforeThePace == 0)
        #expect(outcomes == Array(repeating: .refreshed(try CredentialGeneration(2)), count: 5))
        #expect(fixture.sender.requests(.refresh).count == 2)
        #expect(try await fixture.stage() == .active)
    }

    /// A proactive refresh between two refusals does not start the row again: its token, refused before any request was
    /// accepted, is the next in the row, and its refresh waits 2 s. A server that refuses every token is never asked faster
    /// than the pace by the timer's refreshes either.
    @Test func aProactiveRefreshBetweenRefusalsKeepsThePace() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1", date: RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2", date: RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-3", "refresh-3", date: RefresherFixture.issuedAt))
        let refresher = fixture.refresher
        let two = try CredentialGeneration(2)
        _ = await refresher.refresh(after: .initial, reported: .soft)
        await fixture.time.advance(by: .seconds(61))
        let proactive = await refresher.refreshIfDue()

        // Act
        let paced = Task { await refresher.refresh(after: two, reported: .soft) }
        await fixture.time.continuous.sleepers(atLeast: 1)
        await fixture.time.advance(by: .milliseconds(1_999))
        let beforeThePace = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let outcome = await paced.value

        // Assert
        #expect(proactive == .attempted(.refreshed(two)))
        #expect(beforeThePace == 2)
        #expect(outcome == .refreshed(try CredentialGeneration(3)))
    }

    /// A request resent with the token a refusal led to was accepted: that token works, so its next rejection is an
    /// expiry the server chose, and it is refreshed at once.
    @Test func aTokenARefusalLedToThatWasAcceptedIsRefreshedAtOnceAtItsNextRejection() async throws {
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

    /// The pace doubles from 2 s with each refusal in a row and stops at the `mustSucceed` cap of 300 s; the first refusal
    /// of a token waits nothing.
    @Test func thePaceDoublesFromTwoSecondsToFiveMinutes() {
        // Arrange
        let refusalsInARow = Array(0...10)

        // Act
        let paces = refusalsInARow.map(TokenRefresher.refusalPace)

        // Assert
        #expect(paces == [0, 2, 4, 8, 16, 32, 64, 128, 256, 300, 300].map { Duration.seconds($0) })
    }
}
