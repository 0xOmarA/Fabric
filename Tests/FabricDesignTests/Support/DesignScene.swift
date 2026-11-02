import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricUI
import Foundation

/// The production app role over a real server (DESIGN.md 5.2): the app's `AppComposition`, `AppProcess`, runtime,
/// stores, launch path and window, composed as ES's `AppScene` composes them (`InterfaceParts(presentation:
/// .offscreen, ...)`, a Keychain in memory, a quiet presenter, hand-driven frames), with one difference: the wire is
/// FabricNet's real transport to a local tuwunel behind the fault proxy. The account signs in through the sign-in
/// form's `SignInModel` with a password, so every message a render shows came through Fabric's sign-in, sync,
/// decryption and send paths. Row 19's health tiers vary two parts (`DesignScenePresenter`, `DesignSceneStorage`): a
/// presenter whose permission is denied, and a data root on a small disk image the scene can fill.
///
/// A scene is used through `DesignScene.run(_:_:)`, which stops tuwunel, the proxy, the peers and the app whatever
/// the body does, and returns every process the scene started so a test can check none outlived it.
@MainActor
final class DesignScene {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy Fabric's requests go through.
    let proxy: FaultProxy
    /// The account Fabric signs in as.
    let me: TestAccount
    /// The data root.
    let paths: FabricPaths
    /// The disk image the data root lives on, for a scene composed with `DesignSceneStorage.diskImage`.
    let disk: DiskImage?
    /// The Keychain.
    let keychain = MemoryKeychain()
    /// The Keychain namespace of the scene.
    let namespace: KeychainNamespace
    /// The launch milestones.
    let milestones = RecordedMilestones()
    /// The window's frames.
    let frames = HandFrames()
    /// The browser sheets the sign-in opens.
    let browser = ScriptedBrowser()
    /// The answers to the window's questions.
    let prompts = ScriptedPrompts()
    /// The operating-system parts.
    let system: AppSystem
    /// The AppKit parts.
    let parts: InterfaceParts
    /// The composed app role.
    let composition: AppComposition
    /// The processes the scene started, in order.
    private(set) var processes: [StartedProcess]
    /// The app role's run, once launched.
    private var appRun: Task<AppRunEnd, Never>?
    /// The design corpus, once seeded.
    private var corpus: DesignCorpus?
    /// Sign-in surfaces of further accounts, kept while they work.
    private var extraSignIns: [SignInSurface] = []
    /// The render-time states `canProduce(_:)` has shown this scene can produce: one that held once still holds, so a
    /// corpus wait that polls again does not start the servers and disk images of those checks again.
    var produced: Set<CorpusScenario> = []

