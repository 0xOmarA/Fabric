import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The other kinds of request a person's actions make, against a server that tells the app to slow down, through the
/// app as it ships: the app's listener answers the first request of each kind with Synapse's 429 (`M_LIMIT_EXCEEDED`,
/// `retry_after_ms` and `Retry-After` of three seconds). Each request waits what it was told and goes once more by
/// itself; the server holds each effect once, and the window shows no failure at any step.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActionRateLimitCapabilityTests {
    /// The wait the 429s ask for.
    static let wait = Duration.seconds(3)

    /// Synapse's answer for a limited request.
    static var limited: ProxyFault {
        .replace(
            ReplacementResponse(
                status: 429, body: .json(["errcode": "M_LIMIT_EXCEEDED", "error": "Too Many Requests", "retry_after_ms": 3_000]),
                headers: ["Retry-After": "3"]),
            forward: .never)
    }

    /// Alice reacts to her first message, edits it and deletes her second; the first request of each is refused. Each
    /// is answered 429 once and 200 once (none goes early, none goes twice after), in the room's order, and tuwunel
    /// holds one reaction, one edit and one redaction from her.
    @Test func reactionEditAndRedactionWaitAsToldAndGoOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob, CapabilityRoomSetup(name: "Actions", invite: [alice.userID], members: [alice]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            for text in ["Lunch at noon?", "Wrong room, sorry"] {
                try await app.send(text)
                await (try app.window.pane.composer)?.sendsSettled()
            }
            try await app.settle("both messages placed") { (try? app.shownMessages().filter { $0.sender == alice.userID }.count) == 2 }
            let mine = try app.shownMessages().filter { $0.sender == alice.userID }.map(\.event)
            for path in [#"/send/m\.reaction/"#, #"/send/m\.room\.message/"#, #"/redact/"#] {
                _ = try await app.listener.addRule(ProxyMatch(method: .put, path: path), Self.limited, times: 1)
            }
            let mark = try await app.listener.logMark()

            app.prompts.reaction = RecentReactions.list(of: []).first

            // Act
            try await app.perform(.react, on: mine[0])
            try await app.perform(.edit, on: mine[0])
            try await app.settle("the edit field in the message's row") { (try? app.window.pane.inlineEditor) != nil }
            try await app.saveEdit("Lunch at one?")
            try await app.perform(.delete, on: mine[1])
            let failures = try await app.advanceDeadlineByDeadline("the three actions at the server", limit: .seconds(60), untilAsync: {
                let done = (try? await app.listener.finishedLog(since: mark) { $0.path.contains("/redact/") && $0.status == 200 }) ?? []
                return !done.isEmpty
            })

            // Assert
            let log = try await app.listener.finishedLog(since: mark) { entry in
                entry.method == "PUT" && ["/send/m.reaction/", "/send/m.room.message/", "/redact/"].contains { entry.path.contains($0) }
            }
            let statuses = { (part: String) in log.filter { $0.path.contains(part) }.map(\.status) }
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob).filter { $0.sender == alice.userID }
            #expect(failures.isEmpty)
            #expect(statuses("/send/m.reaction/") == [429, 200])
            #expect(statuses("/send/m.room.message/") == [429, 200])
            #expect(statuses("/redact/") == [429, 200])
            #expect(log.map { $0.path.contains("/redact/") ? "redact" : $0.path.contains("m.reaction") ? "react" : "edit" } == ["react", "react", "edit", "edit", "redact", "redact"])
            #expect(atTuwunel.filter { $0.type == "m.reaction" }.count == 1)
            #expect(atTuwunel.filter { $0.relation?.type == "m.replace" }.map(\.newBody) == ["Lunch at one?"])
            #expect(atTuwunel.filter { $0.type == "m.room.redaction" }.map(\.redacts) == [mine[1]])
        }
    }

    /// A display-name change refused once waits and goes once more by itself, and the server holds the new name within
    /// fifteen seconds. (That it goes no sooner than told is the coordinator's admission, which every kind passes:
    /// `AdmissionTests`.)
    @Test func displayNameChangeWaitsAsToldAndGoesOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("the name field offered") { form.facts.nameEditable }
            _ = try await app.listener.addRule(ProxyMatch(method: .put, path: "^/_matrix/client/v3/profile/[^/]+/displayname$"), Self.limited, times: 1)

            // Act
            await app.perform(.setName("Ada Byron"), on: form)
            var atServer = false
            for _ in 1...15 where !atServer {
                try await app.server.timeline.advance(by: .seconds(1))
                try await app.server.timeline.settle()
                atServer = try await scenario.server.profile(of: alice.userID, as: alice).displayName == "Ada Byron"
            }

            // Assert
            let names = try await app.listener.finishedLog { $0.path.hasSuffix("/displayname") && $0.method == "PUT" }.map(\.status)
            #expect(atServer)
            #expect(names == [429, 200])
            #expect(form.facts.displayName == "Ada Byron")
        }
    }
}

extension CapabilityApp {
    /// `advanceDeadlineByDeadline(_:limit:until:)` for a condition that reads the server or the listener.
    func advanceDeadlineByDeadline(_ what: String, limit: Duration, untilAsync done: () async -> Bool) async throws -> [String] {
        var failures: [String] = []
        var passed = Duration.zero
        while true {
            try await server.timeline.settle()
            failures += try window.timeline.displayed.compactMap(TimelineRowDescription.failureLineLabel(of:))
            if await done() {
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
