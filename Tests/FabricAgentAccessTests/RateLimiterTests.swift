import FabricAgentAccess
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// `AccessRateLimiter` (agent access 12.1, 12.2): lazy token buckets on the injected clock, and a bounded client table.
@Suite(.scratchDirectory)
struct RateLimiterTests {
    /// A client key from one byte.
    private static func client(_ byte: UInt8) -> ClientKey {
        ClientKey(sha256Digest: Array(repeating: byte, count: 32))
    }

    /// The `membership` bucket grants its burst of 5, then one token per 3 manual minutes (20 an hour), never more than
    /// the burst however long it rests, and one client's takes never touch another's.
    @Test func bucketGrantsItsBurstThenOneTokenPerInterval() async {
        // Arrange
        let time = ManualTimeSource()
        let limiter = AccessRateLimiter(time: time.timeSource)
        var burst: [RateDecision] = []
        for _ in 0..<6 {
            burst.append(await limiter.take(.membership, for: Self.client(1)))
        }

        // Act
        let other = await limiter.take(.membership, for: Self.client(2))
        await time.advance(by: .seconds(180))
        let afterOneInterval = [await limiter.take(.membership, for: Self.client(1)), await limiter.take(.membership, for: Self.client(1))]
        await time.advance(by: .seconds(86_400))
        var afterADay = 0
        for _ in 0..<10 where await limiter.take(.membership, for: Self.client(1)) == .granted {
            afterADay += 1
        }

        // Assert
        #expect(burst == Array(repeating: .granted, count: 5) + [.refused(retryAfter: .seconds(180))])
        #expect(other == .granted)
        #expect(afterOneInterval == [.granted, .refused(retryAfter: .seconds(180))])
        #expect(afterADay == 5)
    }

    /// `wait` has no bucket, and lifted limits grant everything (the throughput bench's host option).
    @Test func waitsAndLiftedLimitsAreNeverRefused() async {
        // Arrange
        let time = ManualTimeSource()
        let limiter = AccessRateLimiter(time: time.timeSource)
        let lifted = AccessRateLimiter(time: time.timeSource, lifted: true)

        // Act
        var waits: [RateDecision] = []
        var sends: [RateDecision] = []
        for _ in 0..<20 {
            waits.append(await limiter.take(.wait, for: Self.client(1)))
            sends.append(await lifted.take(.send, for: Self.client(1)))
        }

        // Assert
        #expect(waits == Array(repeating: .granted, count: 20))
        #expect(sends == Array(repeating: .granted, count: 20))
    }

    /// The table holds 64 clients; the 65th evicts the one seen longest ago, whose buckets then start full again.
    @Test func sixtyFifthClientEvictsTheLeastRecentlySeen() async {
        // Arrange
        let time = ManualTimeSource()
        let limiter = AccessRateLimiter(time: time.timeSource)
        for _ in 0..<5 {
            _ = await limiter.take(.membership, for: Self.client(0))
        }
        for byte in UInt8(1)...63 {
            await time.advance(by: .milliseconds(1))
            _ = await limiter.take(.membership, for: Self.client(byte))
        }

        // Act
        await time.advance(by: .milliseconds(1))
        _ = await limiter.take(.membership, for: Self.client(64))
        let count = await limiter.clientCount
        let evicted = await limiter.take(.membership, for: Self.client(0))

        // Assert
        #expect(count == 64)
        #expect(evicted == .granted)
    }
}
