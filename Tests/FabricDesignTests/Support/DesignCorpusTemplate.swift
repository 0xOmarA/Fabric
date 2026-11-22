import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The corpus built once per test process and cloned by every scene that reads it (DESIGN.md 5.2, 5.4 step 1): a scene
/// signs in and seeds as its recipe says, its app quits, and what it leaves is kept as a template: the signed-in data root,
/// the Keychain's items under the scene's namespace, the worlds' state (`MemoryHomeserver.fork`, `ServerModel.fork` and the
/// scripted routes' forks), the corpus's own state (its manifest, its people's accounts and peers, the events later steps
/// refer to) and where the clock stopped. Each scene forks the worlds and the peers, clones the data root (copy-on-write on
/// APFS) and the Keychain, launches the app over them and settles until the window shows the account, so a scene costs a
/// clone, a launch and a settle, never the build.
///
/// A recipe is what a scene seeds (`CorpusRecipe`: the parts, the slice of them it leaves out, whether the render-time
/// states are entered on the way, the storage and the cast's identities), so a clone holds exactly what a scene that
/// signed in and seeded the same parts held, and renders as it did. The template of a recipe is built by the first
/// request of the process (or before a suite's tests, `.designTemplates(_:)`); a request while it is being built waits
/// for it, and a build that failed is reported to every request that waited and built again by the next one.
///
/// ```swift
/// let run = try await DesignScene.run(seeding: [.row(.bobDirect)]) { scene, corpus in ... }
/// let template = try await DesignCorpusTemplate.template(.largeAccount)
/// let large = try await DesignScene.run(cloning: template) { scene, session in ... }
/// ```
@MainActor
enum DesignCorpusTemplate {
    /// The templates built in this process, by recipe.
    private static var built: [DesignTemplateRecipe: DesignTemplate] = [:]
    /// The scenes waiting for a template under construction, by recipe.
    private static var waiting: [DesignTemplateRecipe: [CheckedContinuation<Result<DesignTemplate, any Error>, Never>]] = [:]
    /// How many templates this process built, by recipe: one each, unless a build failed.
    private(set) static var builds: [DesignTemplateRecipe: Int] = [:]
    /// How many templates this process started building, for their data roots' names.
    private static var started = 0

    /// The template of `recipe`, built on the first request of the process.
    static func template(_ recipe: DesignTemplateRecipe) async throws -> DesignTemplate {
        if let template = built[recipe] {
            return template
        }
        if waiting[recipe] != nil {
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<DesignTemplate, any Error>, Never>) in
                waiting[recipe, default: []].append(continuation)
            }
            return try result.get()
        }
        waiting[recipe] = []
        builds[recipe, default: 0] += 1
        started += 1
        let result: Result<DesignTemplate, any Error>
        do {
            result = .success(try await DesignScene.buildTemplate(named: "\(recipe.name)-\(started)", recipe: recipe))
        } catch {
            result = .failure(error)
        }
        if case .success(let template) = result {
            built[recipe] = template
        }
        for continuation in waiting.removeValue(forKey: recipe) ?? [] {
            continuation.resume(returning: result)
        }
        return try result.get()
    }
}

/// What a template holds.
enum DesignTemplateRecipe: Sendable, Hashable, CustomStringConvertible {
    /// Noor signed in through the window's form with her password, nothing seeded: the scenes whose surfaces read only
    /// her account (Settings, the scene's own checks).
    case signedIn
    /// Noor signed in through the window's form, then her recovery set up through the app's own action (Set Up Recovery
    /// with a random key, as the first-run page and the security pane start it), nothing else: the healthy account, whose
    /// window shows no health line or banner.
    case recoverySetUp
    /// Noor signed in through the window's form and the recipe's corpus parts seeded (`DesignCorpus.seed(parts:)`).
    case seeded(CorpusRecipe)
    /// Row 24's guest signed in through "Continue as Guest" and in Sam's Open Lounge (`DesignCorpus.seedGuest()`).
    case guest
    /// Row 19's unverified Mac: Noor's identity published by her first device, then Fabric signed in
    /// (`DesignCorpus.seedUnverifiedMac()`).
    case unverifiedMac
    /// Row 20's large account: `largeRoomCount` rooms and `largeSpaceCount` spaces Noor's first device made on
    /// `example.org` before Fabric signed in, so one first sync brings them, settled until Fabric's store summarises
    /// every one. The build also keeps an image of the data root taken as the first sync's skeleton had committed its head
    /// and `DesignCorpus.skeletonImageSegment` segments of rooms (`DesignTemplate.skeletonImage`), for row 20's skeleton
    /// segments: the image is taken at the crash point after that segment (`sync.afterSegment`, the head's included in the
    /// count), on the sync engine's thread, as a crash matrix images a store.
    case largeAccount
    /// Row 19's catch-up: Noor signed in with row 19's rooms seeded, then her Mac closed while Release Bot posted
    /// `catchUpCount` messages into Status Feed, the world holding her syncs (`DesignCorpus.holdCatchUp()`), so each clone
    /// launches into the catch-up.
    case catchUp
    /// A replica scene's account: Noor's account renamed `ownName` and signed in through the window's form, sharing keys
    /// with people without cross-signing, nothing else (`ReplicaWorld.signIn()`).
    case replica(String)

