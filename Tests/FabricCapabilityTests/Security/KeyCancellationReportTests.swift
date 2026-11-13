import FabricAppRole
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The key request cancellations a batch of late keys makes, measured at the server (the owner's Mac sent about 190
/// `sendToDevice` in eight seconds after a backup restore, 2026-11-13): the app as it ships signs in as Alice, whose
/// phone (a vodozemac device, cross-signed) it can ask for keys; Bob sends 60 messages in 60 Megolm sessions whose keys
/// the Mac does not get, so it asks the phone for each; then Bob sends all 60 keys at once over Olm, and every request
/// owes a cancellation. Synapse's `device_inbox` (`observe_device_inbox.py`) shows when each request and each
/// cancellation was stored. Times are wall plus the virtual time the app waited on its own timers (`WallVirtual`).
///
/// A report suite (`.reportRun`): it fails only when the requests or the cancellations never all arrive; it prints
/// `key-cancellations:` and writes `key-cancellations.json` in `FABRIC_REPORT_DIR`.
@MainActor
@Suite(.serialized, .scratchDirectory, .reportRun)
struct KeyCancellationReportTests {
    /// The unreadable sessions: 60, or `FABRIC_KEY_CANCEL_COUNT` (a restore of a few hundred keys).
    static let count = ProcessInfo.processInfo.environment["FABRIC_KEY_CANCEL_COUNT"].flatMap(Int.init) ?? 60
    /// The rooms they are spread over, in turn: one, or `FABRIC_KEY_CANCEL_ROOMS` (the app holds about 50 of a room's
    /// latest events once it is opened, and asks only for the sessions of events it holds).
    static let rooms = ProcessInfo.processInfo.environment["FABRIC_KEY_CANCEL_ROOMS"].flatMap(Int.init) ?? 1

    @Test func lateKeysForSixtySentRequestsAreCancelledAtABoundedPace() async throws {
        // Arrange
        let instance = try await SynapseInstance.start()
        let server = try CapabilityServer.open(test: #function, file: #fileID, on: instance)
        let report = ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"].map {
            URL(filePath: $0, directoryHint: .isDirectory).appending(path: "key-cancellations.json")
        }

        // Act
        let outcome: Result<Void, any Error>
        do {
            try await record(instance: instance, server: server, into: report)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await instance.stop()

        // Assert
        try outcome.get()
    }

    /// Runs the scenario, prints the figures and writes them to `report` when there is one.
    private func record(instance: SynapseInstance, server: CapabilityServer, into report: URL?) async throws {
        let alice = try await instance.registerUser(prefix: "alice")
        let bob = try await instance.registerUser(prefix: "bob")
        let folder = try TestScratch.newFolder(named: "late-keys")
        let state = folder.appending(path: "state.json", directoryHint: .notDirectory)
        try await Self.peer(
            ["setup", "--homeserver", instance.baseURL.absoluteString, "--alice", alice.userID.rawValue, "--alice-password", alice.password,
             "--bob", bob.userID.rawValue, "--bob-password", bob.password, "--count", String(Self.count), "--rooms", String(Self.rooms), "--state", state.path(percentEncoded: false)],
            log: folder.appending(path: "setup.log"))
        let observer = try InboxObserver.start(
            database: instance.databaseDirectory.appending(path: "homeserver.db", directoryHint: .notDirectory), sender: alice.userID,
            folder: try TestScratch.newFolder(named: "inbox"))
        let outcome: Result<[String: Any], any Error>
        do {
            var figures: [String: Any] = [:]
            try await CapabilityScenario.run(server: server) { scenario in
                let app = try await scenario.launchApp()
                let clock = WallVirtual(app: app)
                _ = try await app.signIn(alice)
                let session = try app.session
                try await app.settle("the late-keys rooms listed") { session.listModel.content.items.count >= Self.rooms }
                let rooms = session.listModel.content.items.map(\.id)
                for room in rooms {
                    try await app.open(room)
                }
                let sessions = try Self.stateSessions(state)
                try await app.advanceInChunks(clock: clock, phase: "requests") {
                    let states = try await Self.requestStates(sessions, app: app)
                    return (states["pending", default: 0] == 0 && states["sent", default: 0] > 0, states)
                }
                let requests = Set(observer.lines().filter { $0.action == "request" }.compactMap(\.request))
                figures["requests_sent"] = requests.count
                var held: [Int64] = []
                for room in rooms {
                    held.append(try await app.storedEvents(of: room).messages)
                }
                figures["messages_held_per_room_before_delivery"] = held
                figures["app_store_before_delivery"] = try await Self.storeReading(sessions, app: app)
                let delivered = clock.now
                try await Self.peer(
                    ["deliver", "--homeserver", instance.baseURL.absoluteString, "--state", state.path(percentEncoded: false)],
                    log: folder.appending(path: "deliver.log"))
                try await app.advanceInChunks(clock: clock, phase: "cancellations") {
                    let states = try await Self.requestStates(sessions, app: app)
                    return (states["cancelling", default: 0] == 0 && states["fulfilled", default: 0] > 0, states)
                }
                var first: [String: Double] = [:]
                for line in observer.lines() where line.action == "request_cancellation" {
                    guard let request = line.request, first[request] == nil else { continue }
                    first[request] = line.time
                }
                let seconds = first.values.map { clock.personSeconds(fromWall: delivered.wall, toWall: $0) }.sorted()
                let stored = observer.lines().filter { $0.action == "request_cancellation" }.count
                figures["cancellations"] = first.count
                let asked = Set(observer.lines().filter { $0.action == "request" }.compactMap(\.session))
                let neverCancelled = requests.subtracting(first.keys)
                figures["requests_never_cancelled"] = neverCancelled.count
                figures["requests_never_cancelled_ids"] = neverCancelled.sorted()
                figures["sessions_never_asked"] = sessions.enumerated().filter { !asked.contains($0.element) }.map { "\($0.offset) \($0.element)" }
                figures["app_store"] = try await Self.storeReading(sessions, app: app)
                figures["cancellation_messages_stored"] = stored
                figures["seconds_after_delivery"] = seconds.isEmpty ? [:] : ["first": seconds[0], "last": seconds[seconds.count - 1]]
                figures["most_in_any_10_seconds"] = Self.mostInWindow(seconds, window: 10)
                figures["most_in_any_second"] = Self.mostInWindow(seconds, window: 1)
            }
            outcome = .success(figures)
        } catch {
            outcome = .failure(error)
        }
        await observer.stop()
        if let report {
            let evidence = report.deletingLastPathComponent().appending(path: "key-cancellations-evidence", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: evidence)
            try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: observer.file, to: evidence.appending(path: "inbox.jsonl"))
            try? FileManager.default.copyItem(at: state, to: evidence.appending(path: "state.json"))
        }
        let figures = try outcome.get()
        let data = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
        print("key-cancellations: \(String(decoding: data, as: UTF8.self))")
        if let report {
            try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: report)
        }
        #expect((figures["requests_sent"] as? Int ?? 0) > 0, "the Mac asked for no key")
        #expect((figures["cancellations"] as? Int ?? 0) > 0, "no request was cancelled")
    }

    /// The most of `times` (sorted seconds) that fall within any `window` seconds.
    static func mostInWindow(_ times: [Double], window: Double) -> Int {
        var most = 0
        var start = 0
        for end in times.indices {
            while times[end] - times[start] >= window { start += 1 }
            most = max(most, end - start + 1)
        }
        return most
    }

    /// What the app's store says of each session: how many of its events are undecryptable and where its key request
    /// stands, counted, with the sessions (index and ID) whose events are undecryptable or whose request is not
    /// fulfilled. Read by the sessions' text from the store's own rows, so the test builds no session ID.
    static func storeReading(_ sessions: [String], app: CapabilityApp) async throws -> [String: Any] {
        let readers = try app.session.surface.readers
        let rows = try await readers.read { snapshot throws(StoreFailure) -> (states: [SessionValue], waiting: [SessionValue]) in
            (try snapshot.query(SessionValuesQuery.requestStates, NoBindings()), try snapshot.query(SessionValuesQuery.undecryptable, NoBindings()))
        }.value
        let states = Dictionary(rows.states.map { ($0.session, $0.value) }, uniquingKeysWith: { first, _ in first })
        let waiting = Dictionary(rows.waiting.map { ($0.session, $0.value) }, uniquingKeysWith: { first, _ in first })
        var reading = StoreReading()
        for (index, text) in sessions.enumerated() {
            let state = states[text].map { code in RequestState(rawValue: code).map { "\($0)" } ?? "code \(code)" } ?? "none"
            reading.states[state, default: 0] += 1
            if state != "fulfilled" { reading.open.append("\(index) \(text) \(state)") }
            if let count = waiting[text], count > 0 { reading.unreadable.append("\(index) \(text) \(count)") }
        }
        return ["request_states": reading.states, "undecryptable_sessions": reading.unreadable, "requests_not_fulfilled": reading.open]
    }

    /// The request states of `sessions` in the app's store, counted (`none` for a session without a request).
    static func requestStates(_ sessions: [String], app: CapabilityApp) async throws -> [String: Int] {
        (try await storeReading(sessions, app: app))["request_states"] as? [String: Int] ?? [:]
    }

    /// What the app's store says of the sessions.
    struct StoreReading: Sendable {
        /// Request states, counted.
        var states: [String: Int] = [:]
        /// Sessions with undecryptable events: index, ID and how many.
        var unreadable: [String] = []
        /// Sessions whose request is not fulfilled: index, ID and state.
        var open: [String] = []
    }

    /// The Megolm sessions the setup used, one per message.
    static func stateSessions(_ file: URL) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return ((object?["sessions"] as? [[String: Any]]) ?? []).compactMap { $0["session_id"] as? String }
    }

    /// Runs `late_keys_peer.py` with `arguments`.
    static func peer(_ arguments: [String], log: URL) async throws {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/late_keys_peer.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "late-keys-peer", executable: environment.python, arguments: [script.path(percentEncoded: false)] + arguments,
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"], logFile: log))
        let exit = try await process.waitForExit()
        guard exit == .exited(0) else {
            throw HarnessFailure.processExited(name: script.lastPathComponent, exit: exit, logTail: process.logTail(lines: 40))
        }
    }
}

