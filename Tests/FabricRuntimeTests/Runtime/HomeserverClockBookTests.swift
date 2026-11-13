import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricTestTime
import Synchronization
import Testing

/// The process's homeserver clocks for a part that owns no account (backbone 3.7; agent access 4.7, 11, 12.1;
/// CR-W12-114): while no estimate of an account has seen a `Date`, a reading asks the homeserver for one and feeds it
/// to the account's estimate, which then runs on the continuous clock; a reading that gets no `Date` stays unknown.
struct HomeserverClockBookTests {
    /// An account whose context registered an estimate that saw no `Date`: the first reading asks once and answers the
    /// server's `Date`; five seconds later the next reading, and the plain reading the owner's parts make, answer five
    /// seconds on from it without asking again.
    @Test func readingAsksOnceAndFeedsTheRegisteredEstimate() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let book = HomeserverClockBook()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        book.register(ServerClockEstimate(time: clock.timeSource), for: account)
        let asked = Mutex(0)
        let date = ServerInstant(milliseconds: 1_760_000_000_000)
        let ask: @Sendable () async -> ServerTimeAnswer = {
            asked.withLock { $0 += 1 }
            return .dated(date)
        }

        // Act
        let first = await book.now(on: account, time: clock.timeSource, asking: ask)
        await clock.advance(by: .seconds(5))
        let later = await book.now(on: account, time: clock.timeSource, asking: ask)
        let plain = book.now(on: account)

        // Assert
        #expect(first == .known(date))
        #expect(later == .known(date.advanced(by: .seconds(5))))
        #expect(plain == later)
        #expect(asked.withLock { $0 } == 1)
    }

    /// An account no context registered, whose homeserver gives no answer at first: that reading is unknown, a reading
    /// just before `askRetry` has passed is unknown without asking, and the first one at `askRetry` asks again and
    /// answers the `Date` it got.
    @Test func readingWithoutADateStaysUnknownForTheRetryThenAsksAgain() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let book = HomeserverClockBook()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let date = ServerInstant(milliseconds: 1_760_000_000_000)
        let answers = Mutex<[ServerTimeAnswer]>([.noAnswer, .dated(date)])
        let asked = Mutex(0)
        let ask: @Sendable () async -> ServerTimeAnswer = {
            asked.withLock { $0 += 1 }
            return answers.withLock { $0.removeFirst() }
        }

        // Act
        let first = await book.now(on: account, time: clock.timeSource, asking: ask)
        await clock.advance(by: HomeserverClockBook.askRetry - .milliseconds(1))
        let withinRetry = await book.now(on: account, time: clock.timeSource, asking: ask)
        let askedWithinRetry = asked.withLock { $0 }
        await clock.advance(by: .milliseconds(1))
        let afterRetry = await book.now(on: account, time: clock.timeSource, asking: ask)

        // Assert
        #expect(first == .unknown(.notYetLoaded))
        #expect(withinRetry == .unknown(.notYetLoaded))
        #expect(askedWithinRetry == 1)
        #expect(afterRetry == .known(date))
        #expect(asked.withLock { $0 } == 2)
    }

    /// A homeserver that answers without a readable `Date` (a proxy dropped or garbled it): the Mac's clock stands in at
    /// once and moves on, no further ask goes out, and a `Date` the account's owner sees later replaces it.
    @Test func undatedAnswerMakesTheMacsClockStandInWithoutAskingAgain() async throws {
        // Arrange
        let mac = ServerInstant(milliseconds: 1_793_005_200_000)
        let clock = ManualTimeSource(macStart: mac)
        let book = HomeserverClockBook()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let estimate = ServerClockEstimate(time: clock.timeSource)
        book.register(estimate, for: account)
        let asked = Mutex(0)
        let ask: @Sendable () async -> ServerTimeAnswer = {
            asked.withLock { $0 += 1 }
            return .undated
        }
        let server = ServerInstant(milliseconds: 1_760_000_000_000)

        // Act
        let first = await book.now(on: account, time: clock.timeSource, asking: ask)
        await clock.advance(by: .seconds(10))
        let later = await book.now(on: account, time: clock.timeSource, asking: ask)
        let plain = book.now(on: account)
        estimate.observe(.known(server))
        let replaced = await book.now(on: account, time: clock.timeSource, asking: ask)

        // Assert
        #expect(first == .known(mac))
        #expect(later == .known(mac.advanced(by: .seconds(10))))
        #expect(plain == later)
        #expect(replaced == .known(server))
        #expect(asked.withLock { $0 } == 1)
    }

    /// A homeserver that gives no answer, read every second: the asks back off (1, 2, 4… seconds, at most a minute
    /// apart), so eight go out in the first 179 seconds instead of one a second; after three minutes of asks without an
    /// answer the Mac's clock stands in, and the next ask the server answers replaces it with the server's `Date`.
    @Test func unansweredAsksBackOffThenTheMacsClockStandsInUntilTheServerAnswers() async throws {
        // Arrange
        let mac = ServerInstant(milliseconds: 1_793_005_200_000)
        let clock = ManualTimeSource(macStart: mac)
        let book = HomeserverClockBook()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let server = ServerInstant(milliseconds: 1_760_000_000_000)
        let answering = Mutex(false)
        let asks = Mutex<[Duration]>([])
        let ask: @Sendable () async -> ServerTimeAnswer = {
            asks.withLock { $0.append(clock.continuous.now.offset) }
            return answering.withLock { $0 } ? .dated(server) : .noAnswer
        }
        var readings: [Duration: Knowledge<ServerInstant>] = [:]

        // Act
        for second in 0...183 {
            readings[.seconds(second)] = await book.now(on: account, time: clock.timeSource, asking: ask)
            await clock.advance(by: .seconds(1))
        }
        let asksIn179 = asks.withLock { $0.filter { $0 <= .seconds(179) }.count }
        answering.withLock { $0 = true }
        var answered = Knowledge<ServerInstant>.unknown(.notYetLoaded)
        for _ in 0..<61 {
            answered = await book.now(on: account, time: clock.timeSource, asking: ask)
            if answered == .known(server) || asks.withLock({ $0.count }) > 9 {
                break
            }
            await clock.advance(by: .seconds(1))
        }

        // Assert
        #expect(asksIn179 == 8)
        #expect(readings[.seconds(179)] == .unknown(.notYetLoaded))
        #expect(readings[.seconds(183)] == .known(mac.advanced(by: .seconds(183))))
        #expect(answered == .known(server))
        #expect(asks.withLock { $0.count } == 10)
    }

    /// A failed request for the homeserver's time that the server answered (a refusal, a 5xx, a rate limit) counts as
    /// an answer without a readable `Date`, so the Mac's clock stands in; one it never answered (no path, a timeout, a
    /// cancel) counts as no answer, so the asks back off.
    @Test func errorAnswersCountAsAnswersWithoutADate() {
        // Arrange
        let failures: [NetworkFailure] = [
            .rejected(.forbidden, status: 403), .serverUnavailable(status: 502), .rateLimited(retryAfter: nil),
            .connectivity(.noPath), .outcomeUnknown(.timedOutAfterSend), .cancelled,
        ]

        // Act
        let answers = failures.map(ProcessAccess.timeAnswer(after:))

        // Assert
        #expect(answers == [.undated, .undated, .undated, .noAnswer, .noAnswer, .noAnswer])
    }
}
