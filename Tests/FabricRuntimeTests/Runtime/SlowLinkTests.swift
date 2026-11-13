import FabricAPI
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestTime
import Testing

/// A slow link is judged over a window of time (PN 1.10.1, the owner's release build on his company server,
/// 2026-11-13): an answer whose bytes have been arriving for `SyncLivenessModel.slowLinkAfter` without completing is
/// catching up on a slow link; a long poll waiting for news, an answer that completes sooner whatever its size, and
/// bytes counted after their answer completed are not. Counting every answer's last millisecond of arrival as a slow
/// link flipped his health to catching up and back 428 times in 15 minutes, and the window drew each flip.
struct SlowLinkTests {
    /// The time each of the 127 sync answers of the owner's app took from request to answer, in milliseconds, in order
    /// (2026-11-13 13:24 to 13:30, one app process): long polls waiting up to 30 s for news, and a burst of answers
    /// 0.13 s apart while keys were being shared.
    static let ownersAnswers: [Int] = [
        475, 5569, 144, 6605, 4823, 6607, 30208, 30159, 21877, 280, 138, 244, 142, 135, 225, 138, 134, 131, 217, 138,
        222, 134, 138, 133, 133, 133, 134, 211, 135, 131, 132, 132, 136, 136, 208, 133, 136, 130, 134, 138, 130, 214,
        149, 136, 215, 131, 132, 135, 216, 137, 133, 136, 144, 132, 223, 137, 137, 132, 134, 294, 339, 356, 265,
        1294, 258, 786, 256, 782, 241, 136, 773, 5495, 3256, 8723, 320, 680, 346, 274, 279, 326, 267, 245, 252, 259,
        254, 263, 261, 244, 251, 133, 253, 370, 332, 344, 133, 229, 134, 142, 221, 150, 133, 227, 134, 133, 236, 351,
        323, 377, 480, 301, 255, 311, 167, 260, 404, 1259, 467, 505, 464, 256, 517, 30134, 30148, 1566, 829, 329
    ]

    /// The owner's answers replayed: each answer's bytes arrive 1 to 4 ms before it completes (the gaps between his
    /// flips), every third answer's byte count also arrives after its completion, and a segment commits 2 ms after it.
    /// Read every second while a long poll waits and every half millisecond while bytes arrive, the health is
    /// progressing throughout.
    @Test func theOwnersAnswersNeverMakeTheLinkSlow() {
        // Arrange
        var model = SyncLivenessModel(at: .zero)
        let longPoll = TimeoutProfile.longPoll(serverTimeout: .seconds(30), attempt: 0)
        var now = Duration.zero
        var healths: [WatchedHealth] = []

        // Act
        for (index, answer) in Self.ownersAnswers.enumerated() {
            model.requestStarted(longPoll, at: now)
            let completed = now + .milliseconds(answer)
            let firstByte = completed - .milliseconds(1 + index % 4)
            var reading = now
            while reading < firstByte {
                healths.append(model.verdict(at: reading).health)
                reading += .seconds(1)
            }
            model.responseBytes(at: firstByte)
            reading = firstByte
            while reading <= completed {
                healths.append(model.verdict(at: reading).health)
                reading += .microseconds(500)
            }
            model.requestCompleted(at: completed)
            if index % 3 == 0 {
                model.responseBytes(at: completed + .microseconds(200))
            }
            healths.append(model.verdict(at: completed + .milliseconds(1)).health)
            model.segmentCommitted(at: completed + .milliseconds(2))
            healths.append(model.verdict(at: completed + .milliseconds(2)).health)
            now = completed + .milliseconds(3)
        }

        // Assert
        #expect(healths.count > 1_000)
        #expect(healths.filter { $0 != .progressing }.isEmpty)
    }

    /// An answer whose bytes keep arriving is a slow link from `slowLinkAfter` after its first byte, and stops being one
    /// when it completes; the watchdog's next reading of the health is that instant.
    @Test func anAnswerStillArrivingAfterFiveSecondsIsASlowLink() {
        // Arrange
        var model = SyncLivenessModel(at: .zero)
        model.requestStarted(.longPoll(serverTimeout: .seconds(30), attempt: 0), at: .zero)

        // Act
        model.responseBytes(at: .seconds(1))
        let next = model.nextHealthReading(after: .seconds(2))
        let before = model.verdict(at: .seconds(6) - .milliseconds(1)).health
        let at = model.verdict(at: .seconds(6)).health
        model.responseBytes(at: .seconds(7))
        let trickling = model.verdict(at: .seconds(7)).health
        model.requestCompleted(at: .seconds(8))
        let completed = model.verdict(at: .seconds(8)).health

        // Assert
        #expect(SyncLivenessModel.slowLinkAfter == .seconds(5))
        #expect(next == .seconds(6))
        #expect([before, at, trickling, completed] == [.progressing, .catchingUp(.slowLink), .catchingUp(.slowLink), .progressing])
    }

    /// Bytes counted after their answer completed, or of a read the watch does not follow, are progress and never a
    /// response in flight: a long application after them is no slow link.
    @Test func bytesAfterTheAnswerCompletedStartNoSlowLink() {
        // Arrange
        var model = SyncLivenessModel(at: .zero)
        model.requestStarted(.longPoll(serverTimeout: .seconds(30), attempt: 0), at: .zero)
        model.responseBytes(at: .milliseconds(199))
        model.requestCompleted(at: .milliseconds(200))

        // Act
        model.responseBytes(at: .milliseconds(201))
        let applying = model.verdict(at: .seconds(20)).health
        model.idle(at: .seconds(20))
        model.responseBytes(at: .seconds(21))
        let idle = model.verdict(at: .seconds(40)).health

        // Assert
        #expect([applying, idle] == [.progressing, .progressing])
        #expect(model.nextHealthReading(after: .seconds(40)) == nil)
    }

    /// The watchdog publishes the slow link when an answer has been arriving for five seconds, with no report since its
    /// first byte (the watch wakes at that instant), and the healthy state again once the answer completes.
    @Test func theWatchdogShowsASlowLinkAtFiveSecondsWithoutAnotherReport() async throws {
        // Arrange
        let time = ManualTimeSource()
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let watchdog = DeliveryWatchdog(account: account, board: board, time: time.timeSource)
        let watch = SyncWatch(
            watchdog: watchdog, liveness: LivenessReporter(loop: LoopName("sync")),
            freshness: AccountFreshness(account: account, reporting: NoFreshnessReporting(), path: .satisfied))
        let sender = WatchedSender(base: RefusingSender(), watchdog: watchdog)
        let watching = time.activity.root("test.watchdog") { await watchdog.watch() }
        defer { watching.cancel() }
        let request = Sync(serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0))
        _ = try? await sender.read(request, scope: .account(account), options: ReadOptions(base: SendOptions(trace: TraceID.random())))

        // Act
        watch.progressed(.responseBytes(512))
        await time.advance(by: .seconds(5) - .milliseconds(1))
        let before = await board.catchUp(of: account)
        await time.advance(by: .milliseconds(1))
        let at = await board.catchUp(of: account)
        watch.progressed(.requestCompleted)
        await time.advance(by: .milliseconds(1))
        let completed = await board.catchUp(of: account)

        // Assert
        #expect(before == nil)
        #expect(at == .slowLink)
        #expect(completed == nil)
    }
}

/// A sender that refuses every request at once: the watched request's start, which `WatchedSender` reports before it
/// sends, is all the test needs of it.
private struct RefusingSender: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }
}
