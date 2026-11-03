import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// One root's thread summary as the store holds it.
struct StoredThreadSummary: Sendable, Equatable {
    /// The root.
    let root: EventId
    /// The summary's latest reply, absent when the store knows no reply.
    let latest: EventId?
}

/// The thread list's and the event loader's parts and oracles over a history scenario (DC 8.5, 8.8).
extension RoomHistoryScenario {
    /// A thread loader wired as the account runtime wires it (`AccountRuntime.threadLoader`), over the real
    /// coordinator and this scenario's store.
    var threadLoader: ThreadLoader {
        ThreadLoader(
            sender: net.coordinator, account: net.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: alice, payloads: NoStoredPayloads()), time: time)
    }

    /// An event loader over the same store, as a relaunched owner builds it: nothing of the first loader's memory.
    var relaunchedLoader: EventLoader {
        EventLoader(
            sender: net.coordinator, account: net.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: alice, payloads: NoStoredPayloads()), time: time)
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
            let response = try await net.server.request(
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

    /// Fabric's `GET /rooms/{roomId}/event/{eventId}` requests for each of `events`, as this scenario's proxy counted
    /// them.
    func eventRequests(for events: [EventId]) async throws -> [Int] {
        let counters = try await net.proxy.counters().requests
        return events.map { event in
            counters.filter { ($0.key.removingPercentEncoding ?? $0.key).hasSuffix("/event/\(event.rawValue)") }.values.reduce(0, +)
        }
    }
}
