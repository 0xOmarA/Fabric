import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

/// Request storms against dead servers and failing resources are bounded by the coordinator's breakers and
/// negative cache (C51, C75), counted on the wire by the fault proxy in front of tuwunel.
struct BreakerIntegrationTests {
    /// A remote server that the proxy reports in every `/keys/query` `failures` map is asked about at most
    /// twice per ten minutes once its breaker has backed off: a key tracker that would query every 30 s
    /// (EI's role, played by the test) asks `admission(for:)` before batching the server's users and reports
    /// each batch's `failures`. The first ten minutes hold the three failures that open the breaker plus its
    /// growing probes; users of the live server are queried in every batch; when the `failures` entry is
    /// removed, the next probe closes the breaker and the users are queried again at the tracker's pace.
    @Test(.timeLimit(.minutes(5)))
    func deadRemoteServerYieldsAtMostTwoKeyQueriesPerTenMinutes() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-breaker")) { fixture in
            // Arrange
            let dead = try ServerName("dead.test")
            let deadUser = "@bob:dead.test"
            let failing = try await fixture.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.set(path: "failures", value: ["dead.test": .object(JSONObject())])]))
            let tracker = KeyTracker(fixture: fixture, dead: dead, deadUser: deadUser)

            // Act
            let failingPhase = try await tracker.run(ticks: 120)
            try await fixture.proxy.removeRule(failing)
            try await fixture.proxy.addRule(ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"), .rewrite([.delete(path: "failures")]))
            let recoveryPhase = try await tracker.run(ticks: 130)

            // Assert
            let firstWindow = failingPhase.filter { $0.minute < 10 && $0.includedDead }.count
            let laterWindows = (1..<6).map { window in
                failingPhase.filter { $0.minute >= window * 10 && $0.minute < (window + 1) * 10 && $0.includedDead }.count
            }
            #expect(firstWindow <= 7)
            #expect(laterWindows.allSatisfy { $0 <= 2 }, "dead-server queries per ten minutes: \(laterWindows)")
            #expect(failingPhase.allSatisfy { $0.liveUserQueried })
            guard let recovered = recoveryPhase.firstIndex(where: { $0.includedDead && !$0.deadFailed }) else {
                Issue.record("the breaker never closed after the failures entry was removed")
                return
            }
            #expect(recoveryPhase[recovered...].prefix(4).allSatisfy { $0.includedDead })
        }
    }

    /// A thumbnail that answers 500 is fetched at most five times in any hour after its first failure: the
    /// negative cache answers meanwhile with backoffs of 1, 2, 4, 8, 16 and 32 minutes, though a view asks every
    /// 10 s. After a wake the server error is forgotten and the next view request reaches the server, which now
    /// answers (the image loads without reopening the room).
    @Test(.timeLimit(.minutes(5)))
    func thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-thumbnail")) { fixture in
            // Arrange
            let uri = try await fixture.upload(Data(Self.onePixelPNG))
            let failing = try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v1/media/thumbnail/"),
                .replace(ReplacementResponse(status: 500, body: .text("<html>Internal Server Error</html>"), contentType: "text/html"), forward: .never))
            let endpoint = GetContentThumbnailAuthed(serverName: uri.server, mediaId: uri.mediaId, width: 96, height: 96, methodParameter: .crop)
            let options = ReadOptions(
                base: fixture.options(.visible), negativeCaching: .key(.media(MediaCacheKey(uri: uri, variant: .thumbnail(.crop96, .still)))))
            var requestMinutes: [Int] = []

            // Act
            for tick in 0..<(3 * 360) {
                let before = try await Self.thumbnailRequests(fixture)
                _ = await netOutcome { () throws(NetworkFailure) in
                    try await fixture.coordinator.read(endpoint, scope: fixture.scope, options: options)
                }
                if try await Self.thumbnailRequests(fixture) > before {
                    requestMinutes.append(tick * 10 / 60)
                }
                fixture.clocks.advanceAwake(by: .seconds(10))
            }
            try await fixture.proxy.removeRule(failing)
            let beforeWake = try await Self.thumbnailRequests(fixture)
            fixture.network.yield(.wake)
            await fixture.settle()
            let afterWake = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(endpoint, scope: fixture.scope, options: options)
            }

            // Assert
            let perHour = (0..<3).map { hour in requestMinutes.filter { $0 >= hour * 60 + 1 && $0 <= (hour + 1) * 60 }.count }
            #expect(requestMinutes.first == 0)
            #expect(perHour.allSatisfy { $0 <= 5 }, "requests per hour after the first failure: \(perHour)")
            #expect(perHour[0] >= 1)
            #expect(try await Self.thumbnailRequests(fixture) == beforeWake + 1)
            #expect(afterWake.networkFailure == nil)
        }
    }

    /// Thumbnail requests the proxy has seen.
    static func thumbnailRequests(_ fixture: NetFixture) async throws -> Int {
        try await fixture.proxy.counters().requests.filter { $0.key.hasPrefix("GET /_matrix/client/v1/media/thumbnail/") }.values.reduce(0, +)
    }

    /// A 1×1 transparent PNG.
    static let onePixelPNG: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x02, 0x00, 0x00, 0x05, 0x00, 0x01, 0xE2, 0x26, 0x05, 0x9B, 0x00, 0x00, 0x00, 0x00,
        0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]
}

/// The test's stand-in for EI's device tracker: every 30 s of the coordinator's clock it queries the keys of
/// alice and, when the breaker admits it, of a user on the dead server, and reports the server's outcome.
struct KeyTracker: Sendable {
    /// The fixture.
    let fixture: NetFixture
    /// The dead server.
    let dead: ServerName
    /// Its user.
    let deadUser: String

    /// Runs `ticks` batches, 30 s apart, and returns what each did.
    func run(ticks: Int) async throws -> [KeyBatch] {
        var batches: [KeyBatch] = []
        for _ in 0..<ticks {
            let minute = Int(fixture.clocks.continuous.now.offset.components.seconds / 60)
            let admitted: Bool =
                switch fixture.coordinator.breakers.admission(for: dead) {
                case .admitted, .probe: true
                case .blocked: false
                }
            let users = [fixture.alice.userID.rawValue] + (admitted ? [deadUser] : [])
            let query = QueryKeys(
                request: QueryKeysRequest(deviceKeys: JSONMap(Dictionary(uniqueKeysWithValues: users.map { (JSONKey($0), [String]()) }))))
            let answer = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(query, scope: fixture.scope, options: ReadOptions(base: fixture.options(.maintenance)))
            }
            let response = try answer.get().value
            let deadFailed = response.failures?.entries[JSONKey(dead.rawValue)] != nil
            if admitted {
                fixture.coordinator.breakers.record(RemoteServerOutcome(server: dead, result: deadFailed ? .failed : .succeeded))
            }
            batches.append(
                KeyBatch(
                    minute: minute, includedDead: admitted, deadFailed: deadFailed, liveUserQueried: users.contains(fixture.alice.userID.rawValue)))
            fixture.clocks.advanceAwake(by: .seconds(30))
        }
        return batches
    }
}

/// One batch of the key tracker.
struct KeyBatch: Sendable {
    /// The coordinator-clock minute it ran at.
    let minute: Int
    /// Whether the dead server's user was in it.
    let includedDead: Bool
    /// Whether `failures` named the dead server.
    let deadFailed: Bool
    /// Whether alice, on the live server, was in the batch that the server answered.
    let liveUserQueried: Bool
}