    /// The recipe's name in the template's data root.
    var name: String {
        switch self {
        case .signedIn: "signed-in"
        case .recoverySetUp: "recovery-set-up"
        case .seeded: "corpus"
        case .guest: "guest"
        case .unverifiedMac: "unverified-mac"
        case .largeAccount: "large-account"
        case .catchUp: "catch-up"
        case .replica(let name): "replica-\(name)"
        }
    }

    /// The recipe, for a failure's message.
    var description: String {
        switch self {
        case .seeded(let recipe): "corpus \(recipe.parts)"
        default: name
        }
    }

    /// Where the template's account stores live: faultable for row 19's health states, plain otherwise.
    var storage: DesignSceneStorage {
        if case .seeded(let recipe) = self {
            return recipe.storage
        }
        return .plain
    }

    /// Seeds the template's scene; the corpus's state once it seeded, and the image of the data root mid-skeleton for
    /// the large account.
    @MainActor
    func seed(_ scene: DesignScene) async throws -> (corpus: CorpusSnapshot, skeleton: URL?) {
        switch self {
        case .signedIn:
            let session = try await scene.signIn()
            return (DesignCorpus(scene: scene, session: session).snapshot(), nil)
        case .recoverySetUp:
            let session = try await scene.signIn()
            let actions = session.settings.securityActions
            await scene.operate("template.setUpRecovery") {
                actions.begin(.setUpRecovery(.randomKey))
            }
            try await scene.settle("the recovery set up") {
                if case .finished = actions.state { true } else { false }
            }
            guard case .finished(_, .completed(.recoveryKeyCreated(let key?))) = actions.state else {
                throw CorpusFailure.fabric("Set Up Recovery ended \(actions.state), not completed")
            }
            // The person saves the key and confirms it, so this Mac no longer keeps it and no reminder stays.
            await scene.operate("template.confirmRecoveryKey") {
                actions.dismiss()
                actions.begin(.confirmRecoveryKeySaved(key))
            }
            try await scene.settle("the recovery key confirmed") {
                if case .finished(.confirmRecoveryKeySaved, _) = actions.state { true } else { false }
            }
            guard case .finished(_, .completed(.recoveryKeyConfirmed)) = actions.state else {
                throw CorpusFailure.fabric("confirming the recovery key ended \(actions.state)")
            }
            await scene.operate("template.dismissConfirmation") { actions.dismiss() }
            return (DesignCorpus(scene: scene, session: session).snapshot(), nil)
        case .seeded(let recipe):
            let session = try await scene.signIn()
            let corpus = DesignCorpus(scene: scene, session: session)
            corpus.senders = recipe.senders
            _ = try await corpus.seed(parts: recipe.parts, entering: recipe.entering, skipping: recipe.skipping)
            return (corpus.snapshot(), nil)
        case .guest:
            let session = try await scene.signInAsGuest(named: DesignCorpus.guestName)
            let corpus = DesignCorpus(scene: scene, session: session)
            _ = try await corpus.seedGuest()
            return (corpus.snapshot(), nil)
        case .unverifiedMac:
            try await DesignCorpus.publishNoorsIdentity(in: scene)
            let session = try await scene.signIn()
            let corpus = DesignCorpus(scene: scene, session: session)
            _ = try await corpus.seedUnverifiedMac()
            return (corpus.snapshot(), nil)
        case .catchUp:
            let session = try await scene.signIn()
            let corpus = DesignCorpus(scene: scene, session: session)
            _ = try await corpus.seed(parts: [.row(.health)], entering: false, skipping: [.catchUp])
            try await corpus.holdCatchUp()
            return (corpus.snapshot(), nil)
        case .replica(let name):
            let world = ReplicaWorld(scene: scene, ownName: name)
            try await world.signIn()
            return (try world.corpusSnapshot(), nil)
        case .largeAccount:
            let account = try await DesignCorpus.makeLargeAccount(in: scene)
            let image = try TestScratch.processFolder().appending(path: "design-templates/large-account-skeleton", directoryHint: .isDirectory)
            let root = scene.root
            let rule = CrashScopeRule(
                name: "sync.afterSegment", match: .occurrence(DesignCorpus.skeletonImageSegment + 1),
                action: .observe { _ in DesignScene.image(root, into: image) })
            return try await CrashPoints.withRules([rule], world: root) { _ in
                let session = try await scene.signIn()
                let corpus = DesignCorpus(scene: scene, session: session)
                _ = try await corpus.seedLargeAccount(account)
                guard FileManager.default.fileExists(atPath: image.path) else {
                    throw CorpusFailure.fabric("no image of the data root after the skeleton's segment \(DesignCorpus.skeletonImageSegment)")
                }
                return (corpus.snapshot(), image)
            }
        }
    }
}