extension CapabilityApp {
    /// Settles and moves the clock in 5 s chunks until `done` holds: at most `KeyCancellationReportTests.count` chunks
    /// and never fewer than 60 (at five cancellations per 10 s, twice what that many take), and on the wall at most a
    /// second per session and never less than four minutes (each 5 s chunk takes up to 5 s of wall time on Synapse), so
    /// a settle that is slow on a real server ends the wait instead of holding a test slot. Every chunk prints its wall time and what `done` read.
    func advanceInChunks(clock: WallVirtual, phase: String, until done: () async throws -> (Bool, [String: Int])) async throws {
        let start = ContinuousClock.now
        for chunk in 0..<max(60, KeyCancellationReportTests.count) {
            let before = ContinuousClock.now
            try await server.timeline.settle()
            clock.checkpoint()
            let settled = ContinuousClock.now - before
            let (finished, states) = try await done()
            print("key-cancellations \(phase) chunk \(chunk): settle \(settled), wall \(ContinuousClock.now - start), \(states.sorted { $0.key < $1.key })")
            if finished || ContinuousClock.now - start > .seconds(max(240, KeyCancellationReportTests.count)) {
                return
            }
            try await server.timeline.advance(by: .seconds(5))
            clock.checkpoint()
        }
    }
}

/// One session's value in the app's store, keyed by the session's text.
nonisolated private struct SessionValue: SQLRowDecodable, Sendable {
    /// The session ID as the store holds it.
    let session: String
    /// The value.
    let value: Int64

    /// Decodes `session_id, value`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        value = try row.int64(1)
    }
}

/// The app's key request states and undecryptable events by session (EI 1.22; `key_request`, `undecryptable`).
nonisolated private enum SessionValuesQuery: StoreQuery {
    /// Each session's request state code.
    case requestStates
    /// Each session's undecryptable events, counted.
    case undecryptable

    /// None.
    typealias Bindings = NoBindings
    /// One session's value.
    typealias Row = SessionValue

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .requestStates: "SELECT session_id, state FROM key_request"
        case .undecryptable: "SELECT session_id, count(*) FROM undecryptable GROUP BY session_id"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
