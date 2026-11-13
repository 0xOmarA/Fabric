import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a first room list costs Synapse on PostgreSQL, measured for the decision on simplified sliding sync (MSC4186,
/// `org.matrix.simplified_msc3575`), which Fabric does not implement: the classic skeleton Fabric asks for today (its
/// own filter, `SyncFilter.skeleton(.initialLogin)`) against a first sliding page of the 60 most recent rooms with the
/// same state types and one timeline event, and the next page of 60. Raw requests as the account's main user, no app.
///
/// Each measurement starts with a request of each kind on a Synapse started just for it (its caches cold, as at a
/// sign-in after the server has been busy elsewhere), then three more of each on that server (warm), timed from the
/// request to the answer's last byte. Two accounts: `SynapseLargeAccount.Shape.firstSyncMeasurement` (500 rooms) and
/// the same with 2,000 rooms. A report suite (`.reportRun`): it prints `sliding-probe:` lines and writes
/// `sliding-probe-<rooms>.json` in `FABRIC_REPORT_DIR`, and fails only when a request fails.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SlidingSyncProbeReportTests {
    @Test(arguments: [500, 2_000]) func classicSkeletonAgainstAFirstSlidingPage(rooms: Int) async throws {
        // Arrange
        let shape = SynapseLargeAccount.Shape(users: 150, rooms: rooms, encryptedRooms: 50, directRooms: 20)
        let account = try await SynapseLargeAccount.prepare(shape)

        // Act
        var figures: [String: Any] = ["rooms": rooms]
        for kind in ProbeKind.allCases {
            let instance = try await SynapseInstance.start(account.options(storage: .postgres))
            let outcome: Result<[ProbeTiming], any Error>
            do {
                var timings = [try await Self.time(kind, on: instance, as: account.manifest.main)]
                for _ in 0..<3 {
                    timings.append(try await Self.time(kind, on: instance, as: account.manifest.main))
                }
                outcome = .success(timings)
            } catch {
                outcome = .failure(error)
            }
            await instance.stop()
            let timings = try outcome.get()
            figures[kind.rawValue] = timings.map { ["seconds": $0.seconds, "bytes": $0.bytes, "rooms": $0.rooms] }
        }
        let data = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
        print("sliding-probe: \(String(decoding: data, as: UTF8.self))")
        if let folder = ProcessInfo.processInfo.environment["FABRIC_REPORT_DIR"] {
            let file = URL(filePath: folder, directoryHint: .isDirectory).appending(path: "sliding-probe-\(rooms).json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }

        // Assert
        let pages = try #require(figures[ProbeKind.firstSlidingPage.rawValue] as? [[String: Any]])
        #expect(pages.allSatisfy { ($0["rooms"] as? Int) == 60 })
    }

    /// Times one request of `kind` as `account` on `instance`.
    private static func time(_ kind: ProbeKind, on instance: SynapseInstance, as account: TestAccount) async throws -> ProbeTiming {
        let clock = ContinuousClock()
        let start = clock.now
        let response = try await instance.request(kind.request, as: account)
        let elapsed = start.duration(to: clock.now)
        guard response.status == 200 else {
            throw ProbeFailure.refused(kind.rawValue, status: response.status, body: String(decoding: response.body.prefix(400), as: UTF8.self))
        }
        let root = try JSONDocument.parse(Array(response.body)).root
        let rooms: Int =
            switch kind {
            case .classicSkeleton: (try? root.member("rooms").member("join").members().count) ?? 0
            case .firstSlidingPage, .secondSlidingPage: (try? root.member("rooms").members().count) ?? 0
            }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return ProbeTiming(seconds: (seconds * 1_000).rounded() / 1_000, bytes: response.body.count, rooms: rooms)
    }
}

/// The requests measured.
private enum ProbeKind: String, CaseIterable {
    /// Fabric's skeleton: every room, summary state types, one timeline event.
    case classicSkeleton = "classic_skeleton"
    /// The first sliding page: the 60 most recent rooms, the same state types, one timeline event.
    case firstSlidingPage = "sliding_first_page"
    /// The next 60.
    case secondSlidingPage = "sliding_second_page"

    /// The request.
    var request: RawAdminRequest {
        switch self {
        case .classicSkeleton:
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/sync",
                query: ["filter": SyncFilter.skeleton(.initialLogin).text, "timeout": "0", "set_presence": "online", "use_state_after": "true"])
        case .firstSlidingPage: Self.sliding(0, 59)
        case .secondSlidingPage: Self.sliding(60, 119)
        }
    }

    /// A sliding request without a position for the rooms ranked `first` to `last` by recency.
    private static func sliding(_ first: Int, _ last: Int) -> RawAdminRequest {
        let state: [JSONValue] = SummaryStateTypes.types.compactMap { type in
            switch type {
            case "m.room.member": nil
            case "m.space.child", "m.space.parent": [.string(type), "*"]
            default: [.string(type), ""]
            }
        } + [["m.room.member", "$LAZY"], ["m.room.member", "$ME"]]
        let list: JSONValue = [
            "ranges": [[.number(JSONNumber(first)), .number(JSONNumber(last))]], "timeline_limit": 1, "required_state": .array(state),
        ]
        return RawAdminRequest(
            method: .post, path: "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync", query: ["timeout": "0"],
            body: ["lists": ["rooms": list]])
    }
}

/// One timed request.
private struct ProbeTiming {
    /// From the request to the answer's last byte.
    let seconds: Double
    /// The answer's size.
    let bytes: Int
    /// The rooms it carried.
    let rooms: Int
}

/// A request the server refused.
private enum ProbeFailure: Error {
    /// Not 200, with the start of the body.
    case refused(String, status: Int, body: String)
}
