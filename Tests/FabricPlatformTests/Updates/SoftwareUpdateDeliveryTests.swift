@testable import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct SoftwareUpdateDeliveryTests {
    @Test(arguments: [UpdateRole.app, .worker])
    func optedInUpdateCompletesAnAtoBRehearsal(_ role: UpdateRole) async throws {
        let fixture = try DeliveryFixture(window: role == .app ? .visible : .quit)
        await fixture.coordinator.tick(role: role)
        await fixture.coordinator.tick(role: role)
        #expect(await fixture.lookup.requests == 2)
        #expect(await fixture.fetcher.count == 1)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.new)
        #expect(await fixture.bundle.runtime.resumes == [.init(intent: fixture.bundle.intent, stamp: fixture.bundle.new.stamp)])
    }

    @Test func automationOffRetainsTheOfferAndManualInstallIsLimitedToThatOffer() async throws {
        let fixture = try DeliveryFixture()
        try await fixture.coordinator.setInstalls(false)
        await fixture.coordinator.checkNow()
        #expect(await fixture.fetcher.count == 0)
        let offered = await fixture.coordinator.snapshot().offer
        let offer = try #require(offered)
        try await fixture.coordinator.setChecks(false)
        try await fixture.coordinator.installOnce(offer.identity)
        #expect(await fixture.fetcher.count == 1)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.new)
        let prefs = await fixture.coordinator.snapshot().preferences
        #expect(!prefs.checks && !prefs.installs)
    }

    @Test func onlyAnActiveWorkerDownloadReportsProgress() async throws {
        // Arrange
        let fixture = try DeliveryFixture()
        try await fixture.coordinator.setInstalls(false)
        await fixture.coordinator.checkNow()
        let snapshot = await fixture.coordinator.snapshot()
        let offer = try #require(snapshot.offer)
        let directory = fixture.store.root.appending(path: "Download")
        try UpdateFiles.makePrivateDirectory(directory)
        let partial = PartialUpdate(identity: offer.identity, validator: nil, modified: .distantPast)
        try UpdateFiles.write(partial, to: directory.appending(path: "partial.json"))
        try Data([1]).write(to: directory.appending(path: "installer.dmg"))
        // Act
        let idle = await fixture.coordinator.snapshot()
        let lock = try fixture.store.checkLock()
        let lease = try #require(lock)
        defer { withExtendedLifetime(lease) {} }
        let active = await fixture.coordinator.snapshot()
        // Assert
        #expect(idle.status == .available(offer))
        #expect(active.status == .downloading(offer, received: 1))
    }

    @Test func changedLatestOrOutageBeforeExchangeKeepsRunningVersion() async throws {
        for fault in [true, false] {
            let fixture = try DeliveryFixture()
            await fixture.bundle.runtime.onDrain {
                if fault {
                    await fixture.lookup.fail(.unavailable)
                } else {
                    try await fixture.lookup.respond(ReleaseFixture.response(tag: "v1.11.0"))
                }
            }
            await fixture.coordinator.checkNow()
            #expect(await fixture.lookup.requests == 2)
            #expect(try fixture.bundle.installation.journal()?.phase == .aborted)
            #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.old)
        }
    }

    @Test func aSettingChangeDuringDrainWinsBeforeExchange() async throws {
        let fixture = try DeliveryFixture()
        await fixture.bundle.runtime.onDrain { try await fixture.coordinator.setInstalls(false) }
        await fixture.coordinator.checkNow()
        #expect(await fixture.fetcher.count == 1)
        #expect(await fixture.coordinator.snapshot().preferences.installs == false)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.old)
        #expect(try fixture.bundle.installation.journal()?.phase == .aborted)
    }

    @Test func snoozingRetainsTheStagedAppAndExplicitInstallOverridesTheWait() async throws {
        let fixture = try DeliveryFixture(window: .visible)
        await fixture.bundle.runtime.setSafeFor(.seconds(599))
        await fixture.coordinator.checkNow()
        let offered = await fixture.coordinator.snapshot().offer
        let offer = try #require(offered)
        #expect(await fixture.coordinator.snapshot().status == .waiting(offer, .activeSession))
        #expect(await fixture.fetcher.count == 1)
        try await fixture.coordinator.snooze(offer.identity)
        #expect(await fixture.coordinator.snapshot().deferred)
        await fixture.bundle.runtime.setSafeFor(.seconds(600))
        await fixture.coordinator.tick(role: .app)
        #expect(try fixture.bundle.installation.journal() == nil)
        try await fixture.coordinator.installOnce(offer.identity)
        #expect(await fixture.fetcher.count == 1)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.new)
    }

    @Test func twoFailedBootstrapsSuppressAutomaticRetryButManualRetryCanInstall() async throws {
        let probe = FixtureBootstrap()
        let fixture = try DeliveryFixture(probe: { _, _ in try await probe.run() })
        await fixture.coordinator.checkNow()
        await fixture.coordinator.tick(role: .worker)
        await fixture.coordinator.tick(role: .worker)
        #expect(await probe.count == 2)
        #expect(await fixture.fetcher.count == 1)
        #expect(await fixture.coordinator.snapshot().status == .failed(.couldNotVerify))
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.old)
        let offered = await fixture.coordinator.snapshot().offer
        let offer = try #require(offered)
        await probe.allow()
        try await fixture.coordinator.installOnce(offer.identity)
        #expect(await probe.count == 3)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == fixture.bundle.new)
    }

    @Test func fixtureValidationRejectsWrongBuildAndAnExternalLink() async throws {
        let fixture = try DeliveryFixture()
        let staged = fixture.bundle.installation.stagedApp(fixture.bundle.stage)
        let old = fixture.bundle.old
        try ExchangeFixture.write(UpdateBundle(stamp: "new", version: fixture.bundle.new.version, build: old.build), at: staged)
        await fixture.coordinator.checkNow()
        #expect(try fixture.bundle.installation.journal() == nil)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == old)

        try ExchangeFixture.write(fixture.bundle.new, at: staged)
        let outside = try TestScratch.newFolder(named: "outside")
        try FileManager.default.createSymbolicLink(at: staged.appending(path: "Contents/escape"), withDestinationURL: outside)
        await fixture.coordinator.checkNow()
        #expect(try fixture.bundle.installation.journal() == nil)
        #expect(try fixture.bundle.validator.validate(fixture.bundle.installation.target) == old)
    }
}

