import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Messages into one encrypted room of a company's shape on Synapse, measured, not judged (the lead's question before a
/// first day on a real account): the app as it ships signs in to a Synapse of the test's own seeded with
/// `SynapseCompanyRoom.Shape.company` (300 colleagues with two devices each; 60 never cross-signed, 30 with an unsigned
/// second device, 10 who change identity during the run) and sends three messages: the first into the room, the second
/// right after it, and a third after the ten changed identity, which is held until Send Anyway.
///
/// Peers: every colleague's devices are server-side registered devices whose keys (signed device keys, two one-time keys
/// and a fallback key) a seeding script made with vodozemac; no client runs for them, so they are recipients only. Who
/// received a room key, or a withheld notice and its code, and when, is read from Synapse's own database
/// (`device_inbox`, `observe_device_inbox.py`, every 50 ms, wall time), the record of what each device's next sync would
/// deliver.
///
/// Time: the app runs on the harness's manual clock. Real work (Synapse, the network, the app's own computing) takes
/// wall time; the app's own timers (the ten-second bounds of a share) pass only when the test moves the clock, which it
/// does only while nothing is in flight and the app waits (`advanceUntil`). A person waits for both, so every figure is
/// given as wall seconds, virtual seconds and their sum.
///
/// A report suite: it runs only in a report run (`.reportRun`: `scripts/test.sh report`, `FABRIC_REPORT=1`), never gates
/// on a number, prints its figures as one line starting `large-room-send:` and writes them to `large-room-send.json` in
/// `FABRIC_REPORT_DIR` when the run names one. The seeded database is built once per machine.
///
///     FABRIC_REPORT=1 FABRIC_REPORT_DIR=$PWD/.build/reports \
///         scripts/test-target.sh FabricCapabilityTests --scratch-path .build/b -- --filter LargeRoomSendReportTests
@MainActor
@Suite(.serialized, .scratchDirectory, .reportRun)
struct LargeRoomSendReportTests {
    /// How much of the app's own waiting a round lets pass before it stops waiting for late keys.
    static let lateKeyPatience = Duration.seconds(600)

    @Test func messagesIntoACompanyRoomOnSynapse() async throws {
        // Arrange
        let company = try await SynapseCompanyRoom.prepare()
        let instance = try await SynapseInstance.start(company.options)
        let server = try CapabilityServer.open(test: #function, file: #fileID, on: instance)
        let report = ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"].map {
            URL(filePath: $0, directoryHint: .isDirectory).appending(path: "large-room-send.json")
        }

        // Act
        let outcome: Result<Void, any Error>
        do {
            try await record(company, instance: instance, server: server, into: report)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await instance.stop()

        // Assert
        try outcome.get()
    }

    /// Signs in, sends the three messages, prints the figures and writes them to `report` when there is one.
    private func record(_ company: SynapseCompanyRoom, instance: SynapseInstance, server: CapabilityServer, into report: URL?) async throws {
        let manifest = company.manifest
        let observer = try InboxObserver.start(
            database: instance.databaseDirectory.appending(path: "homeserver.db", directoryHint: .notDirectory), sender: manifest.main.userID,
            folder: try TestScratch.newFolder(named: "inbox"))
        let outcome: Result<[String: Any], any Error>
        do {
            var figures: [String: Any] = [:]
            try await CapabilityScenario.run(server: server) { scenario in
                let app = try await scenario.launchApp()
                let clock = WallVirtual(app: app)
                let signInStart = clock.now
                _ = try await app.signIn(manifest.main)
                try await app.open(manifest.room)
                figures["sign_in_to_open"] = clock.since(signInStart)
                var rounds: [[String: Any]] = []
                rounds.append(try await Self.round("first", app: app, clock: clock, observer: observer, manifest: manifest))
                rounds.append(try await Self.round("second", app: app, clock: clock, observer: observer, manifest: manifest))
                try await company.resetIdentities(on: instance)
                _ = try await app.advanceUntil(.seconds(60), clock: clock) { false }
                rounds.append(try await Self.round("after identity changes", app: app, clock: clock, observer: observer, manifest: manifest))
                figures["rounds"] = rounds
            }
            outcome = .success(figures)
        } catch {
            outcome = .failure(error)
        }
        await observer.stop()
        var figures = try outcome.get()
        figures["room"] = [
            "colleagues": manifest.colleagues.count, "devices": manifest.colleagues.reduce(0) { $0 + $1.devices.count },
            "groups": manifest.groups.mapValues(\.count),
        ]
        let data = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
        print("large-room-send: \(String(decoding: data, as: UTF8.self))")
        if let report {
            try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: report)
        }
    }

