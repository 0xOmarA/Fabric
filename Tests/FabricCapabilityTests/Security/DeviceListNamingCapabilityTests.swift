import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// What a server says about a person whose profile changes, and how often the app as it ships reads their devices for
/// it, against tuwunel and Synapse with a nio peer (EI 1.14; the owner's report of 2026-11-17 06:01, his server most
/// likely Synapse). Bob shares four encrypted rooms with Alice and changes his display name, which his server writes as
/// a membership event in every room. How often the server named him in `device_lists.changed` is the rise of his
/// tracked row's dirty generation; how often the app read his devices is the number of distinct answers applied to his
/// row (`fresh_seq`), each in its own commit, seen from the change feed. Both are printed: the measurement the owner's
/// report needed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DeviceListNamingCapabilityTests {
    /// The rooms Bob shares with Alice.
    static let rooms = 4

    /// Bob renames himself once and the app shows the new name in all four rooms: his devices, which never changed, are
    /// read at most once, however often the server named him for it. The reads are counted once his list is fresh again,
    /// so every read the change asked for has been applied (a held read included, which the next batch past its minute
    /// makes). The listener dates answers from the virtual clock, so advancing it moves through the background read
    /// interval before waiting for the next sync to finish.
    @Test(arguments: HomeserverKind.allCases)
    func aProfileChangeAcrossFourRoomsReadsTheDevicesAtMostOnce(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let bob = try await peers.person(prefix: "bob")
            var created: [RoomId] = []
            for number in 0..<Self.rooms {
                created.append(try await bob.createRoom(named: "Room \(number)", encryption: .encrypted, members: [alice]))
            }
            let rooms = created
            let app = try await scenario.launchApp()
            try await app.listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            _ = try await app.signIn(alice)
            try await app.settle("Bob's device listed by the app", untilAsync: { await app.lists(bob.device, of: bob.user) })
            let readers = try app.session.surface.readers
            let user = bob.user
            let read = { () async throws -> (generation: Int64, freshSeq: Int64?, fresh: Bool) in
                try await readers.read { snapshot throws(StoreFailure) -> (generation: Int64, freshSeq: Int64?, fresh: Bool) in
                    guard case .interned(let nid) = try snapshot.lookup(user), let row = try snapshot.query(TrackedRowQuery.ofUser, nid).first else {
                        return (0, nil, false)
                    }
                    return (row.generation, row.freshSeq, row.listState == 2)
                }.value
            }
            let named = { (name: String) async -> Bool in
                let names = try? await readers.read { snapshot throws(StoreFailure) -> [UserText] in
                    var names: [UserText] = []
                    for room in rooms {
                        if case .named(let text) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                            names.append(text)
                        }
                    }
                    return names
                }.value
                return names == Array(repeating: UserText(name), count: rooms.count)
            }
            let before = try await read()
            let subscription = try app.session.surface.feed.subscribe([.trust])
            let answers = Mutex<Set<Int64>>([])
            let watcher = Task {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    if let row = try? await read(), let seq = row.freshSeq {
                        answers.withLock { _ = $0.insert(seq) }
                    }
                }
            }

            defer { watcher.cancel() }

            // Act
            let path = "/_matrix/client/v3/profile/\(user.rawValue)/displayname"
            _ = try await scenario.server.tenant.request(RawAdminRequest(method: .put, path: path, body: ["displayname": "Bob B"]), as: bob.account)
                .requiring(status: 200..<300, path: path)
            try await Self.untilServerRenames(user, to: "Bob B", in: rooms, peer: bob, server: scenario.server, reader: alice)
            try await app.settle("the new name in every room", untilAsync: { await named("Bob B") })
            try await scenario.server.timeline.advance(by: .milliseconds(DeviceTracker.restAfterAnswer))
            try await app.settle("Bob's device list fresh again", untilAsync: { try await read().fresh })
            let after = try await read()
            let reads = answers.withLock { observed in
                observed.union([after.freshSeq].compactMap { $0 }).subtracting([before.freshSeq].compactMap { $0 }).count
            }

            // Assert
            print("device lists on \(server): one profile change in \(Self.rooms) rooms named bob \(after.generation - before.generation) times; the app read his devices \(reads) times")
            #expect(reads <= 1, "Bob's devices read \(reads) times for one profile change")
        }
    }

    /// The most long polls `untilServerRenames` waits through.
    static let renamePolls = 12

    /// Returns once the server holds `name` in `user`'s membership of every room. Synapse writes those events from a
    /// background task after the profile request returned, on real time, while the app's clock is simulated: a settle
    /// that ran ahead of it passed its patience in two idle long polls whenever the Mac was busy. Each wait is the
    /// peer's own long poll at the server, which returns as soon as one of the new events is there.
    static func untilServerRenames(
        _ user: UserId, to name: String, in rooms: [RoomId], peer: SecurityPeer, server: CapabilityServer, reader: TestAccount
    ) async throws {
        var named: [String?] = []
        for _ in 0..<renamePolls {
            named = []
            for room in rooms {
                named.append(try await server.membership(of: user, in: room, as: reader)?.string("displayname"))
            }
            if named.allSatisfy({ $0 == name }) {
                return
            }
            try await peer.nio.syncOnce(timeout: .seconds(10))
        }
        throw CapabilityFailure.rested("the server's new name in every room", report: "the server holds \(named) after \(renamePolls) long polls")
    }
}

/// A tracked row as the test reads it.
private struct TrackedRow: Sendable, SQLRowDecodable {
    /// `dirty_gen`.
    let generation: Int64
    /// `fresh_seq`.
    let freshSeq: Int64?
    /// `list_state`.
    let listState: Int64

    /// Decodes `dirty_gen, fresh_seq, list_state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        generation = try row.int64(0)
        freshSeq = try row.optionalInt64(1)
        listState = try row.int64(2)
    }
}

/// One user's tracked row.
private enum TrackedRowQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// The row.
    typealias Row = TrackedRow

    /// The SQL.
    var sql: StaticString { "SELECT dirty_gen, fresh_seq, list_state FROM tracked_user WHERE user_nid = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
