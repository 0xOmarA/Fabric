internal import AppKit
internal import FabricCore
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
    /// The relayed activation this launch carries, if any.
    let activation: ActivationRequest

    /// Runs the role; returns only by exiting.
    func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        switch InterfaceLock.acquire(in: recorder.folder) {
        case .held(let lock):
            runAsInterface(application, holding: lock)
        case .heldByAnother:
            yieldToRunningInterface(application)
        case .unavailable(let reason):
            Log.platform.fault("platform probe cannot open its interface lock: \(reason, privacy: .public)")
            exit(EX_CANTCREAT)
        }
    }

    /// The first instance: becomes a regular application, shows its window and answers commands.
    private func runAsInterface(_ application: NSApplication, holding lock: InterfaceLock) -> Never {
        NotificationProbe.registerCategories()
        let responder = NotificationResponder(recorder: recorder, relay: .activateSelf)
        UNUserNotificationCenter.current().delegate = responder
        let executor = CommandExecutor(recorder: recorder, bundleIdentifier: bundleIdentifier)
        let recorder = self.recorder
        let commands = DistributedListener(name: ProbeChannel.commands(of: bundleIdentifier)) { userInfo in
            executor.handle(userInfo)
        }
        let activations = DistributedListener(name: ProbeChannel.activation(of: bundleIdentifier)) { userInfo in
            application.activate()
            recorder.record(.activated, values: userInfo)
        }
        application.setActivationPolicy(.regular)
        let window = ProbeWindow.make(pid: ProcessInfo.processInfo.processIdentifier)
        window.makeKeyAndOrderFront(nil)
        application.activate()
        recorder.record(.launched, values: LaunchFacts.current().merging(activationValues) { current, _ in current })
        withExtendedLifetime(lock) {
            withExtendedLifetime(responder) {
                withExtendedLifetime(commands) {
                    withExtendedLifetime(activations) {
                        withExtendedLifetime(window) {
                            application.run()
                        }
                    }
                }
            }
        }
        exit(EXIT_SUCCESS)
    }

    /// An activator: yields activation to the running UI role, relays the activation and exits, never becoming a
    /// regular application.
    private func yieldToRunningInterface(_ application: NSApplication) -> Never {
        let own = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            $0.processIdentifier != own && $0.activationPolicy == .regular
        }
        if let running {
            application.yieldActivation(to: running)
        }
        DistributedNotificationCenter.default().postNotificationName(
            ProbeChannel.activation(of: bundleIdentifier), object: nil, userInfo: activationValues,
            deliverImmediately: true)
        let values: [String: String?] = [
            "target": running.map { String($0.processIdentifier) },
            "policy": ActivationPolicyName.of(application.activationPolicy()),
        ]
        recorder.record(
            .activatorYielded,
            values: values.compactMapValues { $0 }.merging(activationValues) { current, _ in current })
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