/// What a seeded template seeds: the parts, the slice of their rows it leaves out, whether each render-time row's states
/// are entered and left on the way (`DesignCorpus.seed(parts:entering:skipping:)`), the storage its account stores live
/// on and how the cast establish their identities. Two scenes with the same recipe clone one template.
struct CorpusRecipe: Sendable, Hashable {
    /// The parts.
    let parts: [CorpusPart]
    /// Whether the render-time rows' states are entered and left once the store holds the rest.
    let entering: Bool
    /// The parts of those rows left out.
    let skipping: Set<RowPart>
    /// Where the account stores live.
    let storage: DesignSceneStorage
    /// How the cast establish their identities.
    let senders: CorpusSenders

    /// The recipe of `parts`, its storage the one they need unless `storage` names one.
    init(
        parts: [CorpusPart], entering: Bool = true, skipping: Set<RowPart> = [], storage: DesignSceneStorage? = nil,
        senders: CorpusSenders = .crossSigned
    ) {
        self.parts = parts
        self.entering = entering
        self.skipping = skipping
        self.storage = storage ?? .needed(by: parts)
        self.senders = senders
    }
}

/// A corpus kept after its scene's app quit, for scenes to clone.
struct DesignTemplate: Sendable {
    /// The worlds as the app left them; each clone forks them and never talks to these.
    let worlds: DesignWorlds
    /// The closed data root.
    let root: URL
    /// The Keychain's items.
    let keychain: MemoryKeychain
    /// The namespace the items are under.
    let namespace: KeychainNamespace
    /// Noor's account on `example.org` as registration left it.
    let noorAccount: ModelAccount
    /// Where the template's seeding left its clock, before its app quit: each clone's clock starts there, so its echo
    /// clock and the corpus's instants read on from the template's.
    let offset: Duration
    /// The corpus's state once it seeded: each clone forks it onto its own worlds.
    let corpus: CorpusSnapshot
    /// What the template's scene seeded.
    var manifest: CorpusManifest { corpus.manifest }
    /// The large account's data root as it stood when the first sync's skeleton had committed some of its segments
    /// (`DesignCorpus.skeletonImageSegment`), the store still waiting for its first sync; nil for the other recipes.
    let skeletonImage: URL?
    /// The storage the template's stores lived on, which its clones take.
    let storage: DesignSceneStorage
}

/// How a clone's app is launched (`DesignScene.run(cloning:)`).
enum CloneLaunch: Sendable {
    /// Settled until the window shows the account and its list is live, the account's first long poll answered as a
    /// quiet server answers it.
    case live
    /// Settled until the window shows the account, nothing waited for of its sync: a scene that holds the account's
    /// syncs before the launch reads the list as the store alone shows it.
    case shown
}

/// The template trait: builds the templates of `recipes` before the tests of the suite it marks run, once per process
/// (`DesignCorpusTemplate`), so each of those tests is a clone, a launch and a settle and its time is the clone's.
struct DesignTemplatesTrait: SuiteTrait, TestScoping {
    /// The recipes.
    let recipes: [DesignTemplateRecipe]

    /// Scopes the suite as a whole, never a test of it.
    var isRecursive: Bool { false }

