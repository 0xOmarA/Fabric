import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Fabric's first sync of a large account on Synapse, measured, not judged: the app as it ships signs in to a Synapse
/// of the test's own seeded with `SynapseLargeAccount.Shape.firstSyncMeasurement` (500 rooms, 50 of them encrypted
/// with 150 members) and the test records the wall time to each step, and every request the app's listener carried
/// until the app came to rest with its long poll parked: count, bytes each way, per path.
///
/// It is a measurement for the lead's question about classic `/sync`, so it is a report suite: it runs only in a report
/// run (`.reportRun`: `scripts/test.sh report`, `FABRIC_REPORT=1`), never gates on a number, prints its figures as one
/// line starting `first-sync:` and writes them to `first-sync-synapse.json` in `FABRIC_REPORT_DIR` when the run names
/// one. The seeded database is built once per machine; building it takes over ten minutes.
///
///     FABRIC_REPORT=1 FABRIC_REPORT_DIR=$PWD/.build/reports \
///         scripts/test-target.sh FabricCapabilityTests --scratch-path .build/b -- --filter SynapseFirstSyncReportTests
@MainActor
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SynapseFirstSyncReportTests {
    @Test func firstSyncOfALargeAccountOnSynapse() async throws {
        // Arrange
        let account = try await SynapseLargeAccount.prepare()
        let instance = try await SynapseInstance.start(account.options)
        let server = try CapabilityServer.open(test: #function, file: #fileID, on: instance)
        let report = ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"].map {
            URL(filePath: $0, directoryHint: .isDirectory).appending(path: "first-sync-synapse.json")
        }

        // Act
        let outcome: Result<Void, any Error>
        do {
            try await record(account, on: server, into: report)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await instance.stop()

        // Assert
        try outcome.get()
    }

    /// Signs in to `server` as the account's main user, prints the figures and writes them to `report` when there is one.
    private func record(_ account: SynapseLargeAccount, on server: CapabilityServer, into report: URL?) async throws {
        try await CapabilityScenario.run(server: server) { scenario in
            let app = try await scenario.launchApp()
            let mark = try await app.listener.logMark()
            let clock = ContinuousClock()
            let start = clock.now
            let session = try await app.signIn(account.manifest.main)
            let signedIn = clock.now
            let firstPage = min(RoomListModel.pageRows, account.manifest.rooms.count)
            try await app.settle("the room list's first page") { session.listModel.content.items.count >= firstPage }
            let listed = clock.now
            try await app.settle("the account live") { session.listModel.freshness == .live }
            let live = clock.now
            let entries = try await app.listener.log(since: mark)
            let rest = clock.now
            #expect(session.listModel.content.items.count >= firstPage)
            var byPath: [String: (count: Int, bytesIn: Int, bytesOut: Int)] = [:]
            for entry in entries {
                let key = "\(entry.method) \(Self.shape(of: entry.path))"
                let sum = byPath[key, default: (0, 0, 0)]
                byPath[key] = (sum.count + 1, sum.bytesIn + entry.bytesIn, sum.bytesOut + entry.bytesOut)
            }
            let syncs = entries.filter { $0.path == "/_matrix/client/v3/sync" }
            let figures: [String: Any] = [
                "rooms": account.manifest.rooms.count, "encrypted_rooms": account.manifest.encryptedRooms.count,
                "seconds_to_signed_in": Self.seconds(start, signedIn), "seconds_to_first_page": Self.seconds(start, listed),
                "seconds_to_live": Self.seconds(start, live), "seconds_to_rest": Self.seconds(start, rest),
                "requests": entries.count, "bytes_in": entries.reduce(0) { $0 + $1.bytesIn },
                "bytes_out": entries.reduce(0) { $0 + $1.bytesOut },
                "sync_requests": syncs.map { ["timeout": $0.query["timeout"] ?? "", "bytes_out": $0.bytesOut, "since": $0.query["since"] != nil] },
                "by_path": byPath.mapValues { ["count": $0.count, "bytes_in": $0.bytesIn, "bytes_out": $0.bytesOut] },
            ]
            let data = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
            print("first-sync: \(String(decoding: data, as: UTF8.self))")
            if let report {
                try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: report)
            }
        }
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
    static func seconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: end)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds / 1_000_000_000_000_000) / 1_000
    }
}
