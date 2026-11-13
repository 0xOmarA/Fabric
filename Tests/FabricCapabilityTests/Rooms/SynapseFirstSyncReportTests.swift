import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Fabric's first sync of a large account, measured, not judged: the app as it ships signs in to a server of the test's
/// own seeded with `SynapseLargeAccount.Shape.firstSyncMeasurement` (500 rooms, 50 of them encrypted with 150 members),
/// a Synapse (`SynapseLargeAccount`) or a tuwunel seeded with the same account (`LargeAccount.prepare(suite:shape:)`),
/// and the test records the wall time to each step, and every request the app's listener carried until the app came to
/// rest with its long poll parked: count, bytes each way, per path, and each request's real start and duration.
///
/// The steps: signed in; the store lists the room list's first page (`room_list_entry`) and is `initialized` (the
/// skeleton committed), both read from outside the app with `sqlite3 -readonly` every 100 ms, this report's own poll,
/// because the test's `settle` returns only at rest; every room's snapshot fetched (no `bootstrap_plan` row left
/// pending or in flight, same poll); the list's first page in the window model and the account live (after the app
/// rested); rest. Processor seconds of the test process (the app runs in it) and of the server process, start to rest.
///
/// It is a measurement for the lead's question about classic `/sync`, so it is a report suite: it runs only in a report
/// run (`.reportRun`: `scripts/test.sh report`, `FABRIC_REPORT=1`), never gates on a number, prints its figures as one
/// line starting `first-sync:` and writes them to `first-sync-synapse.json` or `first-sync-tuwunel.json` in
/// `FABRIC_REPORT_DIR` when the run names one, Synapse's own log beside them (`first-sync-synapse.log`: its access lines
/// time every request in the server: wall, processor and database seconds). The seeded databases are built once per
/// machine; building Synapse's takes over ten minutes.
///
///     FABRIC_REPORT=1 FABRIC_REPORT_DIR=$PWD/.build/reports \
///         scripts/test-target.sh FabricCapabilityTests --scratch-path .build/b -- --filter SynapseFirstSyncReportTests
@MainActor
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SynapseFirstSyncReportTests {
    @Test func firstSyncOfALargeAccountOnSynapse() async throws {
        // Arrange
        let account = try await SynapseLargeAccount.prepare()

        // Act
        let outcome = await measure(account, report: "first-sync-synapse")

        // Assert
        try outcome.get()
    }

    /// The same account on a Synapse whose data are in PostgreSQL, as production runs it, instead of SQLite's one
    /// connection.
    @Test func firstSyncOfALargeAccountOnSynapseWithPostgres() async throws {
        // Arrange
        let account = try await SynapseLargeAccount.prepare()

        // Act
        let outcome = await measure(account, storage: .postgres, report: "first-sync-synapse-postgres")

        // Assert
        try outcome.get()
    }

    @Test func firstSyncOfALargeAccountOnTuwunel() async throws {
        // Arrange
        let account = try await LargeAccount.prepare(suite: "capability", shape: .firstSyncMeasurement)

        // Act
        let outcome = await measure(account, report: "first-sync-tuwunel")

        // Assert
        try outcome.get()
    }

    /// The account of acceptance rows I1 to I3 (385 joined rooms, 60 encrypted of 20 members, one of 10,000 messages),
    /// on Synapse: the like-for-like counterpart of the rows' tuwunel figures.
    @Test func firstSyncOfTheAcceptanceRowsAccountOnSynapse() async throws {
        // Arrange
        let account = try await SynapseLargeAccount.prepareAcceptanceRows()

        // Act
        let outcome = await measure(account, report: "first-sync-rows-synapse")

        // Assert
        try outcome.get()
    }

    /// The account of acceptance rows I1 to I3 on tuwunel.
    @Test func firstSyncOfTheAcceptanceRowsAccountOnTuwunel() async throws {
        // Arrange
        let account = try await LargeAccount.prepareAcceptanceRows(suite: "capability")

        // Act
        let outcome = await measure(account, report: "first-sync-rows-tuwunel")

        // Assert
        try outcome.get()
    }

    /// Measures the first sync of `account` on a Synapse started from its database, into `<report>.json` (and
    /// Synapse's log into `<report>.log`).
    private func measure(
        _ account: SynapseLargeAccount, storage: SynapseStorage = .sqlite, report name: String, test: String = #function
    ) async -> Result<Void, any Error> {
        let instance: SynapseInstance
        let server: CapabilityServer
        do {
            instance = try await SynapseInstance.start(account.options(storage: storage))
            server = try CapabilityServer.open(test: test, file: #fileID, on: instance)
        } catch {
            return .failure(error)
        }
        let report = Self.reportFile("\(name).json")
        let outcome: Result<Void, any Error>
        do {
            try await record(account.manifest, on: server, serverProcess: instance.process.processIdentifier, into: report)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        if let report {
            Self.keep(instance.directory.appending(path: "synapse.log"), beside: report, as: "\(name).log")
        }
        await instance.stop()
        return outcome
    }

    /// Measures the first sync of `account` on a tuwunel started from its database, into `<report>.json`.
    private func measure(_ account: LargeAccount, report name: String, test: String = #function) async -> Result<Void, any Error> {
        let instance: TuwunelInstance
        do {
            instance = try await TuwunelInstance.start(account.variant)
        } catch {
            return .failure(error)
        }
        let server = CapabilityServer.open(test: test, file: #fileID, on: instance)
        let outcome: Result<Void, any Error>
        do {
            try await record(account.manifest, on: server, serverProcess: instance.process.processIdentifier, into: Self.reportFile("\(name).json"))
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await instance.stop()
        return outcome
    }

    /// The file `name` in `FABRIC_REPORT_DIR`, when the run names one.
    private static func reportFile(_ name: String) -> URL? {
        ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"].map {
            URL(filePath: $0, directoryHint: .isDirectory).appending(path: name)
        }
    }

    /// Signs in to `server` as the manifest's main user, prints the figures and writes them to `report` when there is
    /// one; `serverProcess` is the server's process, whose processor time the figures include.
    private func record(_ manifest: LargeAccountManifest, on server: CapabilityServer, serverProcess: Int32, into report: URL?) async throws {
        try await CapabilityScenario.run(server: server) { scenario in
            let app = try await scenario.launchApp()
            let mark = try await app.listener.logMark()
            let clock = ContinuousClock()
            let wallStart = Date().timeIntervalSince1970
            let processorStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let serverStart = Self.processorSeconds(of: serverProcess)
            let machineStart = Self.machineProcessorPercent()
            let start = clock.now
            let firstPage = min(RoomListModel.pageRows, manifest.rooms.count)
            let poll = StorePoll(accounts: app.mac.paths.accounts, firstPage: firstPage, start: start)
            let polling = Task.detached { await poll.run() }
            let probing = Task.detached { await poll.probeMainThread() }
            let session = try await app.signIn(manifest.main)
            let signedIn = clock.now
            try await app.settle("the room list's first page") { session.listModel.content.items.count >= firstPage }
            let listed = clock.now
            try await app.settle("the account live") { session.listModel.freshness == .live }
            let live = clock.now
            let entries = try await app.listener.log(since: mark)
            let rest = clock.now
            let processorRest = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let serverRest = Self.processorSeconds(of: serverProcess)
            let machineRest = Self.machineProcessorPercent()
            poll.stop()
            let seen = await polling.value
            let lateness = await probing.value
            #expect(session.listModel.content.items.count >= firstPage)
            var byPath: [String: (count: Int, bytesIn: Int, bytesOut: Int)] = [:]
            for entry in entries {
                let key = "\(entry.method) \(Self.shape(of: entry.path))"
                let sum = byPath[key, default: (0, 0, 0)]
                byPath[key] = (sum.count + 1, sum.bytesIn + entry.bytesIn, sum.bytesOut + entry.bytesOut)
            }
            let timeline: [[String: Any]] = entries.map { entry in
                var row: [String: Any] = [
                    "request": "\(entry.method) \(Self.shape(of: entry.path))", "bytes_out": entry.bytesOut,
                    "at": Self.rounded((entry.wallStarted ?? wallStart) - wallStart), "seconds": Self.rounded(entry.wallSeconds ?? -1),
                ]
                if entry.path == "/_matrix/client/v3/sync" {
                    row["sync"] = Self.syncKind(entry.query)
                }
                return row
            }
            let syncs = entries.filter { $0.path == "/_matrix/client/v3/sync" }
            var figures: [String: Any] = [
                "test_process_cpu_seconds": Self.rounded(Double(processorRest - processorStart) / 1e9),
                "server_cpu_seconds": Self.rounded(serverRest - serverStart),
                "rooms": manifest.rooms.count, "encrypted_rooms": manifest.encryptedRooms.count,
                "seconds_to_signed_in": Self.seconds(start, signedIn), "seconds_to_first_page": Self.seconds(start, listed),
                "seconds_to_live": Self.seconds(start, live), "seconds_to_rest": Self.seconds(start, rest),
                "requests": entries.count, "bytes_in": entries.reduce(0) { $0 + $1.bytesIn },
                "bytes_out": entries.reduce(0) { $0 + $1.bytesOut },
                "sync_requests": syncs.map { ["timeout": $0.query["timeout"] ?? "", "bytes_out": $0.bytesOut, "since": $0.query["since"] != nil] },
                "timeline": timeline,
                "by_path": byPath.mapValues { ["count": $0.count, "bytes_in": $0.bytesIn, "bytes_out": $0.bytesOut] },
            ]
            figures["seconds_to_store_first_page"] = seen.firstPage.map { Self.seconds(start, $0) }
            figures["seconds_to_store_initialized"] = seen.initialized.map { Self.seconds(start, $0) }
            figures["seconds_to_snapshots_done"] = seen.snapshotsDone.map { Self.seconds(start, $0) }
            figures["peak_rss_mb"] = seen.peakResidentKilobytes / 1_024
            figures["machine_cpu_percent_at_start"] = machineStart
            figures["machine_cpu_percent_at_rest"] = machineRest
            figures["main_thread_hops"] = lateness.count
            figures["main_thread_max_late_ms"] = Self.rounded((lateness.max() ?? 0) * 1_000)
            figures["main_thread_hops_late_over_50ms"] = lateness.filter { $0 > 0.05 }.count
            figures["main_thread_p99_late_ms"] = Self.rounded(Self.percentile(lateness, 0.99) * 1_000)
            let data = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
            print("first-sync: \(String(decoding: data, as: UTF8.self))")
            if let report {
                try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: report)
            }
        }
    }

    /// Copies `file` next to `report` as `name`.
    private static func keep(_ file: URL, beside report: URL, as name: String) {
        let kept = report.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
        try? FileManager.default.removeItem(at: kept)
        try? FileManager.default.copyItem(at: file, to: kept)
    }

    /// The processor seconds the process `pid` has used, as `ps` reads them; 0 when `ps` cannot read them.
    nonisolated static func processorSeconds(of pid: Int32) -> Double {
        let text = command("/bin/ps", ["-o", "cputime=", "-p", String(pid)]).first ?? ""
        let parts = text.split(separator: ":").compactMap { Double($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The machine's load: the processor use of every process, summed as `ps` reads it (100 is one core of the
    /// Mac's sixteen busy), rounded.
    nonisolated static func machineProcessorPercent() -> Int {
        Int(command("/bin/ps", ["-A", "-o", "%cpu="]).compactMap { Double($0) }.reduce(0, +).rounded())
    }

    /// The non-empty lines `executable` writes with `arguments`; none when it cannot run.
    nonisolated static func command(_ executable: String, _ arguments: [String]) -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What a `/sync` of `query` asked for: the stream's long poll or immediate request (`since`), the skeleton (the
    /// only initial sync that lists left rooms, `include_leave`), or a snapshot of rooms, named or not.
    static func syncKind(_ query: [String: String]) -> String {
        if query["since"] != nil {
            return "since timeout=\(query["timeout"] ?? "")"
        }
        return (query["filter"] ?? "").contains("include_leave") ? "skeleton" : "snapshot"
    }

    /// `path` with room IDs, user IDs and event IDs replaced by placeholders, so requests group by endpoint.
    static func shape(of path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { part in
            switch part.first {
            case "!", "%": "{id}"
            case "@": "{user}"
            case "$": "{event}"
            default: String(part)
            }
        }.joined(separator: "/")
    }

    /// The seconds from `start` to `end`, to the millisecond.
    nonisolated static func seconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: end)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds / 1_000_000_000_000_000) / 1_000
    }

    /// The `fraction` quantile of `values` (nearest rank), 0 for none.
    nonisolated static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else {
            return 0
        }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * fraction).rounded(.up)) - 1)]
    }

    /// `value` to the millisecond.
    static func rounded(_ value: Double) -> Double {
        (value * 1_000).rounded() / 1_000
    }
}

