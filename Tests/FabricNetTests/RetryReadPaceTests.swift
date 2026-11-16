import FabricAPI
import FabricCore
import FabricNet
import FabricTestTime
import Testing

/// The pace of the coordinator's retried reads on its own clock (`RequestCoordinator.retrying`, backbone 4.6): each
/// 503 in a row waits the central policy's next pause, 2, 4 then 8 s under `userVisible` with no jitter, and the attempt
/// count starts again at a network epoch, at most once per 60 s, so a flapping path cannot hold the pause at its first
/// step (attack R1-P11). Each pause is shown exactly: no request one nanosecond before it ends, the next request when it
/// ends.
struct RetryReadPaceTests {
    /// Answers the read's latest request 503, then moves the clock to one nanosecond before `pause` has passed and to
    /// `pause`, and returns how many requests the transport had at each.
    static func refuse(_ fixture: CoordinatorFixture, thenWait pause: Duration) async -> PauseEnd {
        await fixture.transport.next().respond(status: 503, headers: ["Content-Type": "text/html"], body: "<html>busy</html>")
        await fixture.advance(by: pause - .nanoseconds(1))
        let before = fixture.transport.requests.count
        await fixture.advance(by: .nanoseconds(1))
        return PauseEnd(before: before, after: fixture.transport.requests.count)
    }

    /// A read that retries under `userVisible`.
    static func read(_ fixture: CoordinatorFixture) -> Task<Result<Received<GetCapabilities.Response>, NetworkFailure>, Never> {
        fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options(), retry: .retryRead(.userVisible)))
        }
    }

    /// Three 503s in a row wait 2, 4 and 8 s, the request after each going exactly when its pause ends; the fourth
    /// request's answer ends the read.
    @Test func threeServerErrorsWaitTwoFourAndEightSeconds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = Self.read(fixture)

        // Act
        let first = await Self.refuse(fixture, thenWait: .seconds(2))
        let second = await Self.refuse(fixture, thenWait: .seconds(4))
        let third = await Self.refuse(fixture, thenWait: .seconds(8))
        await fixture.transport.next().respond(status: 200, body: #"{"capabilities":{}}"#)
        let received = await read.value

        // Assert
        #expect([first, second, third] == [PauseEnd(before: 1, after: 2), PauseEnd(before: 2, after: 3), PauseEnd(before: 3, after: 4)])
        #expect((try? received.get())?.trace.attempt == 4)
    }

    /// A wake's epoch during the 4 s pause starts the count again: the 503 after it waits 2 s. A second wake 6 s after
    /// the first, within 60 s of it, does not: the count goes on, and the 503 after it waits its third step, 8 s, not 2 s.
    @Test func twoEpochsWithinAMinuteResetTheCountOnce() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = Self.read(fixture)

        // Act
        let observed = await following(fixture) { network -> [PauseEnd] in
            let first = await Self.refuse(fixture, thenWait: .seconds(2))
            await fixture.transport.next().respond(status: 503, headers: ["Content-Type": "text/html"], body: "<html>busy</html>")
            await network.advance(by: .seconds(1))
            await network.observe(.wake)
            await network.advance(by: .seconds(3))
            let afterFirstEpoch = await Self.refuse(fixture, thenWait: .seconds(2))
            await fixture.transport.next().respond(status: 503, headers: ["Content-Type": "text/html"], body: "<html>busy</html>")
            await network.advance(by: .seconds(1))
            await network.observe(.wake)
            await network.advance(by: .seconds(3))
            let afterSecondEpoch = await Self.refuse(fixture, thenWait: .seconds(8))
            return [first, afterFirstEpoch, afterSecondEpoch]
        }
        await fixture.transport.next().respond(status: 200, body: #"{"capabilities":{}}"#)
        let received = await read.value

        // Assert
        #expect(observed == [PauseEnd(before: 1, after: 2), PauseEnd(before: 3, after: 4), PauseEnd(before: 5, after: 6)])
        #expect((try? received.get())?.trace.attempt == 6)
    }
}

/// The transport's request count one nanosecond before a pause ends and when it ends.
struct PauseEnd: Equatable, Sendable {
    /// Requests sent one nanosecond before the pause ends.
    let before: Int
    /// Requests sent when it ends.
    let after: Int
}
