import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Agent access through the app and the agent as they ship (PLAN W15.2; trace row CAP-agent-access; agent access 4.4,
/// 4.5, 15): the app composed from its composition root signs Alice in through its sign-in form, registers the agent,
/// and launchd starts the agent composed from its own root on the same Mac; a client app, the official MCP Python SDK,
/// reaches the agent through the shipped relay pump and is approved by Alice in Settings › Agents, the only place a
/// grant is made. Bob is a nio client of the same server. Each test names its capability first, so the trace table maps
/// it.
///
/// The pattern of the capability tests holds: the world is set up straight at tuwunel, the app is driven only through
/// its window (sign-in, Settings › Agents' approval sheet) and the agent only through MCP, and every effect is read
/// where another user sees it (nio's own sync, tuwunel as Bob) or, for what reaches the agent, compared with what nio
/// sent and tuwunel holds. A command tool is called with `wait_seconds: 0`, the app and agent are settled with the
/// server's listener, and the operation is read with `get_operation`, so nothing waits on time.
///
/// Breakage (recorded 2026-11-09): with agent access unwired from the agent's composition root (`AgentRole.run` no
/// longer runs the `agent.access` companion), every test here fails: the client's first call is never answered and
/// the SDK gives up on it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentAccessCapabilityTests {
    /// A client's first call is refused as not approved with its request's code, and nothing reaches the server; Settings
    /// › Agents lists the request as waiting, its approval sheet names the measured client, starts at Read Only with
    /// Alice's account checked and keeps Allow off until "I understand"; after Allow at Read Only with encrypted
    /// conversations left out, the client sees Alice's account read-only without encrypted conversations, reads Bob's
    /// message, its send is refused for its scope, and neither tuwunel nor nio ever holds a message of Alice's. The sheet's
    /// lines are the measured signer and the name the SDK declares for itself ("mcp"), shown as what the client calls
    /// itself, and its sentences are the ones the running agent's catalog generates for today's tools (agent access 4.5).
    @Test func grantsAndConsentInSettingsLetTheAgentReadAndRefuseItsSendAtReadOnly() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let asked = try await bob.sendText("Lunch at noon?", to: room)
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownMessages().contains { $0.event == asked }) == true }
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")

            // Act
            let refused = try await client.call("read_messages", ["conversation": .string(room.rawValue)])
            let code = try #require(try refused.error?.decode(String.self, at: "request_code"))
            let agents = try await app.agentsPane(onRequest: code)
            let waiting = agents.facts.apps
            await app.act { agents.perform(.review(code)) }
            try await app.settle("the approval sheet") { agents.facts.approval != nil }
            let sheet = try #require(agents.facts.approval)
            var choice = sheet.initialChoice
            let allowedBeforeUnderstanding = choice.canAllow(sheet)
            choice.understood = true
            choice.includeEncrypted = false
            await app.act { agents.perform(.allow(code, choice)) }
            try await app.settle("the approval written") { agents.facts.approval == nil && agents.facts.apps != waiting && agents.facts.pendingRequests == 0 }
            let granted = try await client.call("list_accounts").content.member("accounts").elements()
            let read = try await client.call("read_messages", ["conversation": .string(room.rawValue)])
            let send = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Yes", "wait_seconds": 0])
            try await app.settle("the refused send at rest") { true }
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let atNio = try await bob.messages(in: room)
            let shownApps = agents.facts.apps

            // Assert
            #expect(refused.errorCode == "client_not_approved")
            #expect(waiting == .listed([AgentAppRow(id: code, name: "capability-agent", status: AgentsCopy.waiting, request: code)]))
            #expect(sheet.title == AgentsCopy.approvalTitle("capability-agent"))
            #expect(sheet.lines == ["Signed by TESTTEAM01 \u{00B7} capability-agent", "Calls itself \u{201C}mcp\u{201D}."])
            #expect(sheet.accounts.map(\.name) == [alice.userID.rawValue])
            #expect(sheet.needsAcknowledgement)
            #expect(sheet.initialChoice.readAndSend == false)
            #expect(sheet.readOnlySentence == "Can read your conversations and messages and wait for new ones.")
            #expect(
                sheet.readAndSendSentence
                    == "Can read your conversations and messages and wait for new ones. Can also send messages and files and start conversations, "
                    + "join and leave conversations and answer invitations, change your name and picture, and rename conversations and change their "
                    + "topic and picture.")
            #expect(allowedBeforeUnderstanding == false)
            #expect(try granted.map { try $0.decode(UserId.self, at: "id") } == [alice.userID])
            #expect(try granted.map { try $0.decode(String.self, at: "access") } == ["read"])
            #expect(try granted.map { try $0.decode(String.self, at: "encrypted_conversations") } == ["excluded"])
            #expect(try read.content.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [asked])
            #expect(send.errorCode == "scope_insufficient")
            #expect(atTuwunel.map(\.sender) == [bob.user])
            #expect(atNio.map(\.sender) == [bob.user])
            #expect(shownApps.rows.map(\.name) == ["capability-agent"])
            #expect(shownApps.rows.map(\.status) == [AgentsCopy.canRead])
        }
    }

    /// Without the notice (no notification permission, or the notice is gone, agent access 4.4 step 7), Alice opens
    /// Settings › Agents herself: the request waits in the card with nothing chosen and no Review…; she chooses its row,
    /// which offers Review… for it, opens the approval sheet from there and allows Read Only, and the client then reads
    /// Bob's message.
    @Test func approvingFromTheAgentsPaneAloneLetsTheClientRead() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let asked = try await bob.sendText("Lunch at noon?", to: room)
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownMessages().contains { $0.event == asked }) == true }
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            let refused = try await client.call("read_messages", ["conversation": .string(room.rawValue)])
            let code = try #require(try refused.error?.decode(String.self, at: "request_code"))
            let agents = try await app.agentsPaneWithoutNotice(listing: code)
            let opened = agents.facts
            let waiting = try #require(opened.apps.rows.first { $0.request == code })

            // Act
            await app.act { agents.perform(.choose(waiting.id)) }
            try await app.settle("the request chosen") { agents.facts.selectedRequest == waiting.id }
            let offered = agents.facts.apps.rows.first { $0.id == agents.facts.selectedRequest }?.review
            let review = try #require(offered)
            await app.act { agents.perform(review) }
            try await app.settle("the approval sheet") { agents.facts.approval?.code == code }
            let sheet = try #require(agents.facts.approval)
            var choice = sheet.initialChoice
            choice.understood = true
            await app.act { agents.perform(.allow(code, choice)) }
            try await app.settle("the approval written") { agents.facts.approval == nil && agents.facts.pendingRequests == 0 }
            let read = try await client.call("read_messages", ["conversation": .string(room.rawValue)])

            // Assert
            #expect(opened.selectedRequest == nil)
            #expect(waiting.review == .review(code))
            #expect(offered == .review(code))
            #expect(agents.facts.apps.rows.map(\.status) == [AgentsCopy.canRead])
            #expect(try read.content.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [asked])
        }
    }

    /// An approved client reads the room's messages: the events, senders and texts nio sent, in tuwunel's order, under
    /// the room's name.
    @Test func readingConversationsReturnsTheMessagesNioSentAsTuwunelHoldsThem() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let first = try await bob.sendText("Lunch at noon?", to: room)
            let second = try await bob.sendText("At the usual place", to: room)
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's messages in Alice's timeline") { (try? app.shownMessages().map(\.event)) == [first, second] }
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)

            // Act
            let page = try await client.call("read_messages", ["conversation": .string(room.rawValue), "limit": 10]).content
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let atNio = try await bob.messages(in: room)

            // Assert
            let messages = try page.member("messages").elements()
            #expect(try page.member("conversation").decode(String.self, at: "name") == "Plans")
            #expect(try messages.map { try $0.decode(EventId.self, at: "id") } == atTuwunel.map(\.event))
            #expect(try messages.map { try $0.decode(UserId.self, at: "sender") } == [bob.user, bob.user])
            #expect(try messages.map { try $0.decode(String.self, at: "text") } == ["Lunch at noon?", "At the usual place"])
            #expect(atNio.map(\.event) == [first, second])
            #expect(atTuwunel.map(\.event) == [first, second])
        }
    }

    /// A wait started before Bob writes, with a cursor taken before it and a timeout of 30 s, parks in the agent; Bob's
    /// message wakes it, and it returns that message once as a `message` event of the room under the event nio sent and
    /// tuwunel holds, after the coalescing and gather windows, well before its timeout; a wait after the new cursor
    /// returns nothing. The wait is read only once the agent has answered it, so nothing waits on time: its deadline and
    /// windows are timers on the Mac's clock, which only the settles move.
    @Test func waitingForEventsReturnsTheMessageNioSentOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)
            let start = try await client.call("wait_for_events", ["timeout_seconds": 0]).content
            let cursor = try start.decode(String.self, at: "cursor")
            let began = app.time.continuous.now

            // Act
            let pending = try await client.start("wait_for_events", ["after": .string(cursor), "timeout_seconds": 30])
            _ = try await client.call("list_accounts")
            try await app.settle("the wait parked in the agent") { agent.callsRunning == 1 }
            let parkedBeforeBob = agent.callsRunning
            let sent = try await bob.sendText("Wake up", to: room)
            try await app.settle("the wait answered") { agent.callsRunning == 0 }
            let waited = app.time.continuous.now.offset - began.offset
            let woken = try await client.finish(pending).content
            let again = try await client.call(
                "wait_for_events", ["after": .string(try woken.decode(String.self, at: "cursor")), "timeout_seconds": 0]
            ).content
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }

            // Assert
            let events = try woken.member("events").elements()
            #expect(try woken.decode(String.self, at: "outcome") == "events")
            #expect(try events.map { try $0.decode(String.self, at: "kind") } == ["message"])
            #expect(try events.map { try $0.decode(EventId.self, at: "event_id") } == [sent])
            #expect(try events.map { try $0.member("sender").decode(UserId.self, at: "id") } == [bob.user])
            #expect(try events.map { try $0.member("conversation").decode(RoomId.self, at: "id") } == [room])
            #expect(try events.map { try $0.member("message").decode(String.self, at: "text_preview") } == ["Wake up"])
            #expect(atTuwunel.map(\.event) == [sent])
            let shownAgain = String(decoding: try again.value().encoded(), as: UTF8.self)
            let shownWoken = String(decoding: try woken.value().encoded(), as: UTF8.self)
            #expect(try again.member("events").elements().isEmpty, "first: \(shownWoken) again: \(shownAgain)")
            #expect(parkedBeforeBob == 1)
            #expect(waited < .seconds(30), "the wait ended at its timeout, not at Bob's message: \(waited)")
        }
    }

    /// A wait started before Bob writes, with a cursor taken before it and a timeout of 30 s, parks in the agent; Bob's
    /// message wakes it, and it returns that message once as a `message` event of the room under the event nio sent and
    /// tuwunel holds, after the coalescing and gather windows, well before its timeout; a wait after the new cursor
    /// returns nothing. The wait is read only once the agent has answered it, so nothing waits on time: its deadline and
    /// windows are timers on the Mac's clock, which only the settles move.
    @Test func waitingForEventsReturnsTheMessageNioSentOnce() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)
            let start = try await client.call("wait_for_events", ["timeout_seconds": 0]).content
            let cursor = try start.decode(String.self, at: "cursor")
            let began = app.time.continuous.now

            // Act
            let pending = try await client.start("wait_for_events", ["after": .string(cursor), "timeout_seconds": 30])
            _ = try await client.call("list_accounts")
            try await app.settle("the wait parked in the agent") { agent.callsRunning == 1 }
            let parkedBeforeBob = agent.callsRunning
            let sent = try await bob.sendText("Wake up", to: room)
            try await app.settle("the wait answered") { agent.callsRunning == 0 }
            let waited = app.time.continuous.now.offset - began.offset
            let woken = try await client.finish(pending).content
            let again = try await client.call(
                "wait_for_events", ["after": .string(try woken.decode(String.self, at: "cursor")), "timeout_seconds": 0]
            ).content
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }

            // Assert
            let events = try woken.member("events").elements()
            #expect(try woken.decode(String.self, at: "outcome") == "events")
            #expect(try events.map { try $0.decode(String.self, at: "kind") } == ["message"])
            #expect(try events.map { try $0.decode(EventId.self, at: "event_id") } == [sent])
            #expect(try events.map { try $0.member("sender").decode(UserId.self, at: "id") } == [bob.user])
            #expect(try events.map { try $0.member("conversation").decode(RoomId.self, at: "id") } == [room])
            #expect(try events.map { try $0.member("message").decode(String.self, at: "text_preview") } == ["Wake up"])
            #expect(atTuwunel.map(\.event) == [sent])
            let shownAgain = String(decoding: try again.value().encoded(), as: UTF8.self)
            let shownWoken = String(decoding: try woken.value().encoded(), as: UTF8.self)
            #expect(try again.member("events").elements().isEmpty, "first: \(shownWoken) again: \(shownAgain)")
            #expect(parkedBeforeBob == 1)
            #expect(waited < .seconds(30), "the wait ended at its timeout, not at Bob's message: \(waited)")
        }
    }

    /// An approved client sends Markdown into the room: the operation succeeds with the event tuwunel holds as Alice's
    /// message, its plain body the text without the markup and its formatted body the HTML, nio delivers the same event
    /// to Bob, and Alice's own timeline shows it.
    @Test func sendingFromTheAgentReachesNioAndTuwunelAsAlicesMessage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: true)

            // Act
            let started = try await client.call(
                "send_message", ["conversation": .string(room.rawValue), "markdown": "On my **way**", "wait_seconds": 0]
            ).content
            let operation = try started.decode(String.self, at: "operation")
            try await app.settle(
                "Alice's message at tuwunel and placed in her timeline",
                untilAsync: {
                    let history = (try? await scenario.server.history(of: room, as: bob.account)) ?? []
                    guard let sent = history.first(where: { $0.type == "m.room.message" && $0.sender == alice.userID }) else {
                        return false
                    }
                    return (try? app.shownMessages().contains { $0.event == sent.event }) == true
                })
            let report = try await client.call("get_operation", ["operation": .string(operation)]).content
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let atNio = try await bob.messages(in: room).filter { $0.sender == alice.userID }
            let shown = try app.shownMessages().filter { $0.sender == alice.userID }
            let event = try report.member("outcome").decode(EventId.self, at: "event_id")
            let formatted = try await scenario.server.formattedBody(of: event, in: room, as: bob.account)

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(atTuwunel.map(\.event) == [event])
            #expect(atTuwunel.map(\.sender) == [alice.userID])
            #expect(atTuwunel.map(\.body) == ["On my way"])
            #expect(formatted == "On my <strong>way</strong>")
            #expect(atNio.map(\.event) == [event])
            #expect(atNio.map(\.body) == ["On my way"])
            #expect(shown.map(\.event) == [event])
        }
    }

    /// An approved client joins a room Bob invited Alice to: it asks first, as a new approval does by default, so the call
    /// answers waiting for approval, Settings › Agents' ask card shows it and tuwunel still holds Alice invited; once
    /// Allow is pressed there the operation succeeds with Alice joined, tuwunel holds her membership as `join`, nio sees
    /// her join event, and the app lists the room as joined.
    @Test func joiningFromTheAgentJoinsAliceAtTuwunelAndNio() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.nio.createRoom(name: "Launch", invite: [alice.userID])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            let session = try app.session
            try await app.settle("the invitation in Alice's list") { session.listModel.content.items.contains { $0.id == room } }
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: true)
            let before = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)?.string("membership")

            // Act
            let started = try await client.call("join_conversation", ["conversation": .string(room.rawValue), "wait_seconds": 0]).content
            let operation = try started.decode(String.self, at: "operation")
            let agents = try app.agentsPane
            await app.act { agents.perform(.reread) }
            try await app.settle("the ask in Settings › Agents") { !agents.facts.steps.isEmpty }
            let beforeYes = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)?.string("membership")
            let asked = try #require(agents.facts.steps.first)
            await app.act { agents.perform(.answerStep(asked.id, account: asked.account, allow: true)) }
            try await app.settle("Alice's join in her list") {
                session.listModel.content.items.contains { $0.id == room && $0.section != .invites }
            }
            let report = try await client.call("get_operation", ["operation": .string(operation)]).content
            let after = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)?.string("membership")
            let atNio = try await bob.memberships(of: alice.userID, in: room)

            // Assert
            #expect(before == "invite")
            #expect(try started.decode(String.self, at: "state") == "waiting")
            #expect(try started.member("approval").decode(String.self, at: "state") == "waiting_for_approval")
            #expect(asked.sentence == "capability-agent wants to join a conversation for you.")
            #expect(beforeYes == "invite")
            let shown = String(decoding: try report.value().encoded(), as: UTF8.self)
            #expect(try report.decode(String.self, at: "state") == "succeeded", "\(shown)")
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "joined", "\(shown)")
            #expect(after == "join")
            #expect(atNio.last == "join")
        }
    }
}
