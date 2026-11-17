import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// The account's own name and photo after a failed read (`OwnProfileReads` under `OwnProfileRetryRule.growing`): a read
/// of the follower that failed for a reason that may pass is tried again after 2 s, 4 s, 8 s and so on of the injected
/// clock, capped at 600 s, until one loads; a refusal is not tried again. Before the fix a read that failed at launch was
/// read again only on Settings opening, a change of the user's member events, or an activation 5 minutes later, so a
/// person who stayed in Fabric saw no name and no photo for the whole session.
///
/// No test here waits on a retry it has not seen waiting: each first checks `retryPending` and fails with a sentence
/// when the failed read left none, and only then waits for that retry to park on the manual clock.
@MainActor
struct OwnProfileRetryTests {
    /// The read at launch finds no network. Nothing is read again before 2 s; at 2 s the read is sent again, the server
    /// answers, every listener hears the profile, and no retry is left pending.
    @Test func aReadThatFailedAtLaunchIsReadAgainAfterTwoSeconds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = ProfileScript(failures: 1, failure: .offline, time: time)
        let (reads, heard, registration) = Self.reads(of: server, time: time)
        var states = heard.makeAsyncIterator()
        reads.startFollowing()
        let first = await states.next()
        try #require(reads.retryPending, "the read that failed at launch left no retry waiting on the injected clock")
        await time.continuous.sleepers(atLeast: 1)

        // Act
        await time.continuous.advance(by: .seconds(2) - .milliseconds(1))
        let readsBeforeTheBackoff = server.reads.count
        let sleepingBeforeTheBackoff = time.continuous.sleeperCount
        await time.continuous.advance(by: .milliseconds(1))
        let second = await states.next()
        let pending = reads.retryPending
        withExtendedLifetime(registration) {}

        // Assert
        #expect(first == OwnProfileState.failed(.offline))
        #expect(readsBeforeTheBackoff == 1)
        #expect(sleepingBeforeTheBackoff == 1)
        #expect(second == OwnProfileState.loaded(Self.profile))
        #expect(server.reads.count == 2)
        #expect(pending == false)
    }

    /// The server stays unreachable for 50 minutes: the reads go out 2 s, 4 s, 8 s ... 512 s apart, then every 600 s,
    /// never more often.
    @Test func aReadThatKeepsFailingIsTriedAtTheGrowingPaceCappedAtTenMinutes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = ProfileScript(failures: Int.max, failure: .serverUnavailable, time: time)
        let (reads, heard, registration) = Self.reads(of: server, time: time)
        var states = heard.makeAsyncIterator()
        reads.startFollowing()
        _ = await states.next()

        // Act
        for round in 1...12 {
            try #require(reads.retryPending, "round \(round): the failed read left no retry waiting")
            await time.continuous.sleepers(atLeast: 1)
            guard let next = time.nextDeadline else {
                break
            }
            await time.continuous.advance(by: next.after)
            _ = await states.next()
        }
        let times = server.reads
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        withExtendedLifetime(registration) {}

        // Assert
        let expected: [Duration] = [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600].map { .seconds($0) }
        #expect(gaps == expected)
        #expect(reads.retryPending)
    }

    /// A read the server refuses for good (`M_FORBIDDEN`) is not tried again: no retry is pending after it.
    @Test func aRefusedReadIsNotTriedAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = ProfileScript(failures: Int.max, failure: .refused(.forbidden), time: time)
        let (reads, heard, registration) = Self.reads(of: server, time: time)
        var states = heard.makeAsyncIterator()

        // Act
        reads.startFollowing()
        let first = await states.next()
        let pending = reads.retryPending
        withExtendedLifetime(registration) {}

        // Assert
        #expect(first == OwnProfileState.failed(.refused(.forbidden)))
        #expect(pending == false)
    }

    /// The profile the server answers once it answers.
    nonisolated static let profile = OwnProfile(displayName: "Me", avatar: nil, timeZone: .notShared)

    /// Reads following a fresh feed, reading through `server` and retrying on `time`; the stream of the states every
    /// finished read told its listeners, and the listener's registration.
    static func reads(of server: ProfileScript, time: ManualTimeSource) -> (OwnProfileReads, AsyncStream<OwnProfileState>, OwnProfileRegistration) {
        let reads = OwnProfileReads(
            feed: ChangeFeed(), read: { server.read() }, stored: { nil }, activations: .notFollowed, retries: .growing(on: time.timeSource.continuous))
        let (stream, sink) = AsyncStream<OwnProfileState>.makeStream()
        let registration = reads.observe { state, _ in sink.yield(state) }
        return (reads, stream, registration)
    }
}

/// A server's answers to the own profile read: `failure` for the first `failures` reads, then `OwnProfileRetryTests.profile`;
/// it stamps each read with the manual clock's reading.
final class ProfileScript: Sendable {
    /// The failure it answers.
    private let failure: ConnectionNotice
    /// The clock reads are stamped on.
    private let time: ManualTimeSource
    /// The failures still to give and the stamps of the reads.
    private let state: Mutex<(failures: Int, times: [ContinuousClock.Instant])>

    /// A server failing the first `failures` reads with `failure`.
    init(failures: Int, failure: ConnectionNotice, time: ManualTimeSource) {
        self.failure = failure
        self.time = time
        state = Mutex((failures, []))
    }

    /// When each read arrived.
    var reads: [ContinuousClock.Instant] {
        state.withLock { $0.times }
    }

    /// One read.
    func read() -> OwnProfileState {
        let now = time.timeSource.continuousNow
        let fails = state.withLock { state -> Bool in
            state.times.append(now)
            guard state.failures > 0 else {
                return false
            }
            state.failures -= 1
            return true
        }
        return fails ? .failed(failure) : .loaded(OwnProfileRetryTests.profile)
    }
}
