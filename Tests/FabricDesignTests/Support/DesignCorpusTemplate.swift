import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation

/// A corpus built once per test process and cloned by every scene that needs it (DESIGN.md 5.2, 5.4 step 1): a scene
/// signs in and seeds as usual, its app quits, and what it leaves is kept as a template: the signed-in data root, the
/// Keychain's items under the scene's namespace, the worlds' state (`MemoryHomeserver.fork`, `ServerModel.fork` and the
/// scripted routes' forks) and where the clock stopped. Each later scene forks the worlds, clones the data root
/// (copy-on-write on APFS) and the Keychain, launches the app over them and settles until the window shows the
/// account, so a scene costs a clone, a launch and a settle, never the build.
///
/// The template of a recipe is built by the first scene of the process that asks for it; a scene that asks while it
/// is being built waits for it, and a build that failed is reported to every scene that waited and built again by the
/// next one that asks.
///
/// ```swift
/// let template = try await DesignCorpusTemplate.template(.largeAccount)
/// let run = try await DesignScene.run(cloning: template) { scene, session in ... }
/// ```
@MainActor
enum DesignCorpusTemplate {
    /// The templates built in this process, by recipe.
    private static var built: [DesignTemplateRecipe: DesignTemplate] = [:]
    /// The scenes waiting for a template under construction, by recipe.
    private static var waiting: [DesignTemplateRecipe: [CheckedContinuation<Result<DesignTemplate, any Error>, Never>]] = [:]
    /// How many templates this process built, by recipe: one each, unless a build failed.
    private(set) static var builds: [DesignTemplateRecipe: Int] = [:]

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
        let result: Result<DesignTemplate, any Error>
        do {
            result = .success(try await DesignScene.buildTemplate(named: recipe.rawValue) { scene in try await recipe.seed(scene) })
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
enum DesignTemplateRecipe: String, Sendable, Hashable {
    /// Row 20's large account: `largeRoomCount` rooms and `largeSpaceCount` spaces Noor's first device made on
    /// `example.org` before Fabric signed in, so one first sync brings them, settled until Fabric's store summarises
    /// every one.
    case largeAccount

    /// Seeds the template's scene; the manifest of what it seeded.
    @MainActor
    func seed(_ scene: DesignScene) async throws -> CorpusManifest {
        switch self {
        case .largeAccount:
            let account = try await DesignCorpus.makeLargeAccount(in: scene)
            let session = try await scene.signIn()
            return try await DesignCorpus(scene: scene, session: session).seedLargeAccount(account)
        }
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
    /// Where the template's clock stopped: each clone's clock starts there, so its worlds' wall clock, its echo clock and
    /// the corpus's instants read on from the template's.
    let offset: Duration
    /// What the template's scene seeded.
    let manifest: CorpusManifest
}

extension DesignScene {
    /// Composes a scene, seeds it with `seed`, quits its app and keeps what it left as a template whose data root lives
    /// in the process's scratch folder under `name`. Fails, after quitting the app and shutting its worlds down, when
    /// `seed` fails; fails when the scene did not end quiescent, as every scene does.
    static func buildTemplate(named name: String, _ seed: (DesignScene) async throws -> CorpusManifest) async throws -> DesignTemplate {
        let time = ManualTimeSource()
        var scene: DesignScene? = try DesignScene(presenter: .quiet, storage: .plain, handOff: { $0 }, time: time, template: nil, keptAs: name)
        let manifest: CorpusManifest
        do {
            manifest = try await seed(scene!)
        } catch {
            let ending = await scene!.finish()
            autoreleasepool { scene = nil }
            await ending.settle()
            throw error
        }
        let ending = await scene!.finish(keepingWorlds: true)
        let template = DesignTemplate(
            worlds: scene!.worlds, root: scene!.root, keychain: scene!.keychainCopy(), namespace: scene!.namespace, noorAccount: scene!.noorAccount,
            offset: time.continuous.now.offset, manifest: manifest)
        autoreleasepool { scene = nil }
        await ending.settle()
        let end = ending.end()
        guard end.problems.isEmpty else {
            throw DesignSceneFailure.notQuiescentAtEnd(end.problems, report: end.report)
        }
        return template
    }

    /// A scene cloned from `template` (DESIGN.md 5.4 step 1): its clock starts where the template's stopped, its worlds
    /// are forks of the template's, its data root and Keychain are copies; the app launches over them, shows the
    /// template's account without a sign-in, and settles until its list is live (`launchClone()`). Then `body` runs with
    /// the scene and the shown account's session, and the scene ends as `run(presenter:storage:handOff:_:)` ends one.
    static func run<Value>(cloning template: DesignTemplate, _ body: (DesignScene, AccountSession) async throws -> Value) async throws -> DesignRun<Value> {
        let time = ManualTimeSource()
        await time.advance(by: template.offset)
        return try await run(composing: { try DesignScene(presenter: .quiet, storage: .plain, handOff: { $0 }, time: time, template: template) }) { scene in
            let session = try await scene.launchClone()
            return try await body(scene, session)
        }
    }

    /// Launches the app over a cloned data root and settles until the window shows the account the root holds, its
    /// list live: the account's first long poll after the launch is answered as a quiet server answers it, so the window
    /// reads the store's rooms as current.
    func launchClone() async throws -> AccountSession {
        launch()
        let composition = composition
        try await settle("the cloned account in the window") { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        let server = worlds.org.server
        try await settle("the cloned account's first long poll on example.org") {
            server.parked.contains { $0.request.path.hasSuffix("/sync") && ($0.request.queryValue("timeout").flatMap { Int($0) } ?? 0) > 0 }
        }
        await answerParkedLongPolls()
        try await waitForRenderable()
        return session
    }
}
