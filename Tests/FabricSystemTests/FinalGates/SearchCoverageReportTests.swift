import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a fresh sign-in can search (`docs/research/search-coverage.md`, task 1's number): an app-role host signs in to the
/// deep-history account (`SearchCoverageAccount`: 14,540 messages in 34 conversations) on a tuwunel of its own, the rig's
/// clock moves ten minutes, and the account store's search coverage is read from outside the host. Then the person scrolls
/// as one does (three screens up in the two busy channels and three direct conversations) and the coverage is read again.
/// Last, one busy channel is scrolled to its start through the host's own pagination, and the same history is paged raw
/// at three page sizes, for the requests, bytes and time a history fetch costs per 10,000 messages.
///
/// A reporting suite (docs/TESTING.md rule 4): its figures are `SEARCH-COVERAGE` lines on standard output and never fail
/// a run. It fails only when the host never signs in or a conversation's coverage row never appears. Only a report run
/// runs it (`FABRIC_REPORT=1`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SearchCoverageReportTests {
    /// The conversations a person scrolls in, by the seed's index: the two busy channels and three direct ones.
    static let scrolled = [0, 1, 20, 21, 22]
    /// Screens of 30 rows each scrolled in each of them.
    static let screens = 3

    @Test
    func searchCoverageAfterFirstSignInReport() async throws {
        // Arrange
        let account = try await SearchCoverageAccount.prepare(suite: "system")
        let total = account.rooms.map(\.messages).reduce(0, +)
        let readable = account.rooms.filter { $0.kind != .encrypted }.map(\.messages).reduce(0, +)
        Self.line("account: \(account.rooms.count) conversations, \(total) messages, \(readable) in unencrypted conversations")

        try await OwnedServerProcessRig.with(variant: account.variant) { rig in
            let app = try await rig.launch(.app)
            let signedIn = try await rig.signIn(account.manifest.main, through: app)
            let store = StoreRows(file: rig.root.appending(path: "accounts/\(signedIn.key.rawValue)/store.sqlite", directoryHint: .notDirectory))

            // Act 1: the first sign-in, then ten minutes of nothing.
            try await rig.settle()
            let atRest = try Coverage.read(store, account)
            let pagesAtRest = try await Self.messagesRequests(app)
            try await rig.advance(by: .seconds(600))
            try await rig.settle()
            let afterTen = try Coverage.read(store, account)
            let pagesAfterTen = try await Self.messagesRequests(app)

            // Act 2: the person scrolls three screens up in five conversations.
            for index in Self.scrolled {
                let room = try #require(account.rooms.first { $0.index == index }).room
                _ = try await app.command(
                    "paginate", ["account": .string(signedIn.key.rawValue), "room": .string(room.rawValue), "pages": .number(JSONNumber(Self.screens)), "visibleItems": 30])
            }
            try await rig.settle()
            let scrolled = try Coverage.read(store, account)

            // Act 3: one busy channel scrolled to its start through the host's pagination.
            let deep = try #require(account.rooms.first { $0.index == 1 })
            let before = try await app.listener.counters()
            let clock = ContinuousClock()
            let started = clock.now
            var demands = 0
            for _ in 0..<40 {
                let answer = try await app.command(
                    "paginate", ["account": .string(signedIn.key.rawValue), "room": .string(deep.room.rawValue), "pages": 10, "visibleItems": 100])
                let count = try answer.member("demands").elements().count
                demands += count
                guard count == 10 else {
                    break
                }
            }
            try await rig.settle()
            let deepTook = started.duration(to: clock.now)
            let after = try await app.listener.counters()
            let deepCoverage = try Coverage.read(store, account)
            let tables = (try? store.values(
                "SELECT name || ' ' || SUM(pgsize) FROM dbstat GROUP BY name ORDER BY SUM(pgsize) DESC LIMIT 25")) ?? ["dbstat unavailable"]
            try await app.quit()

            // Act 4: the same history paged raw at three page sizes.
            var raw: [String] = []
            for limit in [50, 100, 1_000] {
                raw.append(try await Self.pageRaw(deep.room, limit: limit, as: account.manifest.main, on: rig.instance))
            }

            // Assert (a report: only that the coverage rows exist)
            #expect(atRest.rows == account.rooms.count, "every conversation has a coverage row")

            Self.line("after first sign-in, at rest: \(atRest.summary(total: total, readable: readable)); /messages requests \(pagesAtRest)")
            Self.line("after ten more minutes: \(afterTen.summary(total: total, readable: readable)); /messages requests \(pagesAfterTen)")
            Self.line("after scrolling \(Self.screens) screens in \(Self.scrolled.count) conversations: \(scrolled.summary(total: total, readable: readable))")
            for entry in afterTen.perKind(account) {
                Self.line("at ten minutes, \(entry)")
            }
            let fetchedRequests = Self.messages(after) - Self.messages(before)
            let deepIndexed = deepCoverage.indexed(of: deep.room)
            Self.line(
                "scroll to start of a \(deep.messages)-message channel: \(demands) demands, \(fetchedRequests) /messages requests, "
                    + "\(after.bytesOut - before.bytesOut) response bytes, \(deepTook), indexed \(deepIndexed), reaches start \(deepCoverage.reach(of: deep.room))")
            for line in raw {
                Self.line(line)
            }
            Self.line("store bytes by table at the end (\(deepCoverage.summary(total: total, readable: readable))):")
            for table in tables {
                Self.line("  \(table)")
            }
        }
    }

    /// One report line.
    static func line(_ text: String) {
        FileHandle.standardOutput.write(Data("SEARCH-COVERAGE \(text)\n".utf8))
    }

    /// The `/messages` requests the host's listener forwarded so far.
    static func messagesRequests(_ host: ProcessRigHost) async throws -> Int {
        messages(try await host.listener.counters())
    }

    /// The `/messages` requests in `counters`.
    static func messages(_ counters: ProxyCounters) -> Int {
        counters.operations.filter { $0.key.hasSuffix("/messages") }.values.reduce(0, +)
    }

    /// Pages `room` backward from the live end to its start with `limit`, straight at the server; one line of the
    /// requests, bytes, message events and time it took.
    static func pageRaw(_ room: RoomId, limit: Int, as user: TestAccount, on server: TuwunelInstance) async throws -> String {
        let clock = ContinuousClock()
        let started = clock.now
        var from: String?
        var requests = 0
        var bytes = 0
        var events = 0
        var largest = 0
        repeat {
            var query = ["dir": "b", "limit": String(limit)]
            if let from {
                query["from"] = from
            }
            let response = try await server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: user
            ).requiring(status: 200..<300, path: "messages")
            requests += 1
            bytes += response.body.count
            let root = try response.document().root
            let chunk = try root.member("chunk").elements()
            events += chunk.count
            largest = max(largest, chunk.count)
            from = chunk.isEmpty ? nil : try root.decodeIfPresent(String.self, at: "end")
        } while from != nil && requests < 10_000
        return "raw /messages limit \(limit): \(requests) requests, \(events) events, largest page \(largest), \(bytes) bytes, \(started.duration(to: clock.now))"
    }
}