/// The report's poll of the account store, from outside the app (`sqlite3 -readonly`, every 100 ms of real time) until
/// `stop()`: when the store first listed the first page, was `initialized`, and had no snapshot left to fetch.
private final class StorePoll: Sendable {
    /// The data root's `accounts` folder; the account's store is the one `store.sqlite` under it.
    let accounts: URL
    /// The rows of the list's first page.
    let firstPage: Int
    /// The instant the times count from.
    let start: ContinuousClock.Instant
    /// Whether `stop()` ran.
    private let stopped = Mutex(false)

    /// A poll of the store under `accounts`.
    init(accounts: URL, firstPage: Int, start: ContinuousClock.Instant) {
        self.accounts = accounts
        self.firstPage = firstPage
        self.start = start
    }

    /// Ends `run()` at its next read.
    func stop() {
        stopped.withLock { $0 = true }
    }

    /// Every 50 ms of real time until `stop()`, asks to run on the main actor and records how many seconds late it ran:
    /// the main thread's responsiveness while the app syncs (the app's composition runs on it in this process).
    func probeMainThread() async -> [Double] {
        let clock = ContinuousClock()
        var lateness: [Double] = []
        while !stopped.withLock({ $0 }) {
            try? await clock.sleep(for: .milliseconds(50))
            let asked = clock.now
            await MainActor.run {}
            lateness.append(SynapseFirstSyncReportTests.seconds(asked, clock.now))
        }
        return lateness
    }

