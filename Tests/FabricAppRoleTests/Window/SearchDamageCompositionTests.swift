import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// FTS5 damage a window's query meets is repaired through the account's owner (DC 14.8, CR-W6-3), checked through the
/// production composition: the launched app's store has a search table's first leaf damaged, which no write reads, so
/// only a query can find it. The window's query fails, reports the damage through the searches `AccountSurface` built
/// (`AccountSearches` over `AccountSearchDamage`), the owner commits the rebuild request of the table family the query
/// read while the query waits, the app's drain runs that rebuild, and the same query finds again what the store holds.
///
/// A surface whose searches report to a sink that only logs (the original gap) or to any sink but the owner's commits
/// no request while the query runs and leaves the table damaged, so these tests fail.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchDamageCompositionTests {
    /// The path of the server's user directory search.
    static let userDirectoryPath = "/_matrix/client/v3/user_directory/search"

    /// The invite form's people suggestions over a damaged `people_tri` (Room Info › Invite People, DC 14.6), with the
    /// app owning the account: the suggestions are unavailable, the owner commits the directories rebuild request while
    /// the query runs, and once the app's drain rebuilt the directories (no rebuild waits and the probe finds Alice) the
    /// same text suggests Alice from the local people again.
    @Test func damagedPeopleTableMakesSuggestionsUnavailableAndTheOwnersRebuildRestoresAlice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            scene.transport.answer(.post, Self.userDirectoryPath, status: 200, body: #"{"limited":false,"results":[]}"#)
            try await Self.nameAlice(in: try RoomId("!room0:fabric.test"), of: account.key, scene: scene)
            try await SearchTableSurgery.corruptFirstLeaf(of: .peopleTrigram, account: account.key, in: scene)
        }
        await open.waitUntilOwned()
        let owner = try #require(await open.session.surface.owner.runtime())
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.perform(.roomInfo)
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)
        await open.scene.settled { info.invite(nil) }
        guard case .invite(let model) = open.window.form?.kind else {
            Issue.record("the invite form is not shown")
            await open.close()
            return
        }
        let probe = SearchProbe.people(open.scene, open.account.key)
        let before = try await probe.health()
        let commits = owner.feed.subscribeToEveryCommit()

        // Act
        model.suggestions.search("alice")
        await open.scene.settle { Self.finished(model.suggestions.state) }
        let damaged = model.suggestions.state
        let requests = commits.drain().filter(Self.requestsRebuild).count
        let repaired = await probe.repair(following: owner.feed, in: open.scene)
        model.suggestions.search("alice")
        await open.scene.settle { Self.finished(model.suggestions.state) }
        let again = model.suggestions.state
        await open.close()

        // Assert
        #expect(before == SearchHealth(requested: [], answer: .damaged))
        #expect(damaged == .unavailable)
        #expect(requests > 0)
        #expect(repaired == SearchHealth(requested: [], answer: .found(1)))
        #expect(again == .found(people: [PersonResult(user: AppScene.alice, displayName: UserText("Alice Liddell"), source: .local)], serverFailure: nil))
    }

    /// Edit › Search All Rooms over a damaged `search_fts`, with the app owning the account: the pane shows the index as
    /// damaged, the owner commits the message index rebuild request while the query runs, and once the app's drain
    /// rebuilt and re-indexed the index the same query lists the room's three messages.
    @Test func damagedMessageIndexFailsThePaneQueryAndTheOwnersRebuildListsTheThreeMessages() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, account in
            try await SearchTableSurgery.corruptFirstLeaf(of: .messages, account: account.key, in: scene)
        }
        await open.waitUntilOwned()
        let owner = try #require(await open.session.surface.owner.runtime())
        await open.scene.settled { open.window.perform(.searchAllRooms) }
        let pane = try #require(open.window.inspector.shown as? SearchPaneController)
        let probe = SearchProbe.messages(open.scene, open.account.key, open.rooms[0])
        let before = try await probe.health()
        let commits = owner.feed.subscribeToEveryCommit()

        // Act
        pane.search(for: "message")
        await open.scene.settle { Self.finished(pane.model.state) }
        let damaged = Self.isIndexDamaged(pane.model.state)
        let requests = commits.drain().filter(Self.requestsRebuild).count
        let repaired = await probe.repair(following: owner.feed, in: open.scene)
        pane.search(for: "message")
        await open.scene.settle { Self.finished(pane.model.state) }
        let hits = Self.hits(in: pane.model.state)
        await open.close()

        // Assert
        #expect(before == SearchHealth(requested: [], answer: .damaged))
        #expect(damaged)
        #expect(requests > 0)
        #expect(repaired == SearchHealth(requested: [], answer: .found(3)))
        #expect(hits == 3)
    }

    /// Gives Alice the display name "Alice Liddell" in `room` in a sync commit of its own. The join's people rows are
    /// left to the `searchIndex` job (the account's own membership changed), so this commit is the one that writes
    /// Alice's `people_tri` row inline and gives the table the leaf the surgery damages.
    static func nameAlice(in room: RoomId, of account: AccountKey, scene: AppScene) async throws {
        let member = try AppScene.event(
            #"{"event_id":"$alice-named","type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","origin_server_ts":1700000050000,"content":{"membership":"join","displayname":"Alice Liddell"}}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [member]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: AppScene.me)
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Whether `record` is a commit of the `searchVerification` job's name: the owner's rebuild request
    /// (`AccountRuntime.requestSearchRebuild`) or a chunk of that job, which only a request makes run while the app is
    /// in use.
    static func requestsRebuild(_ record: CommitRecord) -> Bool {
        guard case .job(let job, _) = record.origin else {
            return false
        }
        return job == SearchVerificationJob.name
    }

    /// Whether the people suggestions have answered.
    static func finished(_ state: PeopleSuggestions) -> Bool {
        switch state {
        case .found, .unavailable, .timedOut: true
        case .none, .searching: false
        }
    }

    /// Whether the search pane's query has answered.
    static func finished(_ state: SearchState) -> Bool {
        switch state {
        case .results, .failed: true
        case .idle, .searching: false
        }
    }

    /// Whether `state` is the failure of FTS5 damage.
    static func isIndexDamaged(_ state: SearchState) -> Bool {
        guard case .failed(_, .indexDamaged) = state else {
            return false
        }
        return true
    }

    /// The number of hits `state` lists, or nil when it lists none.
    static func hits(in state: SearchState) -> Int? {
        guard case .results(let results) = state else {
            return nil
        }
        return results.hits.count
    }
}

/// What a reader outside the app finds in the account's store: the rebuilds waiting, and what the damaged table's
/// query answers.
struct SearchHealth: Equatable {
    /// The rebuild requests waiting for the `searchVerification` job.
    let requested: Set<SearchRebuildTarget>
    /// The probe query's answer.
    let answer: SearchProbeAnswer
}

/// What a probe query answered.
enum SearchProbeAnswer: Equatable {
    /// This many results.
    case found(Int)
    /// FTS5 damage.
    case damaged
    /// Another failure, described.
    case failed(String)
}

/// The query of a test that reads the damaged table on a reader pool of its own, reporting damage nowhere, so probing
/// never requests a rebuild itself.
enum SearchProbe {
    /// People matching "alice" (`people_tri`) in the account's store.
    case people(AppScene, AccountKey)
    /// Messages matching "message" in the room (`search_fts`) in the account's store.
    case messages(AppScene, AccountKey, RoomId)

    /// The store's rebuild requests and the probe's answer now.
    @MainActor
    func health() async throws -> SearchHealth {
        switch self {
        case .people(let scene, let account):
            let readers = try scene.readers(of: account)
            let answer: SearchProbeAnswer
            do throws(StoreFailure) {
                answer = .found(try await DirectorySearch(readers: readers, damage: UnreportedDamage()).people(matching: UserText("alice"), limit: 10).count)
            } catch .corruptProjection(SearchIndex.name) {
                answer = .damaged
            } catch {
                answer = .failed("\(error)")
            }
            return SearchHealth(requested: try await Self.requested(in: readers), answer: answer)
        case .messages(let scene, let account, let room):
            let readers = try scene.readers(of: account)
            let answer: SearchProbeAnswer
            do throws(SearchFailure) {
                let query = FabricSearch.SearchQuery(text: UserText("message"), scope: .rooms(SearchRooms(single: room)), sequence: 1)
                switch try await SearchSession(readers: readers, damage: UnreportedDamage()).firstPage(query) {
                case .page(let page): answer = .found(page.hits.count)
                case .superseded: answer = .failed("superseded")
                }
            } catch .indexDamaged {
                answer = .damaged
            } catch {
                answer = .failed("\(error)")
            }
            return SearchHealth(requested: try await Self.requested(in: readers), answer: answer)
        }
    }

    /// The health once no rebuild waits and the probe finds results, read now, at every commit `feed` carries (the
    /// owner's writer feed) and at rest; `nil`, with the issue recorded, when the scene comes to rest unrepaired.
    @MainActor
    func repair(following feed: ChangeFeed, in scene: AppScene) async -> SearchHealth? {
        await scene.committed(feed: feed) { () async -> SearchHealth? in
            guard let health = try? await self.health(), Self.repaired(health) else {
                return nil
            }
            return health
        }
    }

    /// Whether no rebuild waits and the probe found something.
    private static func repaired(_ health: SearchHealth) -> Bool {
        guard health.requested.isEmpty, case .found(let count) = health.answer else {
            return false
        }
        return count > 0
    }

    /// The rebuilds `readers`' store has waiting.
    private static func requested(in readers: ReaderPool) async throws -> Set<SearchRebuildTarget> {
        try await readers.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }.value
    }
}

/// A damage sink that reports nowhere, for the probes, which must not request rebuilds themselves.
struct UnreportedDamage: SearchDamageSink {
    /// Does nothing.
    func damaged(_ target: SearchRebuildTarget) async {}
}
