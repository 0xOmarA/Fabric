import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Message sends against a server that tells the app to slow down, through the app as it ships: the app's listener
/// answers room sends with a token bucket shaped like Synapse's `rc_message` (one message every five seconds after a
/// burst; 429 `M_LIMIT_EXCEEDED` with `retry_after_ms` and `Retry-After`) on its virtual clock, which the test moves.
///
/// The rule: a refused send waits what the server asked and goes again, in order, exactly once at the server; nothing
/// goes sooner than told (each refused message is refused once, so the server sees no early retry), and no message ever
/// shows a failure while it waits.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendRateLimitCapabilityTests {
    /// Synapse's default `rc_message`: one message every five seconds.
    static let messageInterval = Duration.seconds(5)
    /// The bucket's burst: smaller than Synapse's ten, which only adds typing before the first wait.
    static let messageBurst = 3
    /// The room-send path the bucket counts.
    static let sendPath = #"^/_matrix/client/v3/rooms/[^/]+/send/m\.room\.message/"#

    /// Alice types five messages quickly, two over the bucket's burst of three (Synapse's interval of five seconds, a
    /// smaller burst so the test types less). The first three go at once; the fourth and the fifth are each refused once,
    /// wait the five seconds they were told and go. tuwunel holds the five in the order typed, each once; the listener
    /// answered exactly two 429s (a retry that went early would draw another); and no echo showed a failure at any step.
    /// Two waits prove what ten would: waiting as told, order kept, each once. (tuwunel's `/messages` read as Bob is what
    /// Bob is served.)
    @Test func burstOverTheLimitWaitsAsToldAndArrivesInOrderOnce() async throws {
        try await Self.burst(of: 5)
    }

    /// Types `count` messages into a room whose sends the listener limits as Synapse does, and checks what reached
    /// tuwunel and the listener.
    private static func burst(of count: Int) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob, CapabilityRoomSetup(name: "Burst", invite: [alice.userID], members: [alice]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(
                ProxyMatch(method: .put, path: Self.sendPath), .rateLimit(interval: Self.messageInterval, burst: Self.messageBurst))
            let mark = try await app.listener.logMark()
            let typed = (1...count).map { "m\($0)" }

            // Act
            for text in typed {
                try await app.send(text)
                /* The next message is typed once this one is recorded: two Returns inside one inbox write join their
                   texts (the second is put back in front of what was typed since), which is not what is under test. */
                await (try app.window.pane.composer)?.sendsSettled()
            }
            let failures = try await app.advanceDeadlineByDeadline("the \(count) sent and placed", limit: .seconds(120)) {
                (try? app.shownMessages().filter { $0.sender == alice.userID }.count) == typed.count
            }

            // Assert
            let sends = try await app.listener.finishedLog(since: mark) { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            let atTuwunel = try await scenario.server.history(of: room, as: bob).filter { $0.type == "m.room.message" }
            #expect(failures.isEmpty)
            #expect(atTuwunel.map(\.body) == typed)
            #expect(sends.filter { $0.status == 429 }.count == typed.count - Self.messageBurst)
            #expect(sends.filter { $0.status == 200 }.count == typed.count)
        }
    }

    /// A long wait: the listener lets one message through, then refuses the next with thirty seconds to wait. Three
    /// seconds into the wait (past the quiet first two) the waiting message's delivery words and the end of its
    /// VoiceOver label say the server asked Fabric to slow down, and no failure line or Try Again shows; when the thirty
    /// seconds have passed it goes by itself, once, and is placed after the first.
    @Test func longWaitSaysTheServerAskedToSlowDownAndSendsByItself() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob, CapabilityRoomSetup(name: "Slow", invite: [alice.userID], members: [alice]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(ProxyMatch(method: .put, path: Self.sendPath), .rateLimit(interval: .seconds(30), burst: 1))
            let mark = try await app.listener.logMark()
            try await app.send("first")
            try await app.send("second")
            try await app.settle("the second refused once") {
                (try? app.shownMessages().contains { $0.text == "first" }) == true && (try? app.slowedEcho()) != nil
            }

            // Act
            try await app.server.timeline.advance(by: .seconds(3))
            try await app.server.timeline.settle()
            let words = try app.slowedEcho().map { SendingState.asked($0) }
            let label = try app.echoRowLabel(of: "second")
            let failureLines = try app.window.timeline.displayed.compactMap(TimelineRowDescription.failureLineLabel(of:))
            let placed = try await app.advanceDeadlineByDeadline("the second placed by itself", limit: .seconds(60)) {
                (try? app.shownMessages().filter { $0.sender == alice.userID }.map(\.text)) == ["first", "second"]
            }

            // Assert
            let sends = try await app.listener.finishedLog(since: mark) { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            let atTuwunel = try await scenario.server.history(of: room, as: bob).filter { $0.type == "m.room.message" }
            #expect(words == .status("Sending · The server asked Fabric to slow down"))
            #expect(label?.hasSuffix("sending, the server asked Fabric to slow down") == true)
            #expect(failureLines.isEmpty)
            #expect(placed.isEmpty)
            #expect(sends.map(\.status) == [200, 429, 200])
            #expect(atTuwunel.map(\.body) == ["first", "second"])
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

    /// The echo the server is holding back for its rate limit, if one shows.
    func slowedEcho() throws -> OutgoingEchoItem? {
        try window.timeline.displayed.lazy.compactMap { item -> OutgoingEchoItem? in
            if case .outgoing(let echo) = item.content, echo.queue == .slowedByServer { echo } else { nil }
        }.first
    }

    /// The VoiceOver label of the row of the own message on its way whose body is `body`.
    func echoRowLabel(of body: String) throws -> String? {
        let timeline = try window.timeline
        guard let row = timeline.displayed.firstIndex(where: { item in
            if case .outgoing(let echo) = item.content { echo.body.map { $0.revealForDisplay() } == body } else { false }
        }), let view = timeline.table.rowView(atRow: row, makeIfNecessary: true) as? TimelineRowView
        else {
            throw CapabilityFailure.notShown("the row of \(body)")
        }
        return view.accessibilityLabel()
    }
}
