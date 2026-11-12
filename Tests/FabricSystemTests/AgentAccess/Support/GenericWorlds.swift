import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization

/// Started scenarios the generic cases share (agent access 17.5): building a world (an app host that signs alice in and
/// quits, the standard world at the server, the app host again, the agent host, settles) cost each generic case more
/// than its own calls, while the cases of the generic bodies do not interfere when they run one after another in one
/// world: each approves clients of its own (fresh identities, fresh rate buckets), takes scratch rooms of its own, and
/// reads requests, notices, steps and operations from marks it takes. So a case leases a world started for the same
/// start, world parts and accounts, uses it alone while it holds its generic case slot, and gives it back.
///
/// A world serves each tool case at most once (`ToolCase.testDescription`, whatever the body or era): what a case changes
/// at the server and in the stores (alice joined the public room, a direct conversation with bob exists, her display
/// name was set) is what that same case's next run would find already done, so the second run of a case always gets
/// another world. Before each lease the rig's clocks move by `refill`, so the unapproved-call bucket every approval
/// takes from (4.4 step 2: burst 20, 120 a minute on the agent's injected clock) has refilled from earlier cases.
///
/// A world a case broke (the case threw, or its oracle found something) is retired, never leased again, so one failing
/// case cannot fail the cases after it. Worlds live until the test process ends, in a scratch scope of their own
/// (`withScratchDirectory`), so no suite's scope deletes a world another suite still uses; their hosts end with the
/// process, as every rig host does when its lifeline closes. At most `capacity` worlds live at once: past it the
/// longest-idle world is retired first.
///
/// Cases under a seeded fault (`HostSeededFault.switchedOn`) and on another catalog build a world of their own, as
/// before: the fault is the case's own, and a shared world would not carry it.
///
/// ```swift
/// try await GenericWorlds.with(toolCase, world: [.longMessageRoom]) { kit in
///     let client = try await kit.client(.readAndSend, era: era)
///     ...
///     return findings.isEmpty   // false retires the world
/// }
/// ```
enum GenericWorlds {
    /// How far the clocks move before each lease: 10 s refills 20 unapproved-bucket tokens, its whole burst.
    static let refill: Duration = .seconds(10)

    /// The most worlds alive at once.
    static let capacity = 12

    /// The pool of this test process.
    static let pool = GenericWorldPool(capacity: capacity)

    /// Runs `body` on a world for `toolCase` started as `start` with `parts` and `accounts` on the fixture catalog:
    /// a shared one leased for the call, or, under a seeded fault, a fresh one. `body` answers whether the world is
    /// still clean; a world whose body threw or answered `false` is retired.
    static func with(
        _ toolCase: ToolCase, start: ScenarioStart = .standard, world parts: Set<WorldPart> = [], accounts: WorldAccounts = .one,
        test: String = #function, file: String = #fileID, isolation: isolated (any Actor)? = #isolation,
        _ body: (MCPScenario) async throws -> Bool
    ) async throws {
        guard HostSeededFault.switchedOn == nil else {
            _ = try await MCPScenario.with(start: start, catalog: .withFixtures, world: parts, accounts: accounts, test: test, file: file, body)
            return
        }
        let key = GenericWorldKey(start: start, parts: parts, accounts: accounts)
        let world = try await pool.lease(key, serving: toolCase.testDescription)
        let clean: Bool
        do {
            try await world.scenario.rig.advance(by: refill)
            try await world.scenario.rig.settle()
            clean = try await body(world.scenario)
        } catch {
            await pool.giveBack(world, clean: false)
            throw error
        }
        await pool.giveBack(world, clean: clean)
    }

    /// `with(_:start:world:accounts:test:file:_:)` for a body of a case whose owner is `owner`.
    static func with(
        _ toolCase: ToolCase, owner: MCPOwner, world parts: Set<WorldPart> = [], accounts: WorldAccounts = .one, test: String = #function,
        file: String = #fileID, isolation: isolated (any Actor)? = #isolation, _ body: (MCPScenario) async throws -> Bool
    ) async throws {
        try await with(toolCase, start: ScenarioStart.owned(by: owner), world: parts, accounts: accounts, test: test, file: file, body)
    }
}

/// What a shared world was started with.
struct GenericWorldKey: Hashable, Sendable {
    /// Who signed alice in and who owns her account.
    let start: ScenarioStart
    /// The parts built besides the standard world.
    let parts: Set<WorldPart>
    /// The accounts signed in.
    let accounts: WorldAccounts
}

