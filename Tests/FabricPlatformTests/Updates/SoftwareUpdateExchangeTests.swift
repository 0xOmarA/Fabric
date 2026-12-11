import Darwin
@testable import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct SoftwareUpdateExchangeTests {
    @Test func safeWindowsAndVetoes() {
        #expect(runtimeState(gui: true, idle: 599).blocker(manual: false) == .activeSession)
        #expect(runtimeState(gui: true, idle: 600).blocker(manual: false) == nil)
        #expect(runtimeState(gui: false, idle: 59).blocker(manual: false) == .activeSession)
        #expect(runtimeState(gui: false, idle: 60).blocker(manual: false) == nil)
        #expect(runtimeState(gui: true, idle: 1).blocker(manual: true) == nil)
        #expect(runtimeState(gui: true, idle: 600, call: true).blocker(manual: true) == .call)
        #expect(runtimeState(gui: true, idle: 600, canCheckpoint: false).blocker(manual: true) == .finishingWork)
        #expect(runtimeState(gui: false, idle: 60, lowPower: true).blocker(manual: false) == .power)
        #expect(runtimeState(gui: false, idle: 60, lowPower: true).blocker(manual: true) == nil)
        #expect(runtimeState(gui: false, idle: 60, critical: true).blocker(manual: true) == .power)
    }

    @Test(arguments: [UpdateWindowIntent.visible, .hidden, .windowless, .quit])
    func authorizedExchangePreservesLaunchIntentAndRaisesDataBarrier(_ window: UpdateWindowIntent) async throws {
        let fixture = try ExchangeFixture(window: window)
        let engine = fixture.engine { target, build throws in
            #expect(try fixture.validator.validate(target) == build)
            #expect(try fixture.installation.journal()?.phase == .exchanged)
            #expect(try fixture.installation.admit(stamp: build.stamp) == nil)
            #expect(try fixture.installation.admit(stamp: fixture.old.stamp) == nil)
        }
        try await fixture.install(engine)
        #expect(try fixture.installation.journal()?.phase == .finished)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.new)
        #expect(try fixture.installation.admit(stamp: fixture.new.stamp) != nil)
        #expect(try fixture.installation.admit(stamp: fixture.old.stamp) == nil)
        #expect(await fixture.runtime.resumes == [.init(intent: fixture.intent, stamp: fixture.new.stamp)])
        #expect(!FileManager.default.fileExists(atPath: fixture.installation.stageDirectory(fixture.stage).path))
    }

    @Test func oldReadersCauseAbortAndARespawnWaitsOutsideTheLock() async throws {
        let fixture = try ExchangeFixture()
        let admission = try fixture.installation.admit(stamp: fixture.old.stamp)
        let oldReader = try #require(admission)
        let engine = fixture.engine { _, _ in Issue.record("Bootstrap ran with an old reader") }
        await fixture.runtime.onDrain { () throws in
            #expect(try fixture.installation.admit(stamp: fixture.old.stamp) == nil)
        }
        await #expect(throws: UpdateProblem.busy) { try await fixture.install(engine) }
        withExtendedLifetime(oldReader) {}
        #expect(try fixture.installation.journal()?.phase == .aborted)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        #expect(await fixture.runtime.resumes == [.init(intent: fixture.intent, stamp: fixture.old.stamp)])
    }

    @Test func precommitWithdrawalAndPreferenceCancellationKeepOldCopy() async throws {
        let fixture = try ExchangeFixture()
        let engine = fixture.engine { _, _ in Issue.record("Bootstrap ran without fresh consent") }
        await #expect(throws: UpdateProblem.unavailable) {
            try await engine.install(id: fixture.stage, offer: fixture.offer, manual: false, revalidate: {
                throw UpdateProblem.unavailable
            }, commit: { _, _ in Issue.record("Commit ran without fresh metadata") })
        }
        await #expect(throws: CancellationError.self) {
            try await engine.install(id: fixture.stage, offer: fixture.offer, manual: false, revalidate: {}, commit: { _, _ in
                throw CancellationError()
            })
        }
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        #expect(try fixture.installation.journal()?.phase == .aborted)
    }

    @Test func twoReadersDrainAndRespawnParksUntilNewBuildIsPermitted() async throws {
        let fixture = try ExchangeFixture(window: .visible, workerAuthorized: true)
        let guiFolder = try TestScratch.newFolder(named: "gui")
        let workerFolder = try TestScratch.newFolder(named: "worker")
        let respawnFolder = try TestScratch.newFolder(named: "respawn")
        for folder in [guiFolder, workerFolder, respawnFolder] { try fixture.writePath(to: folder) }
        let gui = try PlatformChild.start(.updateReader, folder: guiFolder, namespace: fixture.old.stamp)
        let worker = try PlatformChild.start(.updateReader, folder: workerFolder, namespace: fixture.old.stamp)
        #expect(try await gui.marker("ready") == "running")
        #expect(try await worker.marker("ready") == "running")
        await fixture.runtime.onDrain {
            await gui.finish()
            await worker.finish()
            let respawn = try PlatformChild.start(.updateReader, folder: respawnFolder, namespace: fixture.old.stamp)
            #expect(try await respawn.marker("ready") == "parked")
        }
        try await fixture.install(fixture.engine { _, _ throws in
            #expect(try fixture.installation.admit(stamp: fixture.new.stamp) == nil)
        })
        let watch = try ChildWatch(folder: respawnFolder)
        defer { watch.stop() }
        let marker = respawnFolder.appending(path: "exited")
        var changes = watch.changes.makeAsyncIterator()
        while !FileManager.default.fileExists(atPath: marker.path) { _ = await changes.next() }
        #expect(try String(contentsOf: marker, encoding: .utf8) == "replaced")
        #expect(try fixture.installation.admit(stamp: fixture.new.stamp) != nil)
    }

    @Test func failedBootstrapRollsBackOnlyBeforeTheBarrier() async throws {
        let fixture = try ExchangeFixture()
        let engine = fixture.engine { _, _ in throw UpdateProblem.couldNotVerify }
        await #expect(throws: UpdateProblem.couldNotVerify) { try await fixture.install(engine) }
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        #expect(try fixture.installation.journal()?.phase == .aborted)
        #expect(await fixture.runtime.resumes == [.init(intent: fixture.intent, stamp: fixture.old.stamp)])
    }

    @Test func interruptionAfterPhysicalSwapBeforeJournalWriteRecovers() async throws {
        let fixture = try ExchangeFixture()
        var journal = try fixture.journal()
        journal.phase = .prepared
        try fixture.installation.save(journal)
        let folder = try TestScratch.newFolder(named: "coordinator")
        try fixture.writePath(to: folder)
        let child = try PlatformChild.start(.updateExchangeInterruption, folder: folder, namespace: "update")
        #expect(try await child.marker("swapped") == "yes")
        await child.finish()
        // The coordinator process exited without writing .exchanged, releasing both kernel locks.
        #expect(try fixture.installation.journal()?.phase == .prepared)
        try await fixture.engine { _, _ in }.recover()
        #expect(try fixture.installation.journal()?.phase == .finished)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.new)
    }

    @Test func interruptionDuringRollbackIsIdempotent() async throws {
        let fixture = try ExchangeFixture()
        var journal = try fixture.journal()
        journal.phase = .prepared
        try fixture.installation.save(journal)
        try fixture.installation.exchange(journal, forward: true)
        journal.phase = .rollingBack
        try fixture.installation.save(journal)
        try fixture.installation.exchange(journal, forward: false)
        let engine = fixture.engine { _, _ in Issue.record("An interrupted rollback bootstrapped") }
        await #expect(throws: UpdateProblem.couldNotVerify) { try await engine.recover() }
        try await engine.recover()
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.old)
        #expect(try fixture.installation.journal()?.phase == .aborted)
    }

    @Test func failedWorkerHealthAfterWritableBarrierRepairsForward() async throws {
        let fixture = try ExchangeFixture()
        await fixture.runtime.failResume(true)
        let engine = fixture.engine { _, _ in }
        await #expect(throws: UpdateProblem.needsRepair) { try await fixture.install(engine) }
        #expect(try fixture.installation.journal()?.phase == .dataMayOpen)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.new)
        #expect(try fixture.installation.admit(stamp: fixture.new.stamp) != nil)
        await fixture.runtime.failResume(false)
        try await engine.recover()
        #expect(try fixture.installation.journal()?.phase == .finished)
        #expect(try fixture.validator.validate(fixture.installation.target) == fixture.new)
    }

    @Test func manualReplacementDuringRecoveryIsNeverOverwritten() async throws {
        let fixture = try ExchangeFixture()
        var journal = try fixture.journal()
        journal.phase = .prepared
        try fixture.installation.save(journal)
        let manual = UpdateBundle(stamp: "external", version: UpdateVersion("1.11.0")!, build: 101)
        try ExchangeFixture.write(manual, at: fixture.installation.target)
        let engine = fixture.engine { _, _ in Issue.record("An unknown layout bootstrapped") }
        await #expect(throws: UpdateProblem.needsRepair) { try await engine.recover() }
        #expect(try fixture.validator.validate(fixture.installation.target) == manual)
        #expect(try fixture.installation.journal()?.phase == .repair)
    }

    @Test func refusesACanonicalTargetSymlink() throws {
        let parent = try TestScratch.newFolder(named: "Applications")
        let different = try TestScratch.newFolder(named: "Different.app")
        let bundle = parent.appending(path: "Fabric.app")
        try FileManager.default.createSymbolicLink(at: bundle, withDestinationURL: different)
        #expect(throws: UpdateProblem.protectedLocation) { try UpdateInstallation(target: bundle, allowedParent: parent) }
    }

    @Test(.enabled(if: geteuid() != 0))
    func readOnlyParentKeepsTheInstalledCopyAndCreatesNoControlDirectory() throws {
        let parent = try TestScratch.newFolder(named: "Applications").resolvingSymlinksInPath()
        let target = parent.appending(path: "Fabric.app")
        try ExchangeFixture.write(ExchangeFixture.old, at: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }
        #expect(throws: UpdateProblem.protectedLocation) { try UpdateInstallation(target: target, allowedParent: parent) }
        #expect(try FixtureUpdateValidator().validate(target) == ExchangeFixture.old)
        #expect(!FileManager.default.fileExists(atPath: parent.appending(path: ".Fabric.Update").path))
    }

    private func runtimeState(gui: Bool, idle: Int, call: Bool = false, canCheckpoint: Bool = true,
                              lowPower: Bool = false, critical: Bool = false) -> UpdateRuntimeState {
        UpdateRuntimeState(guiRunning: gui, systemIdle: .seconds(idle), workerSafeFor: .seconds(idle),
                           callActive: call, canCheckpoint: canCheckpoint, insufficientPower: critical, lowPowerMode: lowPower)
    }
}