    /// The scene's parts, composed but not launched, with `presenter`'s notification permission and the data root on
    /// `storage`.
    private init(instance: TuwunelInstance, proxy: FaultProxy, me: TestAccount, presenter: DesignScenePresenter, storage: DesignSceneStorage) throws {
        self.instance = instance
        self.proxy = proxy
        self.me = me
        processes = [
            StartedProcess(name: "tuwunel", processIdentifier: instance.process.processIdentifier),
            StartedProcess(name: "fault proxy", processIdentifier: proxy.host.processIdentifier),
        ]
        let exportFile = try TestScratch.newFolder(named: "design-export").appending(path: "fabric-logs.txt")
        let root: URL
        switch storage {
        case .scratch:
            disk = nil
            root = try TestScratch.newFolder(named: "design-app-root")
        case .diskImage:
            let image = try DesignDiskImages.create()
            disk = image
            root = image.mountPoint.appending(path: "app-root", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            } catch {
                image.detach()
                throw error
            }
        }
        paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        namespace = KeychainNamespace.testRun("w142-\(UUID().uuidString.prefix(8))")
        let notifications: any NotificationPresenter =
            switch presenter {
            case .quiet: QuietPresenter()
            case .denied: DeniedPresenter()
            }
        let time = TimeSource.system
        system = AppSystem(
            paths: paths, namespace: namespace, keychain: keychain, transport: systemTransport(appVersion: "design"), presenter: notifications,
            platformSignals: LocalOnlySignals(), systemEvents: NoSystemEvents(), inputIdle: RecentInput(), host: FixedHost(),
            build: BuildStamp(bytes: [1, 4, 2]), probe: NoHolderProbe(), registration: .skipped, migrations: .current, time: time,
            syncJitter: .random)
        parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: RecordedExports(), chooser: ChosenFile(url: exportFile), activator: RecordedActivations(),
            recording: milestones, time: time, clock: TimeSourceInstantClock(time), locale: Locale(identifier: "en_US_POSIX"), webSessions: browser, prompts: prompts,
            preferences: MemoryWindowPreferences(), calls: ScriptedCallMedia(), systemSettings: RecordedSettingsPanes(),
            timeZone: SystemTimeZone(center: NotificationCenter(), current: { .gmt }))
        composition = AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none)
    }

    /// Starts tuwunel of `variant` and the proxy, registers the account Fabric signs in as, runs `body` with the scene
    /// composed with `presenter` and `storage`, and stops everything (the app, the peers the body registered, the proxy,
    /// the server and the disk image) whatever `body` does. The result carries every process the scene started.
    ///
    /// A disk image is handed to `DesignDiskImages.release` once the scene is gone, which detaches it only when the
    /// app it composed holds no file on it any more: a store still open on a detached image makes the next disk-image
    /// scene of the process fail to create its own.
    static func run<Value>(
        _ variant: InstanceVariant = DesignScene.variant, account: DesignSceneAccount = .registered, presenter: DesignScenePresenter = .quiet,
        storage: DesignSceneStorage = .scratch, _ body: (DesignScene) async throws -> Value
    ) async throws -> DesignRun<Value> {
        let ended: SceneEnd<Value>
        do {
            /* The scene's scope ends with this block, so nothing of this function keeps the app alive past it. */
            let scene = try await compose(variant, account: account, presenter: presenter, storage: storage)
            ended = await scene.finish(body)
        }
        if let disk = ended.disk {
            do {
                try DesignDiskImages.release(disk)
            } catch {
                /* The body's own failure is the one the caller needs; a failed lsof comes second. */
                _ = try ended.outcome.get()
                throw error
            }
        }
        return DesignRun(value: try ended.outcome.get(), processes: ended.processes)
    }

    /// Starts tuwunel of `variant` and the proxy, registers the account and composes the scene, stopping what it
    /// started when a later step fails.
    private static func compose(
        _ variant: InstanceVariant, account: DesignSceneAccount, presenter: DesignScenePresenter, storage: DesignSceneStorage
    ) async throws -> DesignScene {
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL, hosting: .own)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let scene: DesignScene
        do {
            let me: TestAccount
            switch account {
            case .registered:
                _ = try await instance.admin()
                me = try await CorpusRegistration.register(localpart: "me-\(UUID().uuidString.prefix(6).lowercased())", on: instance)
            case .existing(let existing):
                me = existing
            }
            scene = try DesignScene(instance: instance, proxy: proxy, me: me, presenter: presenter, storage: storage)
        } catch {
            await proxy.stop()
            await instance.stop(retaining: .keep)
            throw error
        }
        return scene
    }

    /// Runs `body` with the scene and stops the app, the peers, the proxy and the server whatever it does; the disk
    /// image stays attached for `run` to release once the scene is gone.
    private func finish<Value>(_ body: (DesignScene) async throws -> Value) async -> SceneEnd<Value> {
        let outcome: Result<Value, any Error>
        do {
            outcome = .success(try await body(self))
        } catch {
            outcome = .failure(error)
        }
        await stop(keepingServer: outcome.isFailure)
        return SceneEnd(outcome: outcome, processes: processes, disk: disk)
    }

    /// The server every scene runs: link previews served from local fixtures (corpus row 6).
    nonisolated static let variant = InstanceVariant(suite: "design", previews: .localFixtures)

    /// Launches the app role and signs in through the sign-in form with the account's password, then waits until the
    /// window shows the account and the server holds its device's keys, so peers encrypt for it.
    func signIn() async throws -> AccountSession {
        composition.prepareWindow()
        let composition = composition
        let system = system
        appRun = Task { await composition.run(system) }
        try await settle("the first frame", timeout: .seconds(60)) { [milestones] in milestones.index(of: "firstFrame") != nil && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw DesignSceneFailure.noSignInForm
        }
        form.model.submitServer(proxy.url.absoluteString)
        try await settle("the server's sign-in methods", timeout: .seconds(60)) {
            if case .choosing = form.model.state { true } else { false }
        }
        form.model.signIn(user: me.userID.rawValue, password: me.password)
        try await settle("the signed-in account", timeout: .seconds(120)) { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        let device = session.surface.account.deviceId
        try await eventually("Fabric's device keys on the server", timeout: .seconds(120), interval: .milliseconds(100)) { [self] in
            try await runFrames()
            return try await CorpusRegistration.hasDeviceKeys(of: me.userID, device: device, asking: me, on: instance)
        }
        return session
    }

    /// The main window.
    var window: NSWindow? {
        composition.window?.window
    }

    /// The account Fabric shows.
    var account: AccountKey? {
        composition.window?.session?.surface.account.key
    }

    /// The shown account's session.
    func shownSession() -> AccountSession? {
        composition.window?.session
    }

    /// Seeds `rows` of the design corpus (DESIGN.md 5.2) with Fabric acting through the shown account, and returns
    /// the manifest; the corpus's peers are stopped with the scene. Before the first row the account chooses to share
    /// room keys with people who do not cross-sign, as the corpus's nio peers never do
    /// (`SceneFabric.shareKeysWithPeopleWithoutCrossSigning`).
    func seedCorpus(_ rows: [CorpusRow]) async throws -> CorpusManifest {
        guard let session = shownSession() else {
            throw DesignSceneFailure.notSignedIn
        }
        let corpus: DesignCorpus
        if let existing = self.corpus {
            corpus = existing
        } else {
            let fabric = SceneFabric(scene: self, device: session.surface.account.deviceId)
            try await fabric.shareKeysWithPeopleWithoutCrossSigning()
            corpus = DesignCorpus(instance: instance, proxy: proxy, me: me, fabric: fabric)
        }
        self.corpus = corpus
        let manifest: CorpusManifest
        do {
            manifest = try await corpus.seed(rows)
        } catch {
            processes += await corpus.processes.filter { !processes.contains($0) }
            throw error
        }
        processes += await corpus.processes.filter { !processes.contains($0) }
        return manifest
    }

    /// Polls Fabric's store until it meets every expectation of `rows` in `manifest` that `relevant` keeps, or until
    /// `timeout`; returns what is still unmet (empty when everything arrived).
    @discardableResult
    func waitForCorpus(
        _ manifest: CorpusManifest, rows: [CorpusRow], timeout: Duration = .seconds(600), where relevant: @escaping (CorpusExpectation) -> Bool = { _ in true }
    ) async throws -> [CorpusRow: [CorpusExpectation]] {
        var subset = CorpusManifest()
        for row in rows {
            for expectation in (manifest.expectations[row] ?? []).filter(relevant) {
                subset.expect(expectation, for: row)
            }
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            try await runFrames()
            let unmet = try await CorpusPresence.unmet(subset, in: self)
            guard !unmet.isEmpty, ContinuousClock.now < deadline else {
                return unmet
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Waits until `condition` holds in a snapshot of the shown account's store, reading it now and again after each
    /// of its commits (`CommitWait`): an event, never a time. Fails when a read fails or the account's feed ends first.
    func waitForStore(_ what: String, _ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool) async throws {
        guard let session = shownSession() else {
            throw DesignSceneFailure.notSignedIn
        }
        let readers = session.surface.readers
        let outcome = await CommitWait.until(feed: session.surface.feed) { () async -> Result<Void, StoreFailure>? in
            do throws(StoreFailure) {
                return try await readers.read(condition).value ? .success(()) : nil
            } catch {
                return .failure(error)
            }
        }
        guard let outcome else {
            throw DesignSceneFailure.feedEnded(what)
        }
        try outcome.get()
    }

    /// Signs `account` in as a further account of this Mac through a production sign-in surface over the scene's
    /// process and its `SignInModel` with the password, as the form does, and waits until the account was created.
    func signInAnother(_ account: TestAccount, on server: String) async throws(CorpusFailure) {
        guard let process = composition.process, let window = composition.window else {
            throw .fabric("the app has no process or window to sign in another account")
        }
        let created = CreatedAccountsBox()
        let surface = SignInSurface(process: process, sessions: browser, scheduler: window.scheduler, locale: parts.locale) { key in
            created.keys.append(key)
        }
        extraSignIns.append(surface)
        surface.model.submitServer(server)
        do {
            try await settle("the second account's sign-in methods", timeout: .seconds(60)) {
                if case .choosing = surface.model.state { true } else { false }
            }
            surface.model.signIn(user: account.userID.rawValue, password: account.password)
            try await settle("the second account", timeout: .seconds(120)) { !created.keys.isEmpty }
        } catch {
            throw .fabric("second account: \(error)")
        }
    }

    /// The sheet the window shows for `flow` once the flow is in a phase `ready` accepts.
    func waitForSheet(of flow: FlowID, in verifications: AccountVerifications, ready: @escaping (VerificationPhase) -> Bool) async throws
        -> VerificationSheetModel
    {
        try await settle("the sheet of verification \(flow.rawValue)", timeout: .seconds(120)) {
            verifications.shown?.flowID == flow && (verifications.flows[flow].map { ready($0.phase) } ?? false)
        }
        guard let sheet = verifications.shown else {
            throw DesignSceneFailure.noWindow
        }
        return sheet
    }

    /// Records a process the scene's body started (a peer), so the run checks it ended.
    func started(_ process: StartedProcess) {
        processes.append(process)
    }

    /// Runs the window's frames and the app's main-actor work, polling `condition` until it holds, failing after
    /// `timeout`: every wait is for a real signal (ES 1.13.6), never a fixed time.
    func settle(_ what: String, timeout: Duration, until condition: @escaping () -> Bool) async throws {
        try await eventually(what, timeout: timeout, interval: .milliseconds(16)) { [self] in
            try await runFrames()
            return condition()
        }
    }

    /// Runs one refresh of the window when its scheduler wants one, and lets other main-actor work run.
    func runFrames() async throws {
        if let source = frames.sources.last, source.running {
            source.refresh()
        }
        await Task.yield()
    }

    /// Waits until the window's scheduler has asked for no frame for 30 polls in a row, so the views are what the
    /// models last said and no model is about to say more.
    func settleFrames() async throws {
        var quiet = 0
        try await settle("the window's frames to settle", timeout: .seconds(60)) { [frames] in
            quiet = (frames.sources.last?.running ?? false) ? 0 : quiet + 1
            return quiet >= 30
        }
    }

    /// Waits for the real signals a render needs (DESIGN.md 5.4 step 3): the shown account's list reports its stream
    /// live, the shown room's timeline holds its rows, and the frames settled.
    ///
    /// Today's composition never forwards the sync engine's freshness to the window's `FreshnessBoard` (the runtime's
    /// observer drops it), so a list that has reported nothing for 10 s (`neverLoaded`) is taken as no reporter rather
    /// than as a stream that is not live; a list that reports `catchingUp` or `offline` is waited for.
    func waitForRenderable() async throws {
        if let session = shownSession() {
            let grace = ContinuousClock.now.advanced(by: .seconds(10))
            try await settle("the shown account's stream to be live", timeout: .seconds(120)) {
                switch session.listModel.freshness {
                case .live: true
                case .neverLoaded: ContinuousClock.now >= grace
                case .catchingUp, .offline: false
                }
            }
            if session.shownRoom != nil, let timeline = composition.window?.timeline {
                try await settle("the shown room's rows", timeout: .seconds(120)) {
                    timeline.table.numberOfRows > 0
                }
            }
        }
        try await settleFrames()
    }

    /// Renders the main window as `request` says into `run`, once it shows what its models hold.
    func render(_ request: RenderRequest, into run: RenderRunFolder) async throws -> RenderOutput {
        guard let window else {
            throw DesignSceneFailure.noWindow
        }
        try await waitForRenderable()
        return try WindowRenderer.render(window, request, into: run)
    }

    /// Stops the corpus's peers, quits the app and stops the proxy and the server; the server's folder is kept when the
    /// run failed, for its log. The disk image is left to `run`, which releases it once the scene is gone.
    private func stop(keepingServer: Bool) async {
        if let corpus {
            await corpus.stop()
            processes += await corpus.processes.filter { !processes.contains($0) }
            /* The corpus's Fabric side holds the scene, so keeping the corpus would keep the scene and its app. */
            self.corpus = nil
        }
        if let appRun {
            _ = await composition.quit()
            _ = await appRun.value
        }
        await proxy.stop()
        await instance.stop(retaining: keepingServer ? .keep : .discard)
    }
}

/// The notification permission a scene's presenter reports (DESIGN.md 5.2 row 19).
enum DesignScenePresenter {
    /// Authorized and posting nothing anywhere: every scene but row 19's notification tier.
    case quiet
    /// Denied in System Settings: the health tier "notifications not authorized".
    case denied
}

/// Where a scene's data root lives (DESIGN.md 5.2 row 19).
enum DesignSceneStorage {
    /// A scratch folder on the Mac's own disk.
    case scratch
    /// A 64 MB APFS disk image (BB-A10's storage fault, ES 1.13.5), which the scene fills to make the disk-full tier.
    case diskImage
}

/// The account a scene signs in as.
enum DesignSceneAccount {
    /// A new account the scene registers on the server.
    case registered
    /// An account the server already holds (the large account's).
    case existing(TestAccount)
}

/// A finished scene run: the body's value and every process the scene started.
struct DesignRun<Value> {
    /// What the body returned.
    let value: Value
    /// The processes, in the order they started.
    let processes: [StartedProcess]
}

/// Why a scene could not reach a state.
enum DesignSceneFailure: Error, Equatable {
    /// The window showed no sign-in form although no account exists.
    case noSignInForm
    /// The sign-in ended without an account shown.
    case notSignedIn
    /// The composition has no window.
    case noWindow
    /// The scene was composed on the Mac's own disk, so it cannot fill its disk.
    case noDiskImage
    /// The shown account's change feed ended before the named wait was met: the account's store closed.
    case feedEnded(String)
}

/// What a scene's run left for `DesignScene.run` once the scene was stopped: the body's outcome, the processes the
/// scene started and the disk image still to release.
private struct SceneEnd<Value> {
    /// What the body returned or threw.
    let outcome: Result<Value, any Error>
    /// The processes the scene started, in order.
    let processes: [StartedProcess]
    /// The data root's disk image, for a scene composed with `DesignSceneStorage.diskImage`.
    let disk: DiskImage?
}

extension Result {
    /// Whether the result is a failure.
    var isFailure: Bool {
        if case .failure = self { true } else { false }
    }
}

/// The keys of the accounts a further sign-in created.
@MainActor
final class CreatedAccountsBox {
    /// The keys, in order.
    var keys: [AccountKey] = []
}
