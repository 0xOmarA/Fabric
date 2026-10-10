import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The thread list (DC 8.5, threads_list.yaml) against tuwunel through the fault proxy, with Bob's threads written
/// by nio: `ThreadLoader.threadList` over the real coordinator, paged with tuwunel's own `next_batch`. The
/// third-party oracle is tuwunel's `GET /v1/rooms/{roomId}/threads?include=all` read as Alice straight from the
/// server.
@Suite(.serialized, .scratchDirectory)
struct ThreadListIntegrationTests {
    /// DC 8.5 "Thread list": Bob starts 51 threads Alice never synced; the first page holds 50 roots and a
    /// `next_batch`, the second the last root and none, both asked with `include=all` and the second from the
    /// first's token. The roots come back in tuwunel's order, each stored unplaced (the room's own order places it
    /// when its pagination reaches it) and each with its thread's summary from the reply bundled in it, which is
    /// what the threads panel lists.
    @Test func threadsListBehavesAgainstTuwunel() async throws {
        try await HistoryFixture.with(suite: "w52-threads") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "threads")
            try await fixture.syncer.sync(limit: 50)
            let threads = try await fixture.bobStartsThreads(51, in: room)
            let loader = fixture.threadLoader
            let mark = try await fixture.net.proxy.log().count

            // Act
            let first = try await loader.threadList(of: room, from: nil, trace: .random())
            var second: ThreadListPage?
            if let next = first.next {
                second = try await loader.threadList(of: room, from: next, trace: .random())
            }
            let requests = try await fixture.net.proxy.finishedLog(since: mark) { $0.path.hasSuffix("/threads") }
            let server = try await fixture.serverThreadRoots(of: room)
            let roots = first.roots + (second?.roots ?? [])
            let stored = try await fixture.storedRoots(roots, in: room)
            let summaries = try await fixture.threadSummaries(of: roots)
            let fetchesById = try await fixture.fabricRequests(startingWith: "/event/")

            // Assert
            #expect(first.roots.count == 50)
            #expect(first.next != nil)
            #expect(second?.roots.count == 1)
            #expect(second.map { $0.next == nil } == true)
            #expect(roots == server)
            #expect(Set(roots) == Set(threads.map(\.root)))
            #expect(requests.map { $0.query["include"] } == ["all", "all"])
            #expect(requests.map { $0.query["from"] } == [nil, first.next?.rawValue])
            #expect(requests.allSatisfy { $0.status == 200 })
            #expect(stored == Array(repeating: .unplaced, count: 51))
            #expect(fetchesById == 0)
            let latest = Dictionary(uniqueKeysWithValues: threads.map { ($0.root, $0.reply) })
            #expect(summaries.map(\.root) == roots)
            #expect(summaries.allSatisfy { $0.latest == latest[$0.root] })
        }
    }
}

/// One thread Bob started: its root and its one reply.
struct StartedThread: Sendable {
    /// The root.
    let root: EventId
    /// The reply.
    let reply: EventId
}

/// One root's thread summary as the store holds it.
struct StoredThreadSummary: Sendable, Equatable {
    /// The root.
    let root: EventId
    /// The summary's latest reply, absent when the store knows no reply.
    let latest: EventId?
}

/// The thread list's parts and oracles over the history fixture.
extension HistoryFixture {
    /// A thread loader wired as the account runtime wires it (`AccountRuntime.threadLoader`), over the real
    /// coordinator and this fixture's store.
    var threadLoader: ThreadLoader {
        ThreadLoader(
            sender: net.coordinator, account: net.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: alice, payloads: NoStoredPayloads()), time: time)
    }

    /// Bob starts `count` threads in `room`, each a root and one reply; returns them in send order.
    func bobStartsThreads(_ count: Int, in room: RoomId) async throws -> [StartedThread] {
        var started: [StartedThread] = []
        for index in 0..<count {
            let root = try await bob.sendText("root \(index)", to: room)
            let reply = try await bob.sendThreadReply("reply \(index)", root: root, to: room)
            started.append(StartedThread(root: root, reply: reply))
        }
        return started
    }

    /// tuwunel's thread roots of `room` with `include=all`, every page, in its order, read as Alice.
    func serverThreadRoots(of room: RoomId) async throws -> [EventId] {
        var collected: [EventId] = []
        var from: String?
        repeat {
            var query = ["include": "all"]
            if let from {
                query["from"] = from
            }
            let response = try await net.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v1/rooms/\(room.rawValue)/threads", query: query), as: net.alice
            ).requiring(status: 200..<300, path: "threads")
            let root = try response.document().root
            collected += try root.member("chunk").elements().map { try $0.decode(EventId.self, at: "event_id") }
            from = try root.decodeIfPresent(String.self, at: "next_batch")
        } while from != nil
        return collected
    }

    /// Where the store holds each of `roots`, read through the event loader, which answers from the store without
    /// a request for a stored event.
    func storedRoots(_ roots: [EventId], in room: RoomId) async throws -> [LoadedPlacement?] {
        var placements: [LoadedPlacement?] = []
        for root in roots {
            guard case .stored(let loaded) = await loader.load(root, in: room, trace: .random()) else {
                placements.append(nil)
                continue
            }
            placements.append(loaded.placement)
        }
        return placements
    }

    /// The stored thread summary of each of `roots`.
    func threadSummaries(of roots: [EventId]) async throws -> [StoredThreadSummary] {
        try await read { snapshot throws(StoreFailure) in
            try roots.map { root throws(StoreFailure) in
                switch try RelationsRead.threadSummary(of: root, in: snapshot) {
                case .summary(let summary): StoredThreadSummary(root: root, latest: summary.latest)
                case .noReplies: StoredThreadSummary(root: root, latest: nil)
                }
            }
        }
    }
}