/// The search coverage rows of the account store, read from outside the host.
private struct Coverage {
    /// Per room: indexed, pending, undecryptable, unindexable, reach code.
    let byRoom: [String: [Int64]]

    /// How many rooms have a row.
    var rows: Int { byRoom.count }

    /// Reads `search_coverage` joined to the room IDs.
    static func read(_ store: StoreRows, _ account: SearchCoverageAccount) throws -> Coverage {
        let lines = try store.values(
            """
            SELECT r.room_id || '|' || c.indexed || '|' || c.pending || '|' || c.undecryptable || '|' || c.unindexable || '|' || c.reaches_start
            FROM search_coverage AS c JOIN room_ref AS r ON r.room_nid = c.room_nid
            """)
        var byRoom: [String: [Int64]] = [:]
        for line in lines {
            let parts = line.split(separator: "|").map(String.init)
            guard parts.count == 6 else {
                continue
            }
            byRoom[parts[0]] = parts.dropFirst().compactMap { Int64($0) }
        }
        let seeded = Set(account.rooms.map(\.room.rawValue))
        return Coverage(byRoom: byRoom.filter { seeded.contains($0.key) })
    }

    /// The indexed documents of `room`.
    func indexed(of room: RoomId) -> Int64 {
        byRoom[room.rawValue]?[0] ?? 0
    }

    /// The reach code of `room` (1 gaps remain, 2 room start, 3 visibility limit).
    func reach(of room: RoomId) -> Int64 {
        byRoom[room.rawValue]?[4] ?? 0
    }

    /// The sums and shares.
    func summary(total: Int, readable: Int) -> String {
        let sums = (0..<4).map { column in byRoom.values.map { $0[column] }.reduce(0, +) }
        let reaching = byRoom.values.filter { $0[4] != 1 }.count
        return "findable \(sums[0]) of \(total) (\(Self.percent(sums[0], of: total)); \(Self.percent(sums[0], of: readable)) of the unencrypted), "
            + "pending \(sums[1]), waiting for keys \(sums[2]), unindexable \(sums[3]), conversations reaching their start \(reaching) of \(byRoom.count)"
    }

    /// `part` of `whole` as a percentage with one decimal.
    static func percent(_ part: Int64, of whole: Int) -> String {
        guard whole > 0 else {
            return "0%"
        }
        let tenths = (part * 1_000 + Int64(whole) / 2) / Int64(whole)
        return "\(tenths / 10).\(tenths % 10)%"
    }

    /// One line per kind of conversation: messages seeded, indexed, waiting for keys.
    func perKind(_ account: SearchCoverageAccount) -> [String] {
        [SeededRoomHistory.Kind.channel, .direct, .encrypted].map { kind in
            let rooms = account.rooms.filter { $0.kind == kind }
            let seeded = rooms.map(\.messages).reduce(0, +)
            let indexed = rooms.map { self.indexed(of: $0.room) }.reduce(0, +)
            let waiting = rooms.map { byRoom[$0.room.rawValue]?[2] ?? 0 }.reduce(0, +)
            let sizes = Set(rooms.map(\.messages)).sorted().map(String.init).joined(separator: "/")
            return "\(kind.rawValue) (\(rooms.count) of \(sizes) messages): seeded \(seeded), indexed \(indexed), waiting for keys \(waiting)"
        }
    }
}
