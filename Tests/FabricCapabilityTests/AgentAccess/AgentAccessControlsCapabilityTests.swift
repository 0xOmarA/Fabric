import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What the person does with an approved app in Settings › Agents after approving it (agent access 4.6, 11; DESIGN.md
/// 3.24.13), driven through the app's window as the person would, with the agent and the client app as they ship (the
/// official MCP Python SDK through the shipped relay pump): the Access pop-up, Remove…, Show Activity…, Clear History…
/// and Forget All Apps…. Each effect is read where it lands: the app in the registry as the shipping app's reader
/// reads it, the client's next call answered by the agent, and the activity rows in `agent.sqlite` through the shipping
/// composition's store.
///
/// Breakage (recorded 2026-11-12): with `AgentApprovals.setScope`, `remove`, `clearActivity` and `forgetAll` writing
/// nothing and the activity page reading nothing, every test here fails at its first settle on the pane.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentAccessControlsCapabilityTests {
    /// Remove… asks first: its destructive button pressed before the alert writes nothing and the app still reads.
    /// After the alert, the app's decision and grants leave the registry and the agent deletes its stored request, so
    /// the app is gone from the pane; its next call is refused as not approved with a new request, which the pane then
    /// lists as waiting, as any unknown app's.
    @Test func removingAnAppAsksFirstThenItsNextCallIsRefused() async throws {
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
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            try await app.settle("the app's section") { agents.facts.chosenApp?.row.id == id }
            let section = try #require(agents.facts.chosenApp?.detail)
            let store = try #require(app.composition.process?.agentStore)
            let firstCode = try await store.accessRequests().map(\.fields.code.text)

            // Act
            await app.act { agents.perform(.confirm(.remove(id, name: "capability-agent"))) }
            try await app.settle("at rest") { true }
            let unasked = try await app.storedApps()
            let stillReads = try await client.call("list_accounts")
            await app.act { agents.perform(.ask(.remove(id, name: "capability-agent"))) }
            let asked = agents.facts.confirming
            await app.act { agents.perform(.confirm(.remove(id, name: "capability-agent"))) }
            try await app.settle("the app removed from the card") { agents.facts.apps.rows.allSatisfy { $0.id != id } }
            try await app.settle("the agent forgot the app's request", untilAsync: { (try? await store.accessRequests())?.isEmpty == true })
            await app.act { agents.perform(.reread) }
            try await app.settle("the pane read again") { agents.facts.apps == .listed([]) }
            let removed = try await app.storedApps()
            let refused = try await client.call("list_accounts")
            let newCode = try #require(try refused.error?.decode(String.self, at: "request_code"))
            await app.act { agents.perform(.reread) }
            try await app.settle("the new request listed") { agents.facts.apps.rows.contains { $0.request == newCode } }
            let asksAgain = agents.facts.apps.rows
            let logged = try await store.activity(before: .max, client: nil, limit: 100)

            // Assert
            #expect(section.signer == AgentsCopy.signer(team: "TESTTEAM01", identifier: "capability-agent"))
            #expect(section.scope == .readOnly)
            #expect(section.accounts == [alice.userID.rawValue])
            #expect(unasked.map(\.name) == ["capability-agent"])
            #expect(unasked.map(\.status) == [AgentsCopy.canRead])
            #expect(stillReads.errorCode == nil, "\(stillReads.text)")
            #expect(asked == .remove(id, name: "capability-agent"))
            #expect(agents.facts.confirming == nil)
            #expect(agents.facts.changeFailed == false)
            #expect(removed.isEmpty)
            #expect(refused.errorCode == "client_not_approved", "\(refused.text)")
            #expect(firstCode.count == 1)
            #expect(!firstCode.contains(newCode))
            #expect(asksAgain.map(\.status) == [AgentsCopy.waiting])
            #expect(asksAgain.map(\.name) == ["capability-agent"])
            let removal = try #require(logged.first { $0.outcome == .approval(event: "revoked", scope: nil) })
            #expect(removal.at != nil)
        }
    }

    /// The Access pop-up of an app approved at Read Only widens it to Read and Send at once: the agent lists the account
    /// so, the card says "Can read and send", and the agent sends the client's message to Bob; back at Read Only the
    /// next send is refused for its scope and Bob receives nothing more.
    @Test func accessPopUpWidensAndNarrowsTheAgentsNextCall() async throws {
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
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let readOnlySend = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "First", "wait_seconds": 0])

            // Act
            await app.act { agents.perform(.setScope(id, .readAndSend)) }
            try await app.settle("Read and Send kept") { agents.facts.apps.rows.contains { $0.id == id && $0.status == AgentsCopy.canReadAndSend } }
            let widened = try await client.call("list_accounts").content.member("accounts").elements().map { try $0.decode(String.self, at: "access") }
            let sent = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Second", "wait_seconds": 0])
            try await app.settle(
                "the widened send at tuwunel",
                untilAsync: {
                    ((try? await scenario.server.history(of: room, as: bob.account)) ?? []).contains { $0.type == "m.room.message" && $0.sender == alice.userID }
                })
            await app.act { agents.perform(.setScope(id, .readOnly)) }
            try await app.settle("Read Only kept") { agents.facts.apps.rows.contains { $0.id == id && $0.status == AgentsCopy.canRead } }
            let narrowed = try await client.call("list_accounts").content.member("accounts").elements().map { try $0.decode(String.self, at: "access") }
            let narrowedSend = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Third", "wait_seconds": 0])
            try await app.settle("the refused send at rest") { true }
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" && $0.sender == alice.userID }

            // Assert
            #expect(readOnlySend.errorCode == "scope_insufficient")
            #expect(widened == ["read_and_send"])
            #expect(sent.errorCode == nil, "\(sent.text)")
            #expect(narrowed == ["read"])
            #expect(narrowedSend.errorCode == "scope_insufficient", "\(narrowedSend.text)")
            #expect(atTuwunel.map(\.body) == ["Second"])
            #expect(agents.facts.changeFailed == false)
        }
    }

    /// Show Activity… lists what the app did, newest first: its refused first call before approval, its read of
    /// Plans and its send there, each naming the app, Alice's account, the action, the conversation by the name the
    /// room list shows and the result, and VoiceOver reads each row's columns. No row, and nothing VoiceOver reads,
    /// holds the text of a message the app read or sent. The send answers queued (no wait), so its row reads "In
    /// progress" until the agent learns it was sent and settles it to Done, which the test waits for in the store.
    @Test func activitySheetListsWhatTheAppDidWithoutMessageText() async throws {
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
            try await app.approve(client, readAndSend: true)
            _ = try await client.call("read_messages", ["conversation": .string(room.rawValue)])
            let started = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Meet at the fountain", "wait_seconds": 0])
            try await app.settle(
                "the send at tuwunel",
                untilAsync: {
                    ((try? await scenario.server.history(of: room, as: bob.account)) ?? []).contains { $0.type == "m.room.message" && $0.sender == alice.userID }
                })
            let store = try #require(app.composition.process?.agentStore)
            try await app.settle(
                "the send's row settled",
                untilAsync: {
                    ((try? await Self.actions(in: store)) ?? []).contains { $0.tool == "send_message" && $0.outcome == .succeeded }
                })
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)

            // Act
            await app.act { agents.perform(.showActivity(id)) }
            try await app.settle("the activity listed") {
                agents.facts.activity?.entries.contains { $0.action == "Send Message" } == true
            }
            let sheet = try #require(agents.facts.activity)
            let spoken = sheet.entries.map { AgentActivityCopy.spoken($0, locale: Locale(identifier: "en_US")) }

            // Assert
            let entries = sheet.entries
            let read = try #require(entries.first { $0.action == "Read Messages" })
            let send = try #require(entries.first { $0.action == "Send Message" })
            let refusal = try #require(entries.first { $0.result == AgentActivityWords.result(.refused(code: "client_not_approved"), count: 1) })
            #expect(started.errorCode == nil, "\(started.text)")
            #expect(sheet.filter == id)
            #expect(sheet.apps.map(\.id) == [id])
            #expect(sheet.apps.map(\.name) == ["capability-agent"])
            #expect(entries.map(\.id) == entries.map(\.id).sorted(by: >))
            #expect(Set(entries.map(\.app)) == ["capability-agent"])
            #expect(read.account == alice.userID.rawValue)
            #expect(read.conversation == "Plans")
            #expect(read.result == AgentActivityWords.result(.counted, count: 1))
            #expect(send.account == alice.userID.rawValue)
            #expect(send.conversation == "Plans")
            #expect(send.result == AgentActivityWords.result(.succeeded, count: 1))
            #expect(refusal.account == AgentActivityCopy.noAccount)
            #expect(refusal.action == "List Accounts")
            #expect(spoken.allSatisfy { $0.contains(AgentActivityCopy.app + ": capability-agent") })
            for text in ["Lunch at noon?", "Meet at the fountain"] {
                #expect(!entries.contains { [$0.app, $0.account, $0.action, $0.conversation, $0.result].contains { $0.contains(text) } })
                #expect(!spoken.contains { $0.contains(text) })
            }
        }
    }

    /// Clear History… in the activity sheet asks first, then the sheet empties at once and the agent deletes the
    /// rows from `agent.sqlite`; the app keeps its access. Forget All Apps… asks first, then the app leaves the
    /// registry and the card, the agent deletes its log and requests, and the app's next call is refused as not
    /// approved.
    @Test func clearHistoryAndForgetAllAppsEmptyTheLogAndEndAccess() async throws {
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
            _ = try await client.call("read_messages", ["conversation": .string(room.rawValue)])
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let store = try #require(app.composition.process?.agentStore)
            await app.act { agents.perform(.showActivity(nil)) }
            try await app.settle("the activity listed") { agents.facts.activity?.entries.isEmpty == false }
            let before = try await Self.actions(in: store)

            // Act
            await app.act { agents.perform(.ask(.clearHistory)) }
            let askedClear = agents.facts.confirming
            await app.act { agents.perform(.confirm(.clearHistory)) }
            try await app.settle("the sheet emptied") { agents.facts.activity?.rows == .listed([], more: false) }
            try await app.settle("the agent cleared its log", untilAsync: { (try? await Self.actions(in: store))?.isEmpty == true })
            await app.act { agents.perform(.closeActivity) }
            let afterClear = try await client.call("list_accounts")
            await app.act { agents.perform(.ask(.forgetAll)) }
            let askedForget = agents.facts.confirming
            await app.act { agents.perform(.confirm(.forgetAll)) }
            try await app.settle("every app forgotten") { agents.facts.apps.rows.isEmpty }
            let forgotten = try await app.storedApps()
            try await app.settle("the agent forgot its log", untilAsync: { (try? await Self.actions(in: store))?.isEmpty == true })
            let afterForget = try await client.call("list_accounts")

            // Assert
            #expect(!before.isEmpty)
            #expect(askedClear == .clearHistory)
            #expect(afterClear.errorCode == nil, "\(afterClear.text)")
            #expect(askedForget == .forgetAll)
            #expect(forgotten.isEmpty)
            #expect(afterForget.errorCode == "client_not_approved", "\(afterForget.text)")
            #expect(agents.facts.changeFailed == false)
            #expect(agents.facts.selectedRequest != id)
        }
    }

    /// What the person does to an app is in the activity sheet, by them, with its time and the access it left:
    /// approving at Read Only, widening to Read and Send and narrowing back, each "By you"; the app's refused first
    /// call, which has no account, is dated too. Clear History… leaves "History cleared" and Forget All Apps… "All apps
    /// forgotten", each dated.
    @Test func approvalsClearsAndForgetsAreInTheLogWithTheirTimes() async throws {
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
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let approved = AgentActivityWords.action(tool: nil, outcome: .approval(event: "approved", scope: .read), titles: [:])
            let widened = AgentActivityWords.action(tool: nil, outcome: .approval(event: "widened", scope: .readAndSend), titles: [:])
            let narrowed = AgentActivityWords.action(tool: nil, outcome: .approval(event: "narrowed", scope: .read), titles: [:])
            let cleared = AgentActivityWords.action(tool: nil, outcome: .historyCleared, titles: [:])
            let forgotten = AgentActivityWords.action(tool: nil, outcome: .appsForgotten, titles: [:])
            let store = try #require(app.composition.process?.agentStore)
            let logged = { (outcome: ActivityOutcome) in
                (try? await store.activity(before: .max, client: nil, limit: 100))?.contains { $0.outcome == outcome } == true
            }

            // Act
            await app.act { agents.perform(.setScope(id, .readAndSend)) }
            try await app.settle("Read and Send kept") { agents.facts.apps.rows.contains { $0.id == id && $0.status == AgentsCopy.canReadAndSend } }
            await app.act { agents.perform(.setScope(id, .readOnly)) }
            try await app.settle("Read Only kept") { agents.facts.apps.rows.contains { $0.id == id && $0.status == AgentsCopy.canRead } }
            await app.act { agents.perform(.showActivity(nil)) }
            try await app.settle("the changes listed") { agents.facts.activity?.entries.contains { $0.action == narrowed } == true }
            let changes = try #require(agents.facts.activity?.entries)
            await app.act { agents.perform(.ask(.clearHistory)) }
            await app.act { agents.perform(.confirm(.clearHistory)) }
            try await app.settle("the sheet emptied") { agents.facts.activity?.rows == .listed([], more: false) }
            try await app.settle("the agent applied the clear", untilAsync: { await logged(.historyCleared) })
            await app.act { agents.perform(.showActivity(nil)) }
            try await app.settle("History cleared listed") { agents.facts.activity?.entries.contains { $0.action == cleared } == true }
            let afterClear = try #require(agents.facts.activity?.entries)
            await app.act { agents.perform(.closeActivity) }
            await app.act { agents.perform(.ask(.forgetAll)) }
            await app.act { agents.perform(.confirm(.forgetAll)) }
            try await app.settle("every app forgotten") { agents.facts.apps.rows.isEmpty }
            try await app.settle("the agent applied the forget", untilAsync: { await logged(.appsForgotten) })
            await app.act { agents.perform(.showActivity(nil)) }
            try await app.settle("All apps forgotten listed") { agents.facts.activity?.entries.contains { $0.action == forgotten } == true }
            let afterForget = try #require(agents.facts.activity?.entries)

            // Assert
            let byYou = AgentActivityWords.result(.historyCleared, count: 1)
            let refusal = try #require(changes.first { $0.result == AgentActivityWords.result(.refused(code: "client_not_approved"), count: 1) })
            #expect(changes.filter { $0.result == byYou }.map(\.action) == [narrowed, widened, approved])
            #expect(changes.filter { $0.result == byYou }.allSatisfy { $0.app == "capability-agent" && $0.at != nil })
            #expect(refusal.account == AgentActivityCopy.noAccount)
            #expect(refusal.at != nil)
            #expect(changes.allSatisfy { $0.at != nil })
            #expect(afterClear.map(\.action) == [cleared])
            #expect(afterClear.allSatisfy { $0.at != nil && $0.app == AgentActivityCopy.allApps && $0.result == byYou })
            #expect(afterForget.map(\.action) == [forgotten])
            #expect(afterForget.allSatisfy { $0.at != nil && $0.result == byYou })
        }
    }

    /// The activity rows of `store` other than the row that records a reset of the file and the entries a clear or a
    /// forget leaves saying so.
    static func actions(in store: AgentStatusStore) async throws -> [StoredActivity] {
        try await store.activity(before: .max, client: nil, limit: 1_000).filter { ![.historyReset, .historyCleared, .appsForgotten].contains($0.outcome) }
    }
}

extension CapabilityApp {
    /// Settings › Agents, which must be open.
    var agentsPane: AgentsPaneModel {
        get throws {
            guard let settings = try window.settings else {
                throw CapabilityFailure.noSettings
            }
            return settings.panes.agents
        }
    }

    /// The apps as the shipping app's own reader reads them from the registry and `agent.sqlite` now, not as the pane
    /// last showed them.
    func storedApps() async throws -> [AgentAppRow] {
        let window = try window
        guard let reader = window.processParts?.agentApps else {
            throw CapabilityFailure.noSettings
        }
        return await reader.apps(for: [try session.surface.key]).rows
    }

    /// Chooses the card's row of the app named `name`, as a click on it does, and answers its id.
    func chooseApp(named name: String, in agents: AgentsPaneModel) throws -> String {
        guard let row = agents.facts.apps.rows.first(where: { $0.name == name && $0.request == nil }) else {
            throw CapabilityFailure.refused("no decided app named \(name) in Settings › Agents")
        }
        agents.perform(.choose(row.id))
        return row.id
    }
}