    /// The suite itself.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> DesignTemplatesTrait? {
        test.isSuite ? self : nil
    }

    /// Builds each template inside a scratch scope of its own (its scene's export folder lives there; its data root lives
    /// in the process's folder), then runs the suite.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        for recipe in recipes {
            do throws(ScratchScopeFailure<any Error>) {
                try await withScratchDirectory(named: "design-template-\(recipe.name)") { (_: URL) async throws in
                    _ = try await DesignCorpusTemplate.template(recipe)
                }
            } catch {
                switch error {
                case .scratch(let failure): throw failure
                case .body(let failure): throw failure
                }
            }
        }
        try await function()
    }
}

/// The templates of the suites whose cases each clone a template of their own, built before their tests (named apart
/// from the suites, whose `@Suite` traits cannot read the suite's own members).
enum SuiteTemplates {
    /// `CorpusRowRenders`' cases' templates.
    static var corpusRows: [DesignTemplateRecipe] {
        CorpusRowRenders.rows.map(\.recipe)
    }

    /// `CorpusStateRenders`' cases' templates.
    static var corpusStates: [DesignTemplateRecipe] {
        CorpusStateRenders.states.map { DesignTemplateRecipe.seeded($0.recipe) }
    }
}

extension Trait where Self == DesignTemplatesTrait {
    /// The templates of `recipes`, built before the suite's tests (`DesignTemplatesTrait`).
    static func designTemplates(_ recipes: [DesignTemplateRecipe]) -> Self {
        DesignTemplatesTrait(recipes: recipes)
    }
}

extension DesignScene {
    /// Composes a scene, seeds it as `recipe` says, quits its app and keeps what it left as a template whose data root
    /// lives in the process's scratch folder under `name`. Fails, after quitting the app and shutting its worlds down,
    /// when the seeding fails; fails when the scene did not end quiescent, as every scene does.
    static func buildTemplate(named name: String, recipe: DesignTemplateRecipe) async throws -> DesignTemplate {
        let time = ManualTimeSource()
        var scene: DesignScene? = try DesignScene(presenter: .quiet, storage: recipe.storage, handOff: { $0 }, time: time, template: nil, keptAs: name)
        let seeded: (corpus: CorpusSnapshot, skeleton: URL?)
        do {
            seeded = try await recipe.seed(scene!)
        } catch {
            let ending = await scene!.finish()
            autoreleasepool { scene = nil }
            await ending.settle()
            throw error
        }
        /* The clones' clock starts where the seeding left it, not where the quit's teardown moved it to: a scene that
           signed in and seeded acted on from there. The forked worlds' wall clock reads on from the template's at the
           end, the teardown's few tenths of a second ahead. */
        let seededAt = time.continuous.now.offset
        let ending = await scene!.finish(keepingWorlds: true)
        let template = DesignTemplate(
            worlds: scene!.worlds, root: scene!.root, keychain: scene!.keychainCopy(), namespace: scene!.namespace, noorAccount: scene!.noorAccount,
            offset: seededAt, corpus: seeded.corpus, skeletonImage: seeded.skeleton, storage: recipe.storage)
        autoreleasepool { scene = nil }
        await ending.settle()
        let end = ending.end()
        guard end.problems.isEmpty else {
            throw DesignSceneFailure.notQuiescentAtEnd(end.problems, report: end.report)
        }
        return template
    }

    /// A scene cloned from the template of `recipe`'s parts (DESIGN.md 5.4 step 1), the scene of a render that reads
    /// those parts: the template is built once per process (`DesignCorpusTemplate`); the scene forks its worlds and the
    /// corpus's peers, copies its data root and Keychain, launches the app over them and settles until its list is live.
    /// Then `body` runs with the scene and the corpus, whose session is the shown account's and whose manifest is what
    /// the template seeded; `beforeLaunch` runs on the scene just before its app launches (a presence on its worlds).
    /// Tests of live theme drawing can give the clone the process-wide `runningTheme`.
    static func run<Value>(
        seeding recipe: CorpusRecipe, presenter: DesignScenePresenter = .quiet, launch: CloneLaunch = .live, runningTheme: RunningTheme = RunningTheme(),
        beforeLaunch: (DesignScene) async throws -> Void = { _ in }, _ body: (DesignScene, DesignCorpus) async throws -> Value
    ) async throws -> DesignRun<Value> {
        let template = try await DesignCorpusTemplate.template(.seeded(recipe))
        return try await run(
            cloning: template, presenter: presenter, launch: launch, runningTheme: runningTheme, beforeLaunch: beforeLaunch
        ) { scene, session in
            try await body(scene, try await DesignCorpus(scene: scene, session: session, forking: template.corpus))
        }
    }

