internal import AppKit

/// The direct platform calls of the wave-0 checks (PLAN W0.7): `UNUserNotificationCenter`, `SMAppService`,
/// `NSRunningApplication`, `NSWorkspace` and `DistributedNotificationCenter`, through the probe's own wrappers.
///
/// The wrappers report through completion handlers; each call here waits for that handler with a continuation, so the
/// command executor treats both backends alike.
@MainActor
struct PlatformCallOperations: ProbeOperations {
    /// The bundle identifier, which names the agent plist and the signal channel.
    let bundleIdentifier: String

    /// Always `.platformCalls`.
    var backend: ProbeBackend { .platformCalls }

    /// The probe's own category, with a text reply and one action button.
    func registerCategories() async {
        NotificationProbe.registerCategories()
    }

    /// `SMAppService.agent(plistName:).register()`.
    func register() async -> [String: String] {
        RegistrationProbe.register(bundleIdentifier: bundleIdentifier)
    }

    /// `SMAppService.agent(plistName:).unregister()`, answered when its completion handler runs.
    func unregister() async -> [String: String] {
        await withCheckedContinuation { continuation in
            RegistrationProbe.unregister(bundleIdentifier: bundleIdentifier) { continuation.resume(returning: $0) }
        }
    }

    /// `SMAppService.agent(plistName:).status`.
    func registrationStatus() async -> [String: String] {
        RegistrationProbe.status(bundleIdentifier: bundleIdentifier)
    }

    /// `UNUserNotificationCenter.add` of a probe notification.
    func post(identifier: String, role: ProbeRole) async -> [String: String] {
        await withCheckedContinuation { continuation in
            NotificationProbe.post(identifier: identifier, role: role) { continuation.resume(returning: $0) }
        }
    }

    /// `getDeliveredNotifications`.
    func listDelivered() async -> [String: String] {
        await withCheckedContinuation { continuation in
            NotificationProbe.listDelivered { continuation.resume(returning: $0) }
        }
    }

    /// `removeDeliveredNotifications(withIdentifiers:)`.
    func remove(identifier: String) async -> [String: String] {
        NotificationProbe.remove(identifier: identifier)
    }

    /// `removeAllDeliveredNotifications`.
    func removeAllDelivered() async -> [String: String] {
        NotificationProbe.removeAllDelivered()
    }

    /// `getNotificationSettings`, by `UNAuthorizationStatus` name.
    func authorization() async -> [String: String] {
        await withCheckedContinuation { continuation in
            NotificationProbe.authorization { continuation.resume(returning: $0) }
        }
    }

    /// `requestAuthorization(options: [.alert, .sound, .badge])`.
    func requestAuthorization() async -> [String: String] {
        await withCheckedContinuation { continuation in
            NotificationProbe.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// `NSRunningApplication(processIdentifier:)`: `resolution`, and the bundle identifier, executable and policy of a
    /// resolved pid.
    func resolveApplication(pid: Int32) async -> [String: String] {
        RunningApplicationProbe.resolve(pid: pid)
    }

    /// `NSWorkspace.openApplication` of a new instance, with the launched pid as `launchedPid`.
    func openFreshInstance(sequence: Int) async -> [String: String] {
        await withCheckedContinuation { continuation in
            ActivationProbe.openFreshInstance(sequence: sequence) { continuation.resume(returning: $0) }
        }
    }

    /// A distributed notification on the probe's signal channel, delivered immediately.
    func postSignal() -> [String: String] {
        DistributedNotificationCenter.default().postNotificationName(
            ProbeChannel.signal(of: bundleIdentifier), object: nil, userInfo: ["signal": ProbeSignal.name],
            deliverImmediately: true)
        return ["posted": ProbeSignal.name]
    }

    /// Observes the probe's signal channel with `.deliverImmediately` and records each notification's `userInfo`, which
    /// names the signal.
    func observeSignals(recordingWith recorder: ProbeRecorder) async {
        let (signals, continuation) = AsyncStream.makeStream(of: [String: String].self)
        let listener = DistributedListener(name: ProbeChannel.signal(of: bundleIdentifier)) { userInfo in
            continuation.yield(userInfo)
        }
        defer { extendLifetime(listener) }
        for await userInfo in signals {
            recorder.record(.signalReceived, values: userInfo)
        }
    }

    /// Yields to a `.regular` process of this bundle other than this one, found with
    /// `NSRunningApplication.runningApplications(withBundleIdentifier:)`.
    func yieldToRunningInterface() -> [String: String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            $0.processIdentifier != own && $0.activationPolicy == .regular
        }
        guard let running else {
            return [:]
        }
        NSApplication.shared.yieldActivation(to: running)
        return ["target": String(running.processIdentifier)]
    }
}