    /// One message: typed and sent with Return; timed to its event on the server (or to its hold, then Send Anyway and
    /// the event); the app's requests of the round by endpoint; and, once the app has waited out `lateKeyPatience` of
    /// its own timers or nothing more goes out, every device's room key or withheld notice and when it came.
    private static func round(
        _ label: String, app: CapabilityApp, clock: WallVirtual, observer: InboxObserver, manifest: CompanyRoomManifest
    ) async throws -> [String: Any] {
        let text = "\(label) message"
        try await app.type(text)
        _ = try await app.advanceUntil(.seconds(5), clock: clock) { false }
        guard let composer = try app.window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        let mark = try await app.listener.logMark()
        let listener = app.listener
        let start = clock.now
        await app.pressReturn(in: composer)
        var figures: [String: Any] = ["label": label]
        let placedOrHeld = try await app.advanceUntil(Self.lateKeyPatience, clock: clock) {
            let entries = (try? await listener.log(since: mark)) ?? []
            let sent = entries.contains { $0.method == "PUT" && $0.path.contains("/send/m.room.encrypted/") && $0.status == 200 }
            let held = (try? app.shownEchoes().contains { $0.phase == .blocked(.trustPolicy) }) ?? false
            return sent || held
        }
        var eventAt = clock.now
        var anywayAt: WallVirtual.Reading?
        figures["return_to_server_or_hold"] = clock.between(start, eventAt)
        figures["waited_out"] = placedOrHeld == nil
        if let held = try app.shownEchoes().first(where: { $0.phase == .blocked(.trustPolicy) }) {
            figures["held_for"] = held.heldPeople.count
            if case .failure(let line) = SendingState.asked(held) {
                figures["held_line"] = line
            }
            let anyway = clock.now
            anywayAt = anyway
            try await app.choose(.sendAnyway, onEcho: held.transaction)
            _ = try await app.advanceUntil(Self.lateKeyPatience, clock: clock) {
                (try? await listener.log(since: mark))?.contains { $0.method == "PUT" && $0.path.contains("/send/m.room.encrypted/") && $0.status == 200 } ?? false
            }
            eventAt = clock.now
            figures["send_anyway_to_server"] = clock.between(anyway, eventAt)
        }
        var lastCount = -1
        _ = try await app.advanceUntil(Self.lateKeyPatience, clock: clock) {
            let count = observer.lines().count
            defer { lastCount = count }
            return count == lastCount && (try? app.shownEchoes().isEmpty) == true
        }
        let entries = try await listener.log(since: mark)
        figures["requests"] = Self.byEndpoint(entries)
        let lines = observer.lines()
        let received = observer.events().filter { $0.received >= start.wall && $0.type == "m.room.encrypted" }.map(\.received).max()
        let keys = lines.filter { $0.time >= start.wall && $0.type == "m.room.encrypted" }.map(\.time)
        let withheldTimes = lines.filter { $0.time >= start.wall && $0.type == "m.room_key.withheld" }.map(\.time)
        let event = received.map { WallVirtual.Reading(wall: $0, virtual: eventAt.virtual) } ?? eventAt
        figures["at_server"] = [
            "event_received": received.map { WallVirtual.rounded($0 - start.wall) } as Any,
            "first_key": keys.min().map { WallVirtual.rounded($0 - start.wall) } as Any,
            "last_key": keys.max().map { WallVirtual.rounded($0 - start.wall) } as Any,
            "last_withheld": withheldTimes.max().map { WallVirtual.rounded($0 - start.wall) } as Any,
            "virtual_waited": WallVirtual.rounded(eventAt.virtual - start.virtual),
            "event_received_after_send_anyway": anywayAt.flatMap { anyway in received.map { WallVirtual.rounded($0 - anyway.wall) } } as Any,
        ]
        figures["devices"] = Self.deliveries(lines, since: start, event: event, clock: clock, manifest: manifest)
        figures["echo_text_shown"] = (try? app.shownMessages().contains { $0.text == text }) ?? false
        return figures
    }