struct ExchangeFixture: Sendable {
    static let old = UpdateBundle(stamp: "old", version: ReleaseFixture.installed, build: 99)
    static let new = UpdateBundle(stamp: "new", version: UpdateVersion("1.10.0")!, build: 100)
    let installation: UpdateInstallation
    let old = Self.old
    let new = Self.new
    let stage: UUID
    let offer: UpdateOffer
    let intent: UpdateResumeIntent
    let runtime: FixtureUpdateRuntime
    let validator = FixtureUpdateValidator()

    init(window: UpdateWindowIntent = .quit, workerAuthorized: Bool? = nil) throws {
        let root = try TestScratch.newFolder(named: "Applications").resolvingSymlinksInPath()
        let target = root.appending(path: "Fabric.app")
        try Self.write(old, at: target)
        installation = try UpdateInstallation(target: target, allowedParent: root)
        stage = try installation.userStage()
        try Self.write(new, at: installation.stagedApp(stage))
        offer = try #require(ReleaseFixture.select(ReleaseFixture.response()).offer)
        intent = UpdateResumeIntent(window: window, workerWasAuthorized: workerAuthorized ?? (window == .quit))
        runtime = FixtureUpdateRuntime(intent: intent)
    }

    static func write(_ build: UpdateBundle, at bundle: URL) throws {
        let contents = bundle.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try UpdateFiles.write(build, to: contents.appending(path: "fixture.json"))
    }

