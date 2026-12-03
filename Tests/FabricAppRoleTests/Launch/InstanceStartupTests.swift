import AppKit
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The UI role's `instanceLock` phase (PN 1.13, 1.8.7 step 3; C100) over the real `app.lock` of a scratch root.
///
/// Weaker oracle than `secondAutomatedLaunchSignalsFirstAndExitsWithoutWindow` (the `gui` suite's
/// `BackgroundInstanceLaunchTests`, which launches the bundled app twice): here the second launch is this process taking the lock a
/// second time through another open file, as a second process does, and its yield and signal go to recorders.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InstanceStartupTests {
    /// C100: while a running UI holds `app.lock`, a second UI-role launch retries for exactly the phase's 500 ms of
    /// manual time (still retrying at 499 ms, done at 500 ms), becomes an accessory, yields
    /// activation to the running UI once, posts `activationRequested` and builds no UI at all.
    @Test func heldLockIsRetriedForExactlyFiveHundredMillisecondsOfManualTimeThenTheLaunchYields() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "instance"))
        let time = ManualTimeSource()
        guard case .acquired(let running) = await RoleLock.acquireApp(paths, retryFor: .zero, time: time.timeSource) else {
            throw StartupTestError.lockNotTaken
        }
        let policy = RecordedPolicy(initial: .regular)
        var policyAtHandover: NSApplication.ActivationPolicy?
        let yielder = RecordedYielder { policyAtHandover = policy.activationPolicy() }
        let signals = RecordedSignals()
        let milestones = RecordedMilestones()
        var built = 0
        let taker = RoleLockTaker(time: time.timeSource)
        let taking = time.activity.root("test.instanceLock") { await taker.takeAppLock(paths) }
        await time.continuous.sleepers(atLeast: 1)

        // Act
        await time.advance(by: .milliseconds(499))
        let retryingAt499Milliseconds = time.continuous.sleeperCount
        await time.advance(by: .milliseconds(1))
        let retryingAt500Milliseconds = time.continuous.sleeperCount
        taking.cancel()
        let attempt = await taking.value
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: yielder, signals: signals, recording: milestones
        ) { _ -> Int in
            built += 1
            return built
        }
        running.release()

        // Assert
        #expect(retryingAt499Milliseconds == 1)
        #expect(retryingAt500Milliseconds == 0)
        #expect(Self.isActivator(start))
        #expect(built == 0)
        #expect(policyAtHandover == .regular)
        #expect(policy.policies == [.accessory])
        #expect(yielder.yields == 1)
        #expect(signals.posted == [.activationRequested])
        #expect(milestones.milestones == [.activator(.handedOver(pid: 4242))])
    }

    /// A running UI that quits 200 ms into a second launch's retry window loses `app.lock` to the launch's next retry,
    /// 20 ms later on the manual clock: the launch becomes the UI, keeps its regular policy while building its UI, builds
    /// it once and yields to nobody.
    @Test func lockReleasedInsideTheRetryWindowIsTakenAtTheNextRetryAndTheLaunchBuildsTheInterface() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "instance"))
        let time = ManualTimeSource()
        guard case .acquired(let running) = await RoleLock.acquireApp(paths, retryFor: .zero, time: time.timeSource) else {
            throw StartupTestError.lockNotTaken
        }
        let policy = RecordedPolicy(initial: .regular)
        let yielder = RecordedYielder()
        let signals = RecordedSignals()
        var policiesWhenBuilt: [NSApplication.ActivationPolicy] = []
        let taker = RoleLockTaker(time: time.timeSource)
        let taking = time.activity.root("test.instanceLock") { await taker.takeAppLock(paths) }
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .milliseconds(200))

        // Act
        running.release()
        let retryingAfterTheRelease = time.continuous.sleeperCount
        await time.advance(by: .milliseconds(20))
        let retryingAt220Milliseconds = time.continuous.sleeperCount
        taking.cancel()
        let attempt = await taking.value
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: yielder, signals: signals, recording: RecordedMilestones()
        ) { lock -> HeldRoleLock in
            policiesWhenBuilt = policy.policies
            return lock
        }
        let held: HeldRoleLock? = if case .interface(let lock) = start { lock } else { nil }
        let presenceWhileHeld = RoleLock.isAppRunning(paths)
        held?.release()

        // Assert
        #expect(retryingAfterTheRelease == 1)
        #expect(retryingAt220Milliseconds == 0)
        #expect(held != nil)
        #expect(policiesWhenBuilt.isEmpty)
        #expect(yielder.yields == 0)
        #expect(signals.posted.isEmpty)
        #expect(presenceWhileHeld == .running)
    }

    /// The first UI-role launch takes `app.lock`, keeps its regular policy while building its UI, builds it once and
    /// signals nothing; the lock is held until released, so a second taker finds it held.
    @Test func firstLaunchTakesTheLockAndBuildsTheInterfaceOnce() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "instance"))
        let policy = RecordedPolicy(initial: .regular)
        let yielder = RecordedYielder()
        let signals = RecordedSignals()
        var policiesWhenBuilt: [NSApplication.ActivationPolicy] = []

        // Act
        let attempt = await RoleLockTaker(time: ManualTimeSource().timeSource).takeAppLock(paths)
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
        #expect(policiesWhenBuilt.isEmpty)
        #expect(yielder.yields == 0)
        #expect(signals.posted.isEmpty)
        #expect(presenceWhileHeld == .running)
        #expect(presenceAfter == .notRunning)
    }

    /// B54: a copy started for a suite run (it carries the suite driver) takes the lock and builds its interface while
    /// still an accessory: it asks to turn regular only once it is active, so it cannot come to the front by itself
    /// when macOS has just seen real input.
    @Test(arguments: [false, true]) func aSuiteCopyStaysAnAccessoryUntilItIsFirstActive(hasDriver: Bool) async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "suite-instance"))
        let policy = RecordedPolicy(initial: .accessory)
        var policiesWhenBuilt: [NSApplication.ActivationPolicy] = []
        let socket = URL(filePath: "/Volumes/Scratch/suite/root/driver/socket", directoryHint: .notDirectory)
        let activation = InterfaceActivation(mark: .suite("gui"), driver: hasDriver ? .socket(socket, root: socket.deletingLastPathComponent()) : .none)

        // Act
        let attempt = await RoleLockTaker(time: ManualTimeSource().timeSource).takeAppLock(paths)
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: RecordedYielder(), signals: RecordedSignals(), recording: RecordedMilestones(),
            activation: activation
        ) { lock -> HeldRoleLock in
            policiesWhenBuilt = policy.policies
            return lock
        }
        if case .interface(let lock) = start { lock.release() }

        // Assert
        #expect(activation == .onceActive)
        #expect(policiesWhenBuilt.isEmpty && policy.policies.isEmpty)
        #expect(policy.waitsForActivation == 1)
    }

    /// LaunchServices grants a bundled GUI its regular policy. Preserve that grant from check-in through window
    /// creation even if the environment contains test-driver variables.
    @Test func shippingLaunchPreservesTheRegularPolicyThroughWindowCreation() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "shipping-instance"))
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/A2/root", SuiteDriverChoice.variable: "/Volumes/Scratch/acceptance/3/A2/root/driver/socket"]
        let shipping = try AppLaunchOptions.read(bundle: Bundle(for: ShippingBundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let policy = RecordedPolicy(initial: .regular)
        var policiesWhenBuilt: [NSApplication.ActivationPolicy] = []

        // Act
        let activation = InterfaceActivation(mark: .production, driver: shipping.driver)
        let attempt = await RoleLockTaker(time: ManualTimeSource().timeSource).takeAppLock(paths)
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: policy, yielder: RecordedYielder(), signals: RecordedSignals(), recording: RecordedMilestones(),
            activation: activation
        ) { lock -> HeldRoleLock in
            policiesWhenBuilt = policy.policies
            return lock
        }
        if case .interface(let lock) = start { lock.release() }

        // Assert
        #expect(activation == .workspace)
        #expect(policiesWhenBuilt.isEmpty && policy.policies.isEmpty)
        #expect(policy.waitsForActivation == 0)
    }

    /// A second automated launch can deliver work to the first without transferring keyboard focus.
    @Test func duplicateSuiteLaunchOnlySignalsTheRunningCopy() {
        // Arrange
        let yielder = RecordedYielder()
        let signals = RecordedSignals()
        let milestones = RecordedMilestones()

        // Act
        let start = InstanceStartup.start(.activator, policy: RecordedPolicy(initial: .accessory), yielder: yielder,
            signals: signals, recording: milestones, activation: .onceActive) { _ in Issue.record("duplicate built a window") }

        // Assert
        #expect(Self.isActivator(start))
        #expect(yielder.yields == 0)
        #expect(signals.posted == [.activationRequested])
        #expect(milestones.milestones == [.activator(.signalledInBackground)])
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

    private let initial: NSApplication.ActivationPolicy

    init(initial: NSApplication.ActivationPolicy) {
        self.initial = initial
    }

    func activationPolicy() -> NSApplication.ActivationPolicy {
        policies.last ?? initial
    }

    /// How many times the policy was asked to turn regular once the app is active.
    private(set) var waitsForActivation = 0

    /// Records `policy`.
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        policies.append(policy)
        return true
    }

    /// Records the wait for activation.
    func becomeRegularOnceActive() {
        waitsForActivation += 1
    }
}

/// A class of this test bundle, whose bundle has no suite mark, as the shipping app's has none.
private final class ShippingBundleMarker {}

/// Records yields to the running UI; macOS accepts them, for the pid 4242.
@MainActor
final class RecordedYielder: InterfaceYielding {
    /// The yields.
    private(set) var yields = 0

    private let onYield: () -> Void

    init(onYield: @escaping () -> Void = {}) {
        self.onYield = onYield
    }

    /// Counts the yield.
    func yieldToRunningInterface() -> ActivatorOutcome {
        onYield()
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
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// Why a startup test could not be set up.
enum StartupTestError: Error {
    /// The running UI's lock could not be taken on a fresh root.
    case lockNotTaken
}
