import AppKit
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The UI role's `instanceLock` phase (PN 1.13, 1.8.7 step 3; C100) over the real `app.lock` of a scratch root.
///
/// Weaker oracle than `secondAppLaunchYieldsActivationToFirstAndExitsWithoutWindow` (the `gui` suite's
/// `AppRoleGuiTests`, which launches the bundled app twice): here the second launch is this process taking the lock a
/// second time through another open file, as a second process does, and its yield and signal go to recorders.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InstanceStartupTests {
    /// C100: while a running UI holds `app.lock`, a second UI-role launch retries for the phase's 500 ms, stays
    /// `.accessory` (the policy is never touched), yields activation to the running UI once, posts
    /// `activationRequested` and builds no UI at all.
    @Test func secondLaunchWhileTheLockIsHeldYieldsSignalsAndBuildsNoInterface() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "instance"))
        guard case .acquired(let running) = await RoleLock.acquireApp(paths, retryFor: .zero) else {
            throw StartupTestError.lockNotTaken
        }
        let policy = RecordedPolicy()
        let yielder = RecordedYielder()
        let signals = RecordedSignals()
        let milestones = RecordedMilestones()
        var built = 0
        let clock = ContinuousClock()
        let started = clock.now

        // Act
        let attempt = await RoleLockTaker().takeAppLock(paths)
        let waited = clock.now - started
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: yielder, signals: signals, recording: milestones
        ) { _ -> Int in
            built += 1
            return built
        }
        running.release()

        // Assert
        #expect(Self.isActivator(start))
        #expect(built == 0)
        #expect(policy.policies.isEmpty)
        #expect(yielder.yields == 1)
        #expect(signals.posted == [.activationRequested])
        #expect(milestones.milestones == [.activator(.handedOver(pid: 4242))])
        #expect(waited >= InstanceGate.lockRetry)
    }

    /// The first UI-role launch takes `app.lock`, switches to `.regular` before building its UI, builds it once and
    /// signals nothing; the lock is held until released, so a second taker finds it held.
    @Test func firstLaunchTakesTheLockBecomesRegularAndBuildsTheInterfaceOnce() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "instance"))
        let policy = RecordedPolicy()
        let yielder = RecordedYielder()
        let signals = RecordedSignals()
        var policiesWhenBuilt: [NSApplication.ActivationPolicy] = []

        // Act
        let attempt = await RoleLockTaker().takeAppLock(paths)
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: yielder, signals: signals, recording: RecordedMilestones()
        ) { lock -> HeldRoleLock in
            policiesWhenBuilt = policy.policies
            return lock
        }
        let held: HeldRoleLock? = if case .interface(let lock) = start { lock } else { nil }
        let presenceWhileHeld = RoleLock.isAppRunning(paths)
        held?.release()
        let presenceAfter = RoleLock.isAppRunning(paths)

        // Assert
        #expect(held != nil)
        #expect(policiesWhenBuilt == [.regular])
        #expect(yielder.yields == 0)
        #expect(signals.posted.isEmpty)
        #expect(presenceWhileHeld == .running)
        #expect(presenceAfter == .notRunning)
    }

    /// Whether `start` is an activator's.
    static func isActivator<Interface>(_ start: InstanceStart<Interface>) -> Bool {
        guard case .activator = start else {
            return false
        }
        return true
    }
}

/// Records the activation policies set.
@MainActor
final class RecordedPolicy: ActivationPolicyControl {
    /// The policies, in order.
    private(set) var policies: [NSApplication.ActivationPolicy] = []

    /// None yet.
    init() {}

    /// Records `policy`.
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        policies.append(policy)
        return true
    }
}

/// Records yields to the running UI; macOS accepts them, for the pid 4242.
@MainActor
final class RecordedYielder: InterfaceYielding {
    /// The yields.
    private(set) var yields = 0

    /// None yet.
    init() {}

    /// Counts the yield.
    func yieldToRunningInterface() -> ActivatorOutcome {
        yields += 1
        return .handedOver(pid: 4242)
    }
}

/// Records the process signals posted.
final class RecordedSignals: ProcessSignals {
    /// The signals, in order.
    private let signals = Mutex<[ProcessSignal]>([])

    /// None yet.
    init() {}

    /// The signals posted so far.
    var posted: [ProcessSignal] {
        signals.withLock { $0 }
    }

    /// Records `signal`.
    func post(_ signal: ProcessSignal) {
        signals.withLock { $0.append(signal) }
    }

    /// No other process.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// Why a startup test could not be set up.
enum StartupTestError: Error {
    /// The running UI's lock could not be taken on a fresh root.
    case lockNotTaken
}