    func writePath(to folder: URL) throws {
        let path = installation.target.deletingLastPathComponent().path
        try path.write(to: folder.appending(path: "install-path"), atomically: true, encoding: .utf8)
    }

    func journal() throws -> UpdateInstallJournal {
        try installation.saveIntent(intent, for: stage)
        return try UpdateInstallJournal(id: stage, offer: offer.identity, old: old, new: new,
                                 oldNode: UpdateNode(directory: installation.target), newNode: UpdateNode(directory: installation.stagedApp(stage)),
                                 stageDirectory: UpdateNode(directory: installation.stageDirectory(stage)))
    }

    func engine(probe: @escaping UpdateExchange.Probe) -> UpdateExchange {
        UpdateExchange(installation: installation, validator: validator, runtime: runtime, probe: probe, clock: UpdateTestClock().clock)
    }

    func install(_ engine: UpdateExchange) async throws {
        try await engine.install(id: stage, offer: offer, manual: false, revalidate: {}, commit: { _, apply in try apply() })
    }
}

struct FixtureUpdateValidator: UpdateBundleValidating {
    func validate(_ bundle: URL) throws -> UpdateBundle {
        guard try bundle.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              let build = try UpdateFiles.read(bundle.appending(path: "Contents/fixture.json"), as: UpdateBundle.self, limit: 4096) else {
            throw UpdateProblem.couldNotVerify
        }
        return build
    }
}