    /// The round's requests by method and endpoint shape: count and bytes each way.
    static func byEndpoint(_ entries: [ProxyLogEntry]) -> [String: [String: Int]] {
        var byPath: [String: [String: Int]] = [:]
        for entry in entries {
            let key = "\(entry.method) \(SynapseFirstSyncReportTests.shape(of: entry.path))"
            var sum = byPath[key, default: ["count": 0, "bytes_in": 0, "bytes_out": 0, "max_bytes_in": 0]]
            sum["count", default: 0] += 1
            sum["bytes_in", default: 0] += entry.bytesIn
            sum["bytes_out", default: 0] += entry.bytesOut
            sum["max_bytes_in"] = max(sum["max_bytes_in", default: 0], entry.bytesIn)
            byPath[key] = sum
        }
        return byPath
    }

    /// What each device got from the account's device since `start`: the room key (with the event or after it, and how
    /// long after, wall plus the virtual time the app waited meanwhile), a withheld notice and its code, or nothing;
    /// counted per colleague group.
    static func deliveries(
        _ lines: [InboxObserver.Line], since start: WallVirtual.Reading, event: WallVirtual.Reading, clock: WallVirtual,
        manifest: CompanyRoomManifest
    ) -> [String: Any] {
        var firstKey: [String: Double] = [:]
        var withheld: [String: String] = [:]
        for line in lines where line.time >= start.wall {
            let device = "\(line.user)|\(line.device)"
            if line.type == "m.room.encrypted", firstKey[device] == nil {
                firstKey[device] = line.time
            } else if line.type == "m.room_key.withheld", withheld[device] == nil {
                withheld[device] = line.code ?? "unknown"
            }
        }
        var groups: [String: [String: Int]] = [:]
        var lateDelays: [Double] = []
        for (index, colleague) in manifest.colleagues.enumerated() {
            let group = manifest.group(of: index)
            for device in colleague.devices {
                let key = "\(colleague.user.rawValue)|\(device.rawValue)"
                let outcome: String
                if let time = firstKey[key] {
                    if time <= event.wall + 0.05 {
                        outcome = "key_with_message"
                    } else {
                        outcome = "key_later"
                        lateDelays.append(clock.personSeconds(fromWall: event.wall, toWall: time))
                    }
                } else if let code = withheld[key] {
                    outcome = "withheld_\(code)"
                } else {
                    outcome = "nothing"
                }
                groups[group, default: [:]][outcome, default: 0] += 1
            }
        }
        lateDelays.sort()
        return [
            "by_group": groups, "late_count": lateDelays.count,
            "late_seconds": lateDelays.isEmpty
                ? [:] : ["min": lateDelays[0], "median": lateDelays[lateDelays.count / 2], "max": lateDelays[lateDelays.count - 1]],
        ]
    }
}

extension CapabilityApp {
    /// Settles with the server until `done` holds, moving the clock to its next deadline whenever the app rests short of
    /// it, at most `patience` in all, and records each step on `clock`; the virtual time it moved, or nil when `done`
    /// still does not hold after `patience` or with no deadline left.
    func advanceUntil(_ patience: Duration, clock: WallVirtual, until done: () async throws -> Bool) async throws -> Duration? {
        var passed = Duration.zero
        while true {
            try await server.timeline.settle()
            clock.checkpoint()
            if try await done() {
                return passed
            }
            guard let next = time.nextDeadline, passed + next.after <= patience else {
                return nil
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            passed += step
            try await server.timeline.advance(by: step)
            clock.checkpoint()
        }
    }
}

/// The wall clock and the app's virtual clock read together: a person's wait is the wall time that passed plus the
/// virtual time the app spent waiting on its own timers meanwhile. Checkpoints taken as the test moves the clock let a
/// wall instant from outside (the inbox observer's) be told on both.
@MainActor
final class WallVirtual {
    /// One reading of both clocks.
    struct Reading {
        /// Seconds since 1970 on the wall clock, as the observer writes them.
        let wall: Double
        /// The app's continuous clock, in seconds since it started.
        let virtual: Double
    }

    /// The app whose clock is read.
    private let app: CapabilityApp
    /// The readings taken, in order.
    private var checkpoints: [Reading] = []

    /// Clocks over `app`'s.
    init(app: CapabilityApp) {
        self.app = app
    }

    /// Both clocks now.
    var now: Reading {
        Reading(wall: Date().timeIntervalSince1970, virtual: Self.seconds(app.time.continuous.now.offset))
    }