private struct DeliveryFixture {
    let store: UpdateDeviceStore
    let bundle: ExchangeFixture
    let coordinator: UpdateCoordinator
    let lookup = ReleaseFixtureSource()
    let fetcher = FixtureUpdateFetcher()

    init(window: UpdateWindowIntent = .quit, probe: @escaping UpdateExchange.Probe = { _, _ in }) throws {
        let fixture = try ExchangeFixture(window: window)
        bundle = fixture
        let root = try TestScratch.newFolder(named: "device-updater")
        store = try UpdateDeviceStore(root: root.appending(path: "state"))
        var preferences = UpdatePreferences()
        preferences.setInstalls(true)
        try store.save(preferences)
        let clock = UpdateTestClock().clock
        let mounted = FixtureDiskImage(app: fixture.installation.stagedApp(fixture.stage))
        let stage = UpdateStaging(installation: fixture.installation, images: mounted, validator: fixture.validator)
        let engine = fixture.engine(probe: probe)
        let delivery = UpdateDelivery(store: store, source: lookup, staging: stage, exchange: engine, fetcher: fetcher,
                                      installed: ReleaseFixture.installed, architecture: .arm64, clock: clock,
                                      unmetered: { true })
        coordinator = UpdateCoordinator(store: store, lookup: lookup, installed: ReleaseFixture.installed,
                                        architecture: .arm64, clock: clock, canonical: fixture.installation.target, mayCheck: true,
                                        delivery: delivery, sameRunningBuild: {
            (try? fixture.validator.validate(fixture.installation.target)) == fixture.old
        })
    }
}

private struct FixtureDiskImage: UpdateImageMounting {
    let app: URL
    func withMountedApp<T: Sendable>(_ image: URL, use: @Sendable (URL) throws -> T) async throws -> T { try use(app) }
}

private actor FixtureUpdateFetcher: UpdateFetching {
    private(set) var count = 0

    func download(_ offer: UpdateOffer, into directory: URL, manual: Bool, progress: @Sendable (Int64) throws -> Void) async throws -> URL {
        count += 1
        let url = directory.appending(path: "fixture.dmg")
        try ReleaseFixture.bytes.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try progress(Int64(ReleaseFixture.bytes.count))
        return url
    }
}


private actor FixtureBootstrap {
    private(set) var count = 0
    private var allowed = false

    func allow() { allowed = true }

    func run() throws {
        count += 1
        if !allowed { throw UpdateProblem.couldNotVerify }
    }
}
