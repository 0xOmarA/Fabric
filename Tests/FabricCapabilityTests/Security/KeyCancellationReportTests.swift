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
    /// The unreadable sessions.
    static let count = 60
    /// How long, on the app's clock, a count must stay unchanged for the test to take it as final: three of the
    /// requests' 10 s waits, three of the cancellations' paces.
    static let settled = Duration.seconds(30)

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
             "--bob", bob.userID.rawValue, "--bob-password", bob.password, "--count", String(Self.count), "--state", state.path(percentEncoded: false)],
            log: folder.appending(path: "setup.log"))
        let room = try RoomId(try Self.stateRoom(state))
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
                try await app.open(room)
                try await app.advanceUntilSteady(Self.settled, at: Self.count, clock: clock) {
                    Set(observer.lines().filter { $0.action == "request" }.compactMap(\.request)).count
                }
                let requests = Set(observer.lines().filter { $0.action == "request" }.compactMap(\.request))
                figures["requests_sent"] = requests.count
                let delivered = clock.now
                try await Self.peer(
                    ["deliver", "--homeserver", instance.baseURL.absoluteString, "--state", state.path(percentEncoded: false)],
                    log: folder.appending(path: "deliver.log"))
                try await app.advanceUntilSteady(Self.settled, at: requests.count, clock: clock) {
                    Set(observer.lines().filter { $0.action == "request_cancellation" }.compactMap(\.request)).count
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
                let sessions = try Self.stateSessions(state)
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

    /// What the app's store says of each session at the end: how many of its events are still undecryptable and where
    /// its key request stands, counted, with the sessions (index and ID) whose events are undecryptable or whose request
    /// is not fulfilled.
    static func storeReading(_ sessions: [String], app: CapabilityApp) async throws -> [String: Any] {
        let readers = try app.session.surface.readers
        return try await readers.read { snapshot throws(StoreFailure) -> [String: Any] in
            var states: [String: Int] = [:]
            var unreadable: [String] = []
            var open: [String] = []
            for (index, text) in sessions.enumerated() {
                guard let session = try? FabricCore.MegolmSessionId(text) else { continue }
                let state: String
                switch try KeyRequestStore.request(for: session, in: snapshot) {
                case .found(let request): state = "\(request.state)"
                case .confirmedAbsent: state = "none"
                }
                states[state, default: 0] += 1
                if state != "fulfilled" { open.append("\(index) \(text) \(state)") }
                let waiting = try UndecryptableStore.count(of: session, in: snapshot)
                if waiting > 0 { unreadable.append("\(index) \(text) \(waiting)") }
            }
            return ["request_states": states, "undecryptable_sessions": unreadable, "requests_not_fulfilled": open]
        }.value
    }

    /// The Megolm sessions the setup used, one per message.
    static func stateSessions(_ file: URL) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return ((object?["sessions"] as? [[String: Any]]) ?? []).compactMap { $0["session_id"] as? String }
    }

    /// The room the setup made.
    static func stateRoom(_ file: URL) throws -> String {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        guard let room = object?["room"] as? String else {
            throw CapabilityFailure.noForm("the late-keys state names no room")
        }
        return room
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
    /// Settles and moves the clock in 5 s chunks until `count` reaches `target` or has not changed for `steady` of the
    /// app's time: a count that stops short ends the wait within `steady` instead of holding it. At most 400 chunks.
    func advanceUntilSteady(_ steady: Duration, at target: Int, clock: WallVirtual, count: () -> Int) async throws {
        var last = count()
        var unchanged = Duration.zero
        for _ in 0..<400 {
            try await server.timeline.settle()
            clock.checkpoint()
            let now = count()
            if now >= target {
                return
            }
            if now != last {
                last = now
                unchanged = .zero
            } else if unchanged >= steady {
                return
            }
            try await server.timeline.advance(by: .seconds(5))
            unchanged += .seconds(5)
            clock.checkpoint()
        }
    }
}