actor FixtureUpdateRuntime: UpdateRuntime {
    struct Resume: Equatable {
        let intent: UpdateResumeIntent
        let stamp: String
    }

    let intent: UpdateResumeIntent
    private var shouldFail = false
    private var safeFor = Duration.seconds(600)
    private var drainHook: (@Sendable () async throws -> Void)?
    private(set) var resumes: [Resume] = []

    init(intent: UpdateResumeIntent) { self.intent = intent }
    func failResume(_ value: Bool) { shouldFail = value }
    func setSafeFor(_ value: Duration) { safeFor = value }
    func onDrain(_ hook: @escaping @Sendable () async throws -> Void) { drainHook = hook }
    func state() -> UpdateRuntimeState {
        UpdateRuntimeState(guiRunning: intent.window != .quit, systemIdle: safeFor, workerSafeFor: safeFor,
                           callActive: false, canCheckpoint: true, insufficientPower: false, lowPowerMode: false)
    }
    func prepare(_ transaction: UUID) -> UpdatePreparation {
        UpdatePreparation(intent: intent, runningRoles: runningRoles)
    }
    private var runningRoles: Set<UpdateRole> {
        var running: Set<UpdateRole> = []
        if intent.window != .quit { running.insert(.app) }
        if intent.workerWasAuthorized { running.insert(.worker) }
        return running
    }
    func drain(_ transaction: UUID) async throws -> [UpdateDrainAck] {
        try await drainHook?()
        return runningRoles.map { UpdateDrainAck(transaction: transaction, role: $0, stamp: ExchangeFixture.old.stamp, checkpointed: true) }
    }
    func readyToExchange(_ transaction: UUID, manual: Bool) -> Bool { true }
    func resume(_ intent: UpdateResumeIntent, expecting stamp: String) throws {
        if shouldFail { throw UpdateProblem.needsRepair }
        resumes.append(.init(intent: intent, stamp: stamp))
    }
}
