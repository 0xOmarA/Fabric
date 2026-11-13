import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The two push options of Settings › Agents (agent access 4.2, 8.7, 16) driven through the app's pane as the person
/// would, with the agent and the client apps as they ship (the official MCP Python SDK through the shipped relay pump,
/// one connection of Claude Code started with `--claude-channel`): only Claude Code's section offers them, both off at
/// first; turning "Push events into Claude Code sessions" on reaches the running session at bob's next mention, and
/// turning it off stops the next one. What the client was pushed is read from what the SDK received.
///
/// Breakage (recorded 2026-11-13): with `AgentApprovals.setPushes` writing nothing, the section never shows the option
/// on and no mention is pushed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentPushOptionsCapabilityTests {
    /// Claude Code's section shows both push options off and another app's shows none; with the first option on, bob's
    /// mention of Alice in Plans reaches Claude Code's live-events connection as Fabric's line naming Alice's account,
    /// with no names or text; with it off again, bob's next mention is not pushed.
    @Test func pushOptionTurnsTheChannelOnAndOffInTheRunningSession() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let later = try await bob.createRoom(named: "Notes", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let claude = try await scenario.connectClient(to: agent, as: "com.anthropic.claude-code")
            try await app.approve(claude, readAndSend: false)
            let other = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(other, readAndSend: false)
            let agents = try app.agentsPane
            _ = try app.chooseApp(named: "capability-agent", in: agents)
            try await app.settle("the other app's section") { agents.facts.chosenApp?.row.name == "capability-agent" }
            let otherSection = agents.facts.chosenApp?.detail
            let id = try app.chooseApp(named: claude.identity, in: agents)
            try await app.settle("Claude Code's section") { agents.facts.chosenApp?.row.id == id }
            let before = agents.facts.chosenApp?.detail.pushes
            let live = try await scenario.connectClient(to: agent, as: "com.anthropic.claude-code", channel: true)
            let plans = Self.conversation(room, of: alice.userID)
            let notes = Self.conversation(later, of: alice.userID)
            try await live.peer.subscribe([plans, notes])

            // Act
            await app.act { agents.perform(.setPushes(id, .referencesOnly)) }
            try await app.settle("the push option on") { agents.facts.chosenApp?.detail.pushes == .referencesOnly }
            let onMark = try await live.peer.noticeMark()
            _ = try await bob.sendMention(of: alice.userID, named: "alice", saying: "while pushes are on", to: room)
            let whileOn = try await Self.pushes(on: live, from: onMark, until: plans, settling: app)
            await app.act { agents.perform(.setPushes(id, .off)) }
            try await app.settle("the push option off") { agents.facts.chosenApp?.detail.pushes == .off }
            let offMark = try await live.peer.noticeMark()
            _ = try await bob.sendMention(of: alice.userID, named: "alice", saying: "while pushes are off", to: later)
            let whileOff = try await Self.pushes(on: live, from: offMark, until: notes, settling: app)

            // Assert
            #expect(otherSection?.pushes == nil)
            #expect(before == .off)
            #expect(whileOn.count == 1)
            #expect(
                try whileOn.first?.decode(String.self, at: "content")
                    == "Fabric: someone mentioned \(alice.userID.rawValue). Call wait_for_events with the cursor in this push, or read_messages with the conversation in it.")
            #expect(try whileOn.first?.member("meta").decode(String.self, at: "kind") == "mention")
            #expect(whileOff.isEmpty)
            #expect(agents.facts.changeFailed == false)
        }
    }

    /// The `notifications/claude/channel` messages `client` received from line `mark` up to its first update of
    /// `fence` (each step fences on a room no earlier update named, so no update window folds it), which the agent
    /// writes after the same event's push; `app` settles, moving the clocks deadline by deadline, until it arrived.
    private static func pushes(on client: CapabilityMCPClient, from mark: Int, until fence: String, settling app: CapabilityApp) async throws -> [JSONView] {
        try await app.settle("the update of \(fence) on the live-events connection", untilAsync: {
            ((try? await Self.lines(of: client, from: mark)) ?? []).contains { Self.updates(fence, $0) }
        })
        let lines = try await Self.lines(of: client, from: mark)
        guard let end = lines.firstIndex(where: { Self.updates(fence, $0) }) else {
            return []
        }
        return lines.prefix(end).compactMap { line in
            guard (try? line.decode(String.self, at: "method")) == "notifications/claude/channel" else {
                return nil
            }
            return try? line.member("message").member("params")
        }
    }

    /// Every line the server wrote to `client` from `mark` on, as `{method, message}`.
    private static func lines(of client: CapabilityMCPClient, from mark: Int) async throws -> [JSONView] {
        try await client.peer.peer.send("server_lines", ["from": .number(JSONNumber(mark))]).member("lines").elements()
    }

    /// Whether `line` is a `resources/updated` of `uri`.
    private static func updates(_ uri: String, _ line: JSONView) -> Bool {
        (try? line.decode(String.self, at: "method")) == "notifications/resources/updated"
            && (try? line.member("message").member("params").decode(String.self, at: "uri")) == uri
    }

    /// The canonical URI of `room`'s conversation resource on `account`.
    private static func conversation(_ room: RoomId, of account: UserId) -> String {
        "fabric://account/\(encoded(account.rawValue))/conversation/\(encoded(room.rawValue))"
    }

    /// `text` with every character outside RFC 3986's unreserved set percent-encoded, as Fabric's URIs are.
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))
            ?? text
    }
}
