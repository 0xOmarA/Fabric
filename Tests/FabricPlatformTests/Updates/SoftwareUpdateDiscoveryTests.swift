@testable import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricCore
import Foundation
import Synchronization
import Testing

@Suite(.scratchDirectory)
struct SoftwareUpdateDiscoveryTests {
    /// Release and development bundles can discover stable updates. Installer rehearsals use explicit fixture wiring.
    @Test(arguments: Channel.allCases)
    func discoveryUsesTheRealAppIdentities(_ channel: Channel) async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "updates-identity")
        let app = root.appending(path: "Fabric.app")
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": channel.bundleIdentifier, "CFBundleShortVersionString": "1.0.0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: app))

        // Act
        let coordinator = try #require(UpdateCoordinator.production(bundle: bundle, root: root, time: .system))
        let snapshot = await coordinator.snapshot()

        // Assert
        #expect(snapshot.canCheck == channel.isReal)
        #expect(!snapshot.canInstall)
        #expect(snapshot.preferences.checks && snapshot.preferences.installs)
    }

    @Test func stableTagsOrderNumericallyAndIgnoreTitleDateAndReleaseID() throws {
        let newer = try ReleaseFixture.select(ReleaseFixture.response(title: "v0.0.1", id: 1))
        #expect(newer.offer?.version == UpdateVersion("1.10.0"))
        #expect(try ReleaseFixture.select(ReleaseFixture.response(tag: "v1.9.9", id: 9_999)) == .current)
        #expect(try ReleaseFixture.select(ReleaseFixture.response(tag: "v1.2.99", id: 99_999)) == .ahead)
        #expect(UpdateVersion("1.10.0")! > UpdateVersion("1.9.9")!)
    }

    @Test(arguments: ["v1.10", "v01.10.0", "v1.١٠.0", "v1.10.0-rc.1", "v1.10.0+1", "test-2026-12-02", "v4294967296.0.0", "1.10.0"])
    func noncanonicalLatestIsRejected(_ tag: String) throws {
        let response = try ReleaseFixture.response(tag: tag)
        #expect(throws: UpdateProblem.invalidRelease) { try ReleaseFixture.select(response) }
    }

    @Test func refusesDraftPrereleaseAndMissingFlags() throws {
        let draft = try ReleaseFixture.response(draft: true)
        let rc = try ReleaseFixture.response(prerelease: true)
        let missing = Data(#"{"id":1,"prerelease":false,"tag_name":"v1.10.0","assets":[]}"#.utf8)
        for response in [draft, rc, missing] {
            #expect(throws: UpdateProblem.invalidRelease) { try ReleaseFixture.select(response) }
        }
    }

    @Test func selectsNativeBeforeUniversalAndRejectsAmbiguousOrUnverifiedAssets() throws {
        let native = ReleaseFixture.asset(architecture: .arm64)
        let universal = ReleaseFixture.asset(id: 101, architecture: .universal)
        #expect(try ReleaseFixture.select(ReleaseFixture.response(assets: [universal, native])).offer?.identity.assetID == 100)
        #expect(try ReleaseFixture.select(ReleaseFixture.response(assets: [universal])).offer?.identity.assetID == 101)
        var untrusted = native
        untrusted["browser_download_url"] = "https://example.invalid/Fabric-1.10.0-macos-arm64.dmg"
        var noDigest = native
        noDigest.removeValue(forKey: "digest")
        var incomplete = native
        incomplete["state"] = "starter"
        for assets in [[native, native], [untrusted], [noDigest], [incomplete]] {
            let response = try ReleaseFixture.response(assets: assets)
            #expect(throws: UpdateProblem.invalidRelease) { try ReleaseFixture.select(response) }
        }
    }

    @Test func notesEditsPreserveIdentityAndBoundText() throws {
        let previous = try #require(ReleaseFixture.select(ReleaseFixture.response(notes: "Version history")).offer)
        let edited = try #require(ReleaseFixture.select(ReleaseFixture.response(notes: String(repeating: "🦊", count: 2_000))).offer)
        #expect(previous.identity == edited.identity)
        #expect(edited.notes.utf8.count == 4096)
        #expect(edited.notesURL.absoluteString == "https://github.com/0xOmarA/Fabric/releases/tag/v1.10.0")
    }

    @Test func aManualCheckPreservesFalseAndRateLimitsRemainInForce() async throws {
        let root = try TestScratch.newFolder(named: "updates")
        let clock = UpdateTestClock()
        let lookup = ReleaseFixtureSource()
        let coordinator = try makeCoordinator(root, clock: clock, lookup: lookup)

        #expect(await coordinator.snapshot().preferences.installs)
        try await coordinator.setInstalls(false)
        try await coordinator.setChecks(false)
        await coordinator.tick(role: .worker)
        #expect(await lookup.requests == 0)
        await lookup.fail(.rateLimited(clock.wall().addingTimeInterval(300)))
        await coordinator.checkNow()
        await coordinator.checkNow()
        #expect(await lookup.requests == 1)
        let restarted = try makeCoordinator(root, clock: clock, lookup: lookup)
        #expect(await restarted.snapshot().lastSuccess == nil)
        #expect(await restarted.snapshot().status == .failed(.rateLimited(clock.wall().addingTimeInterval(300))))
        clock.advance(by: 301)
        await lookup.fail(nil)
        await restarted.checkNow()
        let found = await restarted.snapshot()
        #expect(found.offer?.version == UpdateVersion("1.10.0"))
        #expect(!found.preferences.checks && !found.preferences.installs)
        try await restarted.setChecks(true)
        #expect(await restarted.snapshot().preferences.installs == false)
    }

    @Test func onlyOneHourlyCheckRunsAfterLongAbsenceAndGuiDefersToWorker() async throws {
        let root = try TestScratch.newFolder(named: "updates")
        let clock = UpdateTestClock()
        let lookup = ReleaseFixtureSource()
        let app = try makeCoordinator(root, clock: clock, lookup: lookup)
        let worker = try makeCoordinator(root, clock: clock, lookup: lookup)
        await app.tick(role: .app, workerRunning: true)
        #expect(await lookup.requests == 0)
        await worker.tick(role: .worker)
        await worker.tick(role: .worker)
        #expect(await lookup.requests == 1)
        clock.advance(by: 3 * 86_400)
        async let gui: Void = app.tick(role: .app)
        async let agent: Void = worker.tick(role: .worker)
        _ = await (gui, agent)
        await app.tick(role: .app)
        #expect(await lookup.requests == 2)
    }

    @Test func failedAttemptKeepsTheLastSuccessfulCheckAndCachedOffer() async throws {
        let root = try TestScratch.newFolder(named: "updates")
        let clock = UpdateTestClock()
        let lookup = ReleaseFixtureSource()
        let coordinator = try makeCoordinator(root, clock: clock, lookup: lookup)
        await coordinator.checkNow()
        let previous = await coordinator.snapshot()
        clock.advance(by: 100)
        await lookup.fail(.unavailable)
        await coordinator.checkNow()
        let failed = await coordinator.snapshot()
        #expect(failed.status == .failed(.unavailable))
        #expect(failed.lastSuccess == previous.lastSuccess)
        #expect(failed.offer == previous.offer)
    }

    @Test func allowsOnlyApprovedReleaseRedirectsAndAtMostFive() throws {
        let native = try #require(ReleaseFixture.select(ReleaseFixture.response()).offer?.asset)
        let redirects = UpdateAssetRedirects()
        let approved = try #require(URL(string: "https://release-assets.githubusercontent.com/signed?token=fixture"))
        #expect(!redirects.allow(URL(string: "https://release-assets.githubusercontent.com.evil.invalid/signed")!, original: native))
        #expect(!redirects.allow(URL(string: "http://release-assets.githubusercontent.com/signed")!, original: native))
        for _ in 0..<5 { #expect(redirects.allow(approved, original: native)) }
        #expect(!redirects.allow(approved, original: native))
    }

    private func makeCoordinator(_ root: URL, clock: UpdateTestClock, lookup: ReleaseFixtureSource) throws -> UpdateCoordinator {
        let store = try UpdateDeviceStore(root: root.appending(path: "state"))
        return UpdateCoordinator(store: store, lookup: lookup, installed: ReleaseFixture.installed, architecture: .arm64,
                                 clock: clock.clock, canonical: root.appending(path: "Fabric.app"), mayCheck: true, sameRunningBuild: { true })
    }
}

enum ReleaseFixture {
    static let installed = UpdateVersion("1.9.9")!
    static let bytes = Data("fixture installer".utf8)

    static func asset(id: Int = 100, architecture: UpdateArchitecture = .arm64, tag: String = "v1.10.0",
                      bytes: Data = Self.bytes) -> [String: Any] {
        let filename = "Fabric-\(tag.dropFirst())-macos-\(architecture.rawValue).dmg"
        return ["id": id, "name": filename, "state": "uploaded", "size": bytes.count,
                "digest": UpdateDigest.sha256(bytes),
                "browser_download_url": "https://github.com/0xOmarA/Fabric/releases/download/\(tag)/\(filename)"]
    }

    static func response(tag: String = "v1.10.0", title: String = "Fabric", id: Int = 10, notes: String = "",
                         draft: Bool = false, prerelease: Bool = false, assets: [[String: Any]]? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "id": id, "draft": draft, "prerelease": prerelease, "tag_name": tag, "name": title,
            "published_at": "2031-01-01T00:00:00Z", "body": notes, "assets": assets ?? [asset(tag: tag)],
        ])
    }

    static func select(_ response: Data) throws -> LatestUpdate {
        try GitHubLatestRelease.select(response, installed: installed, architecture: .arm64)
    }
}

