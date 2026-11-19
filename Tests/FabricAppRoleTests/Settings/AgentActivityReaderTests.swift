import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The activity log as Settings › Agents reads it (agent access 11, DESIGN.md 3.24.13): rows of `agent.sqlite` newest
/// first a page at a time, each in words, the app named from the registry, the account by its user ID and the
/// conversation by the name the account's store gives the room its sealed detail names.
@Suite(.scratchDirectory)
struct AgentActivityReaderTests {
    /// Plans, the conversation the rows name.
    static let plans = try! RoomId("!plans:fabric.test")

    /// Sixty sends of an approved app: the first page holds the newest fifty, newest first, and says more remain; the
    /// next page, read from the oldest row shown, holds the other ten and says none remain. Each row names the app,
    /// Ava's user ID, the action, Plans by the store's name and the result. The page of another app holds nothing, and
    /// the app's section in the pane says it was last used at the newest row's time.
    @Test func pagesNewestFirstAndNamesEveryColumn() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: [
            CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .noFiles, kind: .command)
        ])
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, notAsked: [], understood: true)
        _ = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava])
        let keys = AccessKeyring(account: AgentApprovalsTests.ava, source: world.sealing)
        let detail = JSONValue.object(["conversation": .string(Self.plans.rawValue)]).encoded()
        for minute in 0..<60 {
            let record = ActivityRecord(
                client: AgentApprovalsTests.claude.key, account: AgentApprovalsTests.ava, tool: "send_message", outcome: .succeeded, operation: nil,
                at: ServerInstant(milliseconds: 1_767_000_000_000 + Int64(minute) * 60_000))
            _ = try await world.store.appendActivity(record) { seq throws(StoreFailure) in
                try keys.seal(detail, column: .activityDetail, rowKey: Array(String(seq).utf8))
            }
        }
        let reader = AgentActivityReader(agentStore: world.store, paths: world.paths, sealing: world.sealing) { account, room in
            account == AgentApprovalsTests.ava && room == Self.plans ? "Plans" : nil
        }
        let app = AgentAppsReader.hex(AgentApprovalsTests.claude.key)

        // Act
        let first = try #require(await reader.page(AgentActivityRequest(filter: app, before: .max), accounts: world.accounts))
        let oldest = try #require(first.entries.last?.id)
        let second = try #require(await reader.page(AgentActivityRequest(filter: app, before: oldest), accounts: world.accounts))
        let other = try #require(await reader.page(AgentActivityRequest(filter: String(repeating: "0", count: 32), before: .max), accounts: world.accounts))
        let apps = await AgentAppsReader(agentStore: world.store, paths: world.paths, anchor: world.anchor, sealing: world.sealing)
            .apps(for: [AgentApprovalsTests.ava], names: AgentAppsReader.names(of: world.accounts))
        let section = try #require(apps.rowsListed.first?.detail)

        // Assert
        let all = first.entries + second.entries
        #expect(first.entries.count == AgentActivityReader.pageSize)
        #expect(first.more)
        #expect(second.entries.count == 10)
        #expect(second.more == false)
        #expect(all.map(\.id) == Array((1...60).reversed()).map(Int64.init))
        #expect(all.compactMap(\.at) == all.compactMap(\.at).sorted(by: >))
        #expect(Set(all.map(\.app)) == ["Claude Code"])
        #expect(Set(all.map(\.account)) == ["@user0:fabric.test"])
        #expect(Set(all.map(\.action)) == ["Send Message"])
        #expect(Set(all.map(\.conversation)) == ["Plans"])
        #expect(Set(all.map(\.result)) == [AgentActivityWords.result(.succeeded, count: 1)])
        #expect(first.apps == [AgentActivityApp(id: app, name: "Claude Code")])
        #expect(other.entries.isEmpty)
        #expect(section.lastUsed == all.first?.at)
        #expect(section.scope == .readAndSend)
        #expect(section.accounts == ["@user0:fabric.test"])
    }

    /// A tool this build of the app was never told about, `summon_owl`, reads in the log by the title its own
    /// definition gave it, which reaches the app only through the catalog summary the agent published; a tool the
    /// summary does not list reads "Use <name>", and before any summary is published every tool does.
    @Test func aToolNewToTheAppReadsByItsTitleFromTheCatalog() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: [
            CatalogSummaryTool(name: "summon_owl", title: "Summon an Owl", classes: [.read], files: .noFiles, kind: .query)
        ])
        let silent = try await ApprovalWorld.make(publishing: nil)
        for (store, tool) in [(world.store, "summon_owl"), (world.store, "retired_tool"), (silent.store, "summon_owl")] {
            let record = ActivityRecord(
                client: AgentApprovalsTests.claude.key, account: AgentApprovalsTests.ava, tool: tool, outcome: .succeeded, operation: nil, at: nil)
            _ = try await store.appendActivity(record)
        }
        let reader = AgentActivityReader(agentStore: world.store, paths: world.paths, sealing: world.sealing) { _, _ in nil }
        let unpublished = AgentActivityReader(agentStore: silent.store, paths: silent.paths, sealing: silent.sealing) { _, _ in nil }

        // Act
        let page = try #require(await reader.page(AgentActivityRequest(filter: nil, before: .max), accounts: world.accounts))
        let before = try #require(await unpublished.page(AgentActivityRequest(filter: nil, before: .max), accounts: silent.accounts))

        // Assert
        let unnamed = { (tool: String) in AgentActivityWords.action(tool: tool, outcome: .succeeded, titles: [:]) }
        #expect(page.entries.map(\.action) == [unnamed("retired_tool"), "Summon an Owl"])
        #expect(before.entries.map(\.action) == [unnamed("summon_owl")])
        #expect(unnamed("summon_owl").contains("summon_owl"))
    }

    /// A row's detail sealed under another account's key cannot be opened: its conversation says it could not be read,
    /// never "None" as if no conversation was involved; a client with no decision yet is named from its waiting request,
    /// and the App pop-up offers only decided apps.
    @Test func unopenableDetailSaysItCouldNotBeReadAndWaitingAppsAreNamed() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: nil)
        let foreign = AccessKeyring(account: AgentApprovalsTests.bea, source: world.sealing)
        let detail = JSONValue.object(["conversation": .string(Self.plans.rawValue)]).encoded()
        let record = ActivityRecord(
            client: AgentApprovalsTests.claude.key, account: AgentApprovalsTests.ava, tool: "read_messages", outcome: .counted, operation: nil, at: nil)
        _ = try await world.store.countActivity(record, aggregate: ActivityAggregate(record, conversation: nil)) { seq throws(StoreFailure) in
            try foreign.seal(detail, column: .activityDetail, rowKey: Array(String(seq).utf8))
        }
        let reader = AgentActivityReader(agentStore: world.store, paths: world.paths, sealing: world.sealing) { _, _ in "Plans" }

        // Act
        let page = try #require(await reader.page(AgentActivityRequest(filter: nil, before: .max), accounts: world.accounts))

        // Assert
        let entry = try #require(page.entries.first)
        #expect(page.entries.count == 1)
        #expect(entry.conversation == AgentActivityCopy.couldNotRead)
        #expect(entry.app == "Claude Code")
        #expect(entry.result == AgentActivityWords.result(.counted, count: 1))
        #expect(page.apps.isEmpty)
    }

    /// A row of an app no source names: when every source of app names was read, the app was removed; when one could
    /// not be read (the registry or the waiting requests), the row says the app could not be read, never that it was
    /// removed.
    @Test func anAppNoReadNamesIsRemovedOnlyWhenEveryNameWasRead() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: nil)
        let stranger = ClientIdentity(
            code: .signed(team: TeamIdentifier("ZZZZZZZZZZ"), identifier: SigningIdentifier("org.example.stranger")), kind: .commandLineAgent,
            displayName: "Stranger", iconPath: nil)
        let record = ActivityRecord(client: stranger.key, account: AgentApprovalsTests.ava, tool: "read_messages", outcome: .counted, operation: nil, at: nil)
        try await world.store.countActivity(record, aggregate: ActivityAggregate(record, conversation: nil))
        let row = try #require(try await world.store.activity(before: .max, client: nil, limit: 1).first)
        let reader = AgentActivityReader(agentStore: world.store, paths: world.paths, sealing: world.sealing) { _, _ in nil }

        // Act
        let read = await reader.entry(of: row, apps: [:], appsRead: true, users: [:], titles: [:])
        let unread = await reader.entry(of: row, apps: [:], appsRead: false, users: [:], titles: [:])

        // Assert
        #expect(read.app == AgentActivityCopy.removedApp)
        #expect(unread.app == AgentActivityCopy.couldNotRead)
    }

    /// The words of results: a counted row says how many times only above one, and a refusal says why.
    @Test func resultsSayHowManyTimesAndWhyRefused() {
        // Arrange
        let refused = ActivityOutcome.refused(code: "client_not_approved")

        // Act
        let once = AgentActivityWords.result(.counted, count: 1)
        let thrice = AgentActivityWords.result(.counted, count: 3)
        let readOnly = AgentActivityWords.result(.refused(code: "scope_insufficient"), count: 1)
        let notApproved = AgentActivityWords.result(refused, count: 1)
        let notApprovedFour = AgentActivityWords.result(refused, count: 4)

        // Assert
        #expect(once == AgentActivityWords.result(.succeeded, count: 1))
        #expect(thrice != once)
        #expect(readOnly != notApproved)
        #expect(notApprovedFour.contains(notApproved))
    }
}

extension AgentAppsState {
    /// The rows listed, none otherwise.
    var rowsListed: [AgentAppRow] {
        guard case .listed(let rows) = self else {
            return []
        }
        return rows
    }
}
