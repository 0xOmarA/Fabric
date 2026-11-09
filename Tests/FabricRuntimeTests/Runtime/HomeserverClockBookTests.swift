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
        let ask: @Sendable () async -> Knowledge<ServerInstant> = {
            asked.withLock { $0 += 1 }
            return .known(date)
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

    /// An account no context registered, whose homeserver gives no `Date` at first: that reading is unknown, a reading
    /// just before `askRetry` has passed is unknown without asking, and the first one at `askRetry` asks again and
    /// answers the `Date` it got.
    @Test func readingWithoutADateStaysUnknownForTheRetryThenAsksAgain() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let book = HomeserverClockBook()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let date = ServerInstant(milliseconds: 1_760_000_000_000)
        let answers = Mutex<[Knowledge<ServerInstant>]>([.unknown(.notReportedByServer), .known(date)])
        let asked = Mutex(0)
        let ask: @Sendable () async -> Knowledge<ServerInstant> = {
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
}