    /// Runs the recipe formed from `parts` with its defaults.
    static func run<Value>(
        seeding parts: [CorpusPart], presenter: DesignScenePresenter = .quiet, runningTheme: RunningTheme = RunningTheme(),
        beforeLaunch: (DesignScene) async throws -> Void = { _ in },
        _ body: (DesignScene, DesignCorpus) async throws -> Value
    ) async throws -> DesignRun<Value> {
        try await run(seeding: CorpusRecipe(parts: parts), presenter: presenter, runningTheme: runningTheme, beforeLaunch: beforeLaunch, body)
    }

    /// A scene cloned from the template of `recipe` (signed in, the guest, the unverified Mac), as
    /// a seeded scene clones its own recipe.
    static func run<Value>(
        cloning recipe: DesignTemplateRecipe, presenter: DesignScenePresenter = .quiet, handOff: @escaping DesignHandOff = { $0 },
        launch: CloneLaunch = .live, beforeLaunch: (DesignScene) async throws -> Void = { _ in },
        _ body: (DesignScene, DesignCorpus) async throws -> Value
    ) async throws -> DesignRun<Value> {
        let template = try await DesignCorpusTemplate.template(recipe)
        return try await run(cloning: template, presenter: presenter, handOff: handOff, launch: launch, beforeLaunch: beforeLaunch) { scene, session in
            try await body(scene, try await DesignCorpus(scene: scene, session: session, forking: template.corpus))
        }
    }

    /// A scene cloned from `template` (DESIGN.md 5.4 step 1): its clock starts where the template's stopped, its worlds
    /// are forks of the template's, its data root (`root`, the template's own unless an image of it is named) and Keychain
    /// are copies; `beforeLaunch` runs on it, then the app launches over them, shows the template's account without a
    /// sign-in, and settles as `launch` says (`launchClone(_:)`). Then `body` runs with the scene and the shown account's
    /// session, and the scene ends as `run(presenter:storage:handOff:_:)` ends one. The clone keeps its own theme store
    /// unless a test requests the process-wide running theme.
    static func run<Value>(
        cloning template: DesignTemplate, root: URL? = nil, presenter: DesignScenePresenter = .quiet, handOff: @escaping DesignHandOff = { $0 },
        launch: CloneLaunch = .live, runningTheme: RunningTheme = RunningTheme(), beforeLaunch: (DesignScene) async throws -> Void = { _ in },
        _ body: (DesignScene, AccountSession) async throws -> Value
    ) async throws -> DesignRun<Value> {
        let time = ManualTimeSource()
        await time.advance(by: template.offset)
        return try await run(composing: {
            try DesignScene(
                presenter: presenter, storage: template.storage, handOff: handOff, time: time, template: template,
                root: root, runningTheme: runningTheme)
        }) { scene in
            try await beforeLaunch(scene)
            let session = try await scene.launchClone(launch)
            return try await body(scene, session)
        }
    }

    /// Launches the app over a cloned data root and settles until the window shows the account the root holds; with
    /// `.live`, until its list is live too: the account's first long poll after the launch is answered as a quiet server
    /// answers it, so the window reads the store's rooms as current.
    func launchClone(_ launch: CloneLaunch = .live) async throws -> AccountSession {
        self.launch()
        let composition = composition
        try await settle("the cloned account in the window") { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        guard launch == .live else {
            return session
        }
        let server = worlds.org.server
        try await settle("the cloned account's first long poll on example.org") {
            server.parked.contains { $0.request.path.hasSuffix("/sync") && ($0.request.queryValue("timeout").flatMap { Int($0) } ?? 0) > 0 }
        }
        await answerParkedLongPolls()
        try await waitForRenderable()
        return session
    }

    /// Copies the data root `root` into `image`, replacing what was there: a store image taken at a crash point's
    /// observer (`CrashScopeAction.observe`), on the thread that reached it, as a crash matrix images its world.
    nonisolated static func image(_ root: URL, into image: URL) {
        let files = FileManager.default
        try? files.removeItem(at: image)
        try? files.copyItem(at: root, to: image)
    }
}