/// One started world of the pool.
final class GenericWorld: Sendable {
    /// What it was started with.
    let key: GenericWorldKey
    /// The scenario.
    let scenario: MCPScenario
    /// The tool cases it served.
    let served: Mutex<Set<String>>
    /// Ends the world: its scenario returns, which tears its rig down.
    private let end: Mutex<CheckedContinuation<Void, Never>?>

    /// A world of `scenario`, ended by resuming `end`.
    init(key: GenericWorldKey, scenario: MCPScenario, end: CheckedContinuation<Void, Never>) {
        self.key = key
        self.scenario = scenario
        served = Mutex([])
        self.end = Mutex(end)
    }

    /// Ends the world; a second call does nothing.
    func retire() {
        let continuation = end.withLock { stored -> CheckedContinuation<Void, Never>? in
            defer { stored = nil }
            return stored
        }
        continuation?.resume()
    }
}

/// The shared worlds of one test process: idle ones by key, the number alive, and the order they went idle.
actor GenericWorldPool {
    /// The most worlds alive at once.
    private let capacity: Int
    /// The idle worlds, oldest first.
    private var idle: [GenericWorld] = []
    /// How many worlds are alive, leased or idle.
    private var alive = 0
    /// How many worlds were started, which names each.
    private var started = 0

    /// A pool of at most `capacity` worlds.
    init(capacity: Int) {
        self.capacity = capacity
    }

    /// An idle world of `key` that never served `toolCase`, or a new one.
    func lease(_ key: GenericWorldKey, serving toolCase: String) async throws -> GenericWorld {
        if let index = idle.firstIndex(where: { $0.key == key && !$0.served.withLock { $0.contains(toolCase) } }) {
            let world = idle.remove(at: index)
            world.served.withLock { _ = $0.insert(toolCase) }
            return world
        }
        while alive >= capacity, !idle.isEmpty {
            idle.removeFirst().retire()
            alive -= 1
        }
        alive += 1
        started += 1
        do {
            let world = try await Self.start(key, number: started)
            world.served.withLock { _ = $0.insert(toolCase) }
            return world
        } catch {
            alive -= 1
            throw error
        }
    }

    /// Takes `world` back: idle again when `clean`, retired otherwise.
    func giveBack(_ world: GenericWorld, clean: Bool) {
        guard clean else {
            world.retire()
            alive -= 1
            return
        }
        idle.append(world)
    }

    /// Starts a world of `key` in a task and a scratch scope of its own, which outlive the case that asked for it, and
    /// returns it once its scenario's body runs.
    private static func start(_ key: GenericWorldKey, number: Int) async throws -> GenericWorld {
        let started = WorldHandOver()
        let result = await withCheckedContinuation { (handOver: CheckedContinuation<Result<GenericWorld, any Error>, Never>) in
            started.hold(handOver)
            Task.detached {
                do {
                    try await withScratchDirectory(named: "generic-world-\(number)") { _ in
                        try await MCPScenario.with(
                            start: key.start, catalog: .withFixtures, world: key.parts, accounts: key.accounts, test: "sharedWorld\(number)",
                            file: "FabricSystemTests/GenericWorlds.swift"
                        ) { scenario in
                            await withCheckedContinuation { (end: CheckedContinuation<Void, Never>) in
                                let world = GenericWorld(key: key, scenario: scenario, end: end)
                                started.take()?.resume(returning: .success(world))
                            }
                        }
                    }
                } catch {
                    started.take()?.resume(returning: .failure(error))
                }
            }
        }
        return try result.get()
    }
}

/// The continuation that hands a started world to the case that asked for it, taken once: a world that fails after it was
/// handed over resumes nothing again.
final class WorldHandOver: Sendable {
    /// The continuation, until taken.
    private let stored = Mutex<CheckedContinuation<Result<GenericWorld, any Error>, Never>?>(nil)

    /// Holds `continuation`.
    func hold(_ continuation: CheckedContinuation<Result<GenericWorld, any Error>, Never>) {
        stored.withLock { $0 = continuation }
    }

    /// The continuation, the first time only.
    func take() -> CheckedContinuation<Result<GenericWorld, any Error>, Never>? {
        stored.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
    }
}