actor ReleaseFixtureSource: UpdateLookingUp {
    private(set) var requests = 0
    private var problem: UpdateProblem?
    private var response: Data?

    func fail(_ problem: UpdateProblem?) { self.problem = problem }
    func respond(_ response: Data) { self.response = response }

    func latest(cached: LatestResponse?, installed: UpdateVersion, architecture: UpdateArchitecture) async throws -> (LatestUpdate, LatestResponse) {
        requests += 1
        if let problem { throw problem }
        let body = try response ?? ReleaseFixture.response()
        return (try GitHubLatestRelease.select(body, installed: installed, architecture: architecture),
                LatestResponse(body: body, etag: "\"fixture\"", modified: nil))
    }
}

final class UpdateTestClock: Sendable {
    private let seconds = Mutex(TimeInterval(0))
    private let time = ManualTimeSource().timeSource
    private static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    var clock: UpdateClock { UpdateClock(wall: { self.wall() }, jitter: { _ in 0 }, uptime: { self.seconds.withLock { $0 } }, boot: [1],
                     sleep: { duration in try await OpenedClock.continuous(of: self.time).sleep(for: duration) }) }
    func wall() -> Date { Self.epoch.addingTimeInterval(seconds.withLock { $0 }) }
    func advance(by delta: TimeInterval) { seconds.withLock { $0 += delta } }
}
