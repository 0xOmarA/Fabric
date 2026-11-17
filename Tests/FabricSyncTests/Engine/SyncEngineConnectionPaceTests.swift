import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The engine's pace after connection failures on its own clock (DC 6.3 failure table; backbone 4.6), over the scripted
/// server and the store's manual clock (`LocalEngine`), so every request and every pause is the script's: the first two
/// refusals are requested again at once, then the pauses grow 2, 4, 8 … to 60 s; a retry request of the runtime
/// (`SyncStopSwitch.retrySoon()`: the path returned, the Mac woke, the person brought Fabric forward) ends the pause at
/// once and starts the streak again, and a second one within 60 s of it is refused and leaves the pause running.
@Suite(.scratchDirectory)
struct SyncEngineConnectionPaceTests {
    /// What the engine is doing once everything it can do now is done: how many `/sync` requests it sent so far and how
    /// long its one wait on the clock lasts from now (none when it waits on the server instead).
    struct Standing: Equatable, CustomStringConvertible {
        /// Requests sent so far.
        let requests: Int
        /// The wait on the clock from now, if any.
        let pause: Duration?

        var description: String { "\(requests) requests, pause \(pause.map { "\($0)" } ?? "none")" }
    }

    /// Where `local`'s engine stands now; the caller has let it settle.
    static func standing(_ local: LocalEngine) -> Standing {
        let clock = local.time.continuous
        let pauses = clock.sleepers.map { $0.deadline - clock.now.offset }
        return Standing(requests: local.server.requests.count, pause: pauses.min())
    }

    /// A store that applied `s1`, and a script of `refusals` refused connections after it.
    static func refusingEngine(_ refusals: Int) async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1")
        local.server.enqueue(Array(repeating: ScriptedSyncAnswer.failure(.connectivity(.refused)), count: refusals))
        return local
    }

    /// Eight refusals in a row: three requests before the first pause, which is 2 s, then one request per pause of
    /// 4, 8, 16, 32 and 60 s; the request after the last pause is the ninth, which the script leaves parked.
    @Test func refusalsAreRequestedAgainAtAGrowingPace() async throws {
        // Arrange
        let local = try await Self.refusingEngine(8)
        let before = local.server.requests.count
        let run = local.start(local.parts(), stop: SyncStopSwitch())

        // Act
        var seen: [Standing] = []
        await local.time.settle()
        seen.append(Self.standing(local))
        for _ in 0..<6 {
            guard let pause = seen.last?.pause else {
                break
            }
            await local.time.continuous.advance(by: pause)
            seen.append(Self.standing(local))
        }
        _ = await run.stopWhenScriptEnds(sleeps: .fail)

        // Assert
        let counts = seen.map { Standing(requests: $0.requests - before, pause: $0.pause) }
        #expect(
            counts == [
                Standing(requests: 3, pause: .seconds(2)), Standing(requests: 4, pause: .seconds(4)), Standing(requests: 5, pause: .seconds(8)),
                Standing(requests: 6, pause: .seconds(16)), Standing(requests: 7, pause: .seconds(32)), Standing(requests: 8, pause: .seconds(60)),
                Standing(requests: 9, pause: nil),
            ])
    }

    /// A retry request in the 4 s pause sends the next request at once, with the clock where it was, and the streak
    /// starts again: two more at once, then a 2 s pause. A second retry request in that pause, within 60 s of the first,
    /// is refused: no request goes and the pause runs to its end, after which the next refusal waits 4 s, the streak
    /// going on.
    @Test func aRetryRequestEndsThePauseAndStartsTheStreakAgainOncePerMinute() async throws {
        // Arrange
        let local = try await Self.refusingEngine(10)
        let before = local.server.requests.count
        let stop = SyncStopSwitch()
        let run = local.start(local.parts(), stop: stop)
        await local.time.settle()
        await local.time.continuous.advance(by: .seconds(2))
        let inFourSecondPause = Self.standing(local)

        // Act
        stop.retrySoon()
        await local.time.settle()
        let afterFirst = Self.standing(local)
        let clockAfterFirst = local.time.continuous.now.offset
        stop.retrySoon()
        await local.time.settle()
        let afterSecond = Self.standing(local)
        await local.time.continuous.advance(by: .seconds(2))
        let afterThatPause = Self.standing(local)
        _ = await run.stopWhenScriptEnds(sleeps: .wake)

        // Assert
        func counted(_ standing: Standing) -> Standing { Standing(requests: standing.requests - before, pause: standing.pause) }
        #expect(counted(inFourSecondPause) == Standing(requests: 4, pause: .seconds(4)))
        #expect(counted(afterFirst) == Standing(requests: 7, pause: .seconds(2)))
        #expect(clockAfterFirst == .seconds(2))
        #expect(counted(afterSecond) == Standing(requests: 7, pause: .seconds(2)))
        #expect(counted(afterThatPause) == Standing(requests: 8, pause: .seconds(4)))
    }
}
