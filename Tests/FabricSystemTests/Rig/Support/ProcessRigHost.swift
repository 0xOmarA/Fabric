import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Synchronization

/// One `FabricHost` process of a `ProcessRig` with the listener its requests go through: a `HostEndpoint`, so a test
/// body reads and waits for its events as it does a `HostRig` member's.
///
/// Its clocks belong to the rig's timeline: a test moves them with `ProcessRig.advance(by:)` and settles with
/// `ProcessRig.settle()`, never with its own `advanceClock` or `settle` lines, which the timeline would not know of.
/// It records, for the rig's report, how long its launch took to `ready` and from `ready` to the first `owning` event a
/// wait of the test returned.
final class ProcessRigHost: HostEndpoint {
    /// The process.
    let system: SystemHost
    /// The listener in front of the server that every request of the host goes through.
    let listener: FaultProxy
    /// The listeners in front of the rig's other servers (`ProcessRig.addServer`), in the order they were added.
    let otherListeners: [FaultProxy]
    /// The host on the rig's timeline.
    let member: TimelineMember
    /// The launch's real time to `ready`, for the report only.
    let spawnToReady: DiagnosticDuration
    /// Started at `ready`.
    private let sinceReady: Stopwatch
    /// The real time from `ready` to the first `owning` event a wait returned, for the report only.
    private let owning = Mutex<DiagnosticDuration?>(nil)

    /// The host `system`, behind `listener` and `otherListeners`, joined to the timeline as `member`, which took
    /// `spawnToReady` to start.
    init(system: SystemHost, listener: FaultProxy, otherListeners: [FaultProxy] = [], member: TimelineMember, spawnToReady: DiagnosticDuration) {
        self.system = system
        self.listener = listener
        self.otherListeners = otherListeners
        self.member = member
        self.spawnToReady = spawnToReady
        sinceReady = Stopwatch.start()
    }

    /// The process's name.
    var name: String {
        system.name
    }

    /// The role the host runs.
    var role: HostRoleArgument {
        system.role
    }

    /// The host's pid.
    var pid: Int32 {
        system.pid
    }

    /// Sends a control line and returns its result.
    @discardableResult
    func command(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try await system.command(command, arguments)
    }

    /// Every event named `name` the host wrote so far.
    func events(named name: String) -> [PeerEvent] {
        system.events(named: name)
    }

    /// Whether the host's stores make their syncs, as its `ready` event reports them (`declared` or `skipped`,
    /// `--store-syncs`); `nil` when it reported none.
    var storeSyncs: String? {
        events(named: "ready").first.flatMap { try? $0.data.decode(String.self, at: "storeSyncs") }
    }

    /// The first event named `name` whose data satisfies `predicate`, waiting for it; the first `owning` event it
    /// returns is the end of the report's ready-to-owning phase.
    func next(event name: String, where predicate: (JSONView) -> Bool) async throws -> PeerEvent {
        let event = try await system.next(event: name, where: predicate)
        if OwnershipEvent(event)?.state == "owning" {
            let elapsed = sinceReady.elapsed()
            owning.withLock { $0 = $0 ?? elapsed }
        }
        return event
    }

    /// The real time from `ready` to the first `owning` event a wait returned, `nil` when none did.
    var readyToOwning: DiagnosticDuration? {
        owning.withLock { $0 }
    }

    /// Asks the host to quit and waits until it exited.
    func quit() async throws {
        try await system.quit()
    }

    /// Ends the host with `SIGKILL`.
    func kill() async throws {
        try await system.kill()
    }

    /// Waits for the host to die at an armed crash point (`SystemHost.waitForCrashPoint()`).
    func waitForCrashPoint() async throws -> Bool {
        try await system.waitForCrashPoint()
    }
}

/// The launch-phase report of one `ProcessRig` (docs/TESTING.md rule 4): real times for the reports folder of the run,
/// which no test reads and nothing gates on.
///
/// `<run folder>/reports/process-rig/<tenant tag>.json`:
///
/// ```json
/// {"test": "FabricSystemTests/ProcessRigTests.swift/…", "tenant": "1a2b3c4d7",
///  "hosts": [{"name": "fabric-host-0-agent", "role": "agent", "spawnToReadyMicroseconds": 412500, "readyToOwningMicroseconds": 233100}],
///  "timeline": {"settles": 14, "rounds": 17, "transits": 2, "steps": 3, "signalsRelayed": 1, "loneAdvances": 2}}
/// ```
enum ProcessRigReport {
    /// Writes the report of `test` on `tenant`; a report that cannot be written is left out, since no outcome depends
    /// on it.
    static func write(test: String, tenant: String, hosts: [ProcessRigHost], statistics: TimelineStatistics) async {
        let report: JSONValue = [
            "test": .string(test), "tenant": .string(tenant), "hosts": .array(hosts.map(entry)),
            "timeline": [
                "settles": .number(JSONNumber(statistics.settles)), "rounds": .number(JSONNumber(statistics.rounds)),
                "transits": .number(JSONNumber(statistics.transits)), "steps": .number(JSONNumber(statistics.steps)),
                "signalsRelayed": .number(JSONNumber(statistics.signalsRelayed)), "loneAdvances": .number(JSONNumber(statistics.loneAdvances)),
            ],
        ]
        guard let run = try? HarnessEnvironment.current.runDirectory() else {
            return
        }
        let folder = run.appending(path: "reports/process-rig", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(report.encoded()).write(to: folder.appending(path: "\(tenant).json", directoryHint: .notDirectory), options: .atomic)
    }

    /// The report entry of one host.
    private static func entry(_ host: ProcessRigHost) -> JSONValue {
        [
            "name": .string(host.name), "role": .string(host.role.rawValue),
            "spawnToReadyMicroseconds": .number(JSONNumber(microseconds(of: host.spawnToReady))),
            "readyToOwningMicroseconds": host.readyToOwning.map { .number(JSONNumber(microseconds(of: $0))) } ?? .null,
        ]
    }

    /// A measured duration in whole microseconds, as the report writes it.
    private static func microseconds(of duration: DiagnosticDuration) -> Int64 {
        let parts = duration.reported.components
        return parts.seconds * 1_000_000 + parts.attoseconds / 1_000_000_000_000
    }
}
