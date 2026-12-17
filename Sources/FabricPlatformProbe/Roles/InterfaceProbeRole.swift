internal import AppKit
internal import FabricCore
internal import FabricPlatform
internal import os
internal import UserNotifications

/// The UI role stand-in that LaunchServices starts (PN 1.8.7, 1.13): activation policy `.accessory` until it
/// holds the interface lock, then `.regular` with one window. An instance that finds the lock held is an
/// activator: it yields activation to the running UI role, tells it which activation it relays and exits without
/// a window (PN-P3, W0-3).
@MainActor
struct InterfaceProbeRole {
    /// Where this role records.
    let recorder: ProbeRecorder
    /// The bundle identifier of the scratch bundle.
    let bundleIdentifier: String
    /// The backend that performs the platform calls, the activator's yield included.
    let operations: any ProbeOperations
    /// The relayed activation this launch carries, if any.
    let activation: ActivationRequest

    /// Runs the role; returns only by exiting.
    func run() async -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        switch InterfaceLock.acquire(in: recorder.folder) {
        case .held(let lock):
            await runAsInterface(application, holding: lock)
        case .heldByAnother:
            yieldToRunningInterface(application)
        case .unavailable(let reason):
            Log.platform.fault("platform probe cannot open its interface lock: \(reason, privacy: .public)")
            exit(EX_CANTCREAT)
        }
    }

    /// The first instance: becomes a regular application, shows its window and answers commands; it records its
    /// launch once its categories are registered, from a job of the run loop.
    private func runAsInterface(_ application: NSApplication, holding lock: InterfaceLock) async -> Never {
        let responder = NotificationResponder(recorder: recorder, relay: .activateSelf)
        UNUserNotificationCenter.current().delegate = responder
        let jobs = ProbeJobs()
        let executor = CommandExecutor(
            recorder: recorder, bundleIdentifier: bundleIdentifier, operations: operations, jobs: jobs)
        let recorder = self.recorder
        let commands = DistributedListener(name: ProbeChannel.commands(of: bundleIdentifier)) { userInfo in
            executor.handle(userInfo)
        }
        let activations = DistributedListener(name: ProbeChannel.activation(of: bundleIdentifier)) { userInfo in
            ProbeFocus.activate()
            recorder.record(.activated, values: userInfo)
        }
        application.setActivationPolicy(.regular)
        let window = ProbeWindow.make(pid: ProcessInfo.processInfo.processIdentifier)
        // Placed before it is ordered front: it is ordered before the role activates, so it would show behind the
        // active app's window on the other display, and the watch would move it only once it showed there. While the
        // run asks for the built-in display the role does not activate (`ProbeFocus`), so it never takes the person's
        // focus and its window stays behind theirs.
        ProbeWindowScreen.placement().place(window)
        window.makeKeyAndOrderFront(nil)
        ProbeFocus.activate()
        let operations = self.operations
        let launchValues = activationValues
        jobs.submit {
            await operations.registerCategories()
            recorder.record(
                .launched,
                values: LaunchFacts.current(backend: operations.backend).merging(launchValues) { current, _ in current })
        }
        await ProbeRunLoop.run(
            application, performing: jobs, keepingAlive: [lock.handle, responder, commands, activations, window])
    }

    /// An activator: yields activation to the running UI role through its backend, relays the activation and exits,
    /// never becoming a regular application.
    private func yieldToRunningInterface(_ application: NSApplication) -> Never {
        let yield = operations.yieldToRunningInterface()
        DistributedNotificationCenter.default().postNotificationName(
            ProbeChannel.activation(of: bundleIdentifier), object: nil, userInfo: activationValues,
            deliverImmediately: true)
        let context = ["policy": ActivationPolicyName.of(application.activationPolicy()), "backend": operations.backend.rawValue]
        let values = yield.merging(context) { current, _ in current }
        recorder.record(.activatorYielded, values: values.merging(activationValues) { current, _ in current })
        exit(EXIT_SUCCESS)
    }

    /// The activation sequence as record values; empty for a plain launch.
    private var activationValues: [String: String] {
        switch activation {
        case .plainLaunch: [:]
        case .relayed(let sequence): ["sequence": String(sequence)]
        }
    }
}