    /// Reads until `stop()`, returning the instants it saw each step and the process's peak resident size.
    func run() async -> StorePollSeen {
        let clock = ContinuousClock()
        var seen = StorePollSeen()
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        while !stopped.withLock({ $0 }) {
            let resident = SynapseFirstSyncReportTests.command("/bin/ps", ["-o", "rss=", "-p", pid]).first.flatMap { Int($0) } ?? 0
            seen.peakResidentKilobytes = max(seen.peakResidentKilobytes, resident)
            if let store = storeFile() {
                if seen.firstPage == nil, integer("SELECT COUNT(*) FROM room_list_entry", in: store) ?? 0 >= firstPage {
                    seen.firstPage = clock.now
                }
                if seen.initialized == nil, integer("SELECT lifecycle FROM store_meta", in: store) == 3 {
                    seen.initialized = clock.now
                }
                if seen.initialized != nil, seen.snapshotsDone == nil,
                    integer("SELECT COUNT(*) FROM bootstrap_plan WHERE state != 3", in: store) == 0
                {
                    seen.snapshotsDone = clock.now
                }
            }
            try? await clock.sleep(for: .milliseconds(100))
        }
        return seen
    }

    /// The account store, once the sign-in created it.
    private func storeFile() -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: accounts, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appending(path: "store.sqlite") }.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// The integer `query` selects in `store`, `nil` when it cannot be read.
    private func integer(_ query: String, in store: URL) -> Int? {
        SynapseFirstSyncReportTests.command("/usr/bin/sqlite3", ["-readonly", "-cmd", ".timeout 5000", store.path(percentEncoded: false), "\(query);"])
            .last.flatMap { Int($0) }
    }
}

/// The instants the poll saw each step.
private struct StorePollSeen: Sendable {
    /// The store listed the first page.
    var firstPage: ContinuousClock.Instant?
    /// The store was `initialized`.
    var initialized: ContinuousClock.Instant?
    /// No room's snapshot was left to fetch.
    var snapshotsDone: ContinuousClock.Instant?
    /// The test process's largest resident size seen, in kilobytes.
    var peakResidentKilobytes = 0
}
