import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Message sends against a server that tells the app to slow down, through the app as it ships: the app's listener
/// answers room sends with the token bucket of a default Synapse (`rc_message`: ten in a burst, then one every five
/// seconds; 429 `M_LIMIT_EXCEEDED` with `retry_after_ms` and `Retry-After`) on its virtual clock, which the test moves.
///
/// The rule: a refused send waits what the server asked and goes again, in order, exactly once at the server; nothing
/// goes sooner than told (each refused message is refused once, so the server sees no early retry), and no message ever
/// shows a failure while it waits.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendRateLimitCapabilityTests {
    /// Synapse's default `rc_message`: one message every five seconds.
    static let messageInterval = Duration.seconds(5)
    /// Synapse's default `rc_message` burst.
    static let messageBurst = 10
    /// The room-send path the bucket counts.
    static let sendPath = #"^/_matrix/client/v3/rooms/[^/]+/send/m\.room\.message/"#

    /// Alice types twenty messages quickly. The first ten go at once; each of the other ten is refused once, waits the
    /// five seconds it was told and goes. tuwunel holds the twenty in the order typed, each once; the listener answered
    /// exactly ten 429s (an early retry would draw another); and no echo showed a failure at any step. (tuwunel's `/messages` read as Bob is
    /// what Bob is served; a single nio sync of a twenty-event burst is a limited timeline, so nio is not the reader.)
    @Test func burstOfTwentyWaitsAsToldAndArrivesInOrderOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Burst", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(
                ProxyMatch(method: .put, path: Self.sendPath), .rateLimit(interval: Self.messageInterval, burst: Self.messageBurst))
            let mark = try await app.listener.logMark()
            let typed = (1...20).map { "m\($0)" }

            // Act
            for text in typed {
                try await app.send(text)
            }
            let failures = try await app.advanceDeadlineByDeadline("the twenty sent and placed", limit: .seconds(120)) {
                (try? app.shownMessages().filter { $0.sender == alice.userID }.count) == typed.count
            }

            // Assert
            let sends = try await app.listener.finishedLog(since: mark) { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            #expect(failures.isEmpty)
            #expect(atTuwunel.map(\.body) == typed)
            #expect(sends.filter { $0.status == 429 }.count == typed.count - Self.messageBurst)
            #expect(sends.filter { $0.status == 200 }.count == typed.count)
        }
    }
}

extension CapabilityApp {
    /// Settles, then moves the clock to the composition's next deadline (a retry's, a timer's), one deadline at a time,
    /// until `done` holds, at most `limit` of clock time; returns every failure line an own message showed at any step
    /// (none while sends only wait). Stepping deadline by deadline lets a retry that goes early reach the listener at its
    /// own early instant, where the bucket still refuses it.
    func advanceDeadlineByDeadline(_ what: String, limit: Duration, until done: () -> Bool) async throws -> [String] {
        var failures: [String] = []
        var passed = Duration.zero
        while true {
            try await server.timeline.settle()
            failures += try window.timeline.displayed.compactMap { item -> String? in
                guard case .outgoing(let echo) = item.content, case .failure(let words) = SendingState.asked(echo) else {
                    return nil
                }
                return words
            }
            if done() {
                return failures
            }
            guard let next = time.nextDeadline, passed < limit else {
                throw CapabilityFailure.rested(what, report: "\(passed) passed: \(time.report)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            try await server.timeline.advance(by: step)
            passed += step
        }
    }
}