    /// Records a reading.
    func checkpoint() {
        checkpoints.append(now)
    }

    /// The figures from `start` to now.
    func since(_ start: Reading) -> [String: Double] {
        between(start, now)
    }

    /// Wall, virtual and person seconds from `start` to `end`.
    func between(_ start: Reading, _ end: Reading) -> [String: Double] {
        let wall = end.wall - start.wall
        let virtual = end.virtual - start.virtual
        return ["wall": Self.rounded(wall), "virtual": Self.rounded(virtual), "person": Self.rounded(wall + virtual)]
    }

    /// The person seconds between two wall instants: the wall seconds plus the virtual seconds the checkpoints show the
    /// app's clock moved between them.
    func personSeconds(fromWall from: Double, toWall to: Double) -> Double {
        Self.rounded((to - from) + virtual(at: to) - virtual(at: from))
    }

    /// The app's virtual seconds at wall instant `wall`: the last checkpoint at or before it.
    private func virtual(at wall: Double) -> Double {
        checkpoints.last { $0.wall <= wall }?.virtual ?? checkpoints.first?.virtual ?? 0
    }

    /// Seconds of `duration`.
    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// `value` to the millisecond.
    static func rounded(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }
}

/// `observe_device_inbox.py` over a Synapse's database: started before the measurement, read as it goes, stopped at the
/// end.
final class InboxObserver: Sendable {
    /// One to-device message the account's device sent, as the observer first saw it in `device_inbox`.
    struct Line: Sendable {
        /// Wall seconds since 1970.
        let time: Double
        /// The recipient.
        let user: String
        /// The recipient's device.
        let device: String
        /// The event type.
        let type: String
        /// A withheld notice's code.
        let code: String?
        /// A key request's action (`request`, `request_cancellation`).
        let action: String?
        /// A key request's ID.
        let request: String?
        /// The Megolm session a room key, withheld notice or key request names.
        let session: String?
    }

    /// The observer's process.
    private let process: ManagedProcess
    /// Its output.
    private let output: URL
    /// The file whose creation stops it.
    private let stopFile: URL

    /// Starts an observer of `database` for messages from `sender`, writing into `folder`.
    static func start(database: URL, sender: UserId, folder: URL) throws -> InboxObserver {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/observe_device_inbox.py", directoryHint: .notDirectory)
        let output = folder.appending(path: "inbox.jsonl", directoryHint: .notDirectory)
        let stopFile = folder.appending(path: "stop", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "observe-device-inbox", executable: environment.python,
                arguments: [
                    script.path(percentEncoded: false), "--database", database.path(percentEncoded: false), "--sender", sender.rawValue,
                    "--out", output.path(percentEncoded: false), "--stop", stopFile.path(percentEncoded: false),
                ],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: folder.appending(path: "observer.log", directoryHint: .notDirectory)))
        return InboxObserver(process: process, output: output, stopFile: stopFile)
    }

    /// An observer of its parts.
    private init(process: ManagedProcess, output: URL, stopFile: URL) {
        self.process = process
        self.output = output
        self.stopFile = stopFile
    }

    /// The messages seen so far.
    func lines() -> [Line] {
        guard let text = try? String(contentsOf: output, encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { raw in
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], let time = object["t"] as? Double,
                let user = object["user"] as? String, let device = object["device"] as? String, let type = object["type"] as? String
            else {
                return nil
            }
            return Line(
                time: time, user: user, device: device, type: type, code: object["code"] as? String, action: object["action"] as? String,
                request: object["request"] as? String, session: object["session"] as? String)
        }
    }

    /// One room event the account sent, as Synapse received it.
    struct Event: Sendable {
        /// The event type.
        let type: String
        /// Wall seconds since 1970 when Synapse received it (`events.received_ts`).
        let received: Double
    }

    /// The room events seen so far.
    func events() -> [Event] {
        guard let text = try? String(contentsOf: output, encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { raw in
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], object["event"] != nil,
                let type = object["type"] as? String, let received = object["received"] as? Double
            else {
                return nil
            }
            return Event(type: type, received: received)
        }
    }

    /// The observer's output file.
    var file: URL {
        output
    }

    /// Stops the observer and waits for it to end.
    func stop() async {
        FileManager.default.createFile(atPath: stopFile.path(percentEncoded: false), contents: nil)
        _ = try? await process.waitForExit()
    }
}
