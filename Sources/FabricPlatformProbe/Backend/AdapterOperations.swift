internal import FabricCore
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// FabricPlatform's production adapters behind the commands of PN-P1 to PN-P6 (W10.1's acceptance): the
/// `UserNotificationPresenter` both roles post, list, remove and read the permission through, the
/// `ServiceManagementRegistration` of the bundle's agent job, `RunningProcessProbe`'s classification of a pid,
/// `ApplicationLauncher`'s cold launch and activator yield, and `DistributedProcessSignals` under the bundle
/// identifier.
///
/// Every adapter is created for the scratch bundle the probe runs from, exactly as the production roles create them
/// for theirs (the presenter of the running bundle, the job `<id>.agent.plist`, the bundle's executable). The checks'
/// notification identifiers are in Fabric's `fab1.` format, because the presenter lists only Fabric's notifications.
@MainActor
struct AdapterOperations: ProbeOperations {
    /// The bundle's notification center, as both roles use it.
    private let presenter: UserNotificationPresenter
    /// The bundle's agent job.
    private let registration: ServiceManagementRegistration
    /// Classifies pids against the bundle's executable.
    private let processes: RunningProcessProbe
    /// Launches fresh UI-role instances of the bundle and yields to a running one; it keeps the activation hand-over
    /// of its last launch, so one launcher serves the whole process.
    private let launcher: ApplicationLauncher
    /// The process signals of the bundle identifier's namespace, one sender per process.
    private let signals: DistributedProcessSignals

    /// The adapters of the running bundle, whose identifier is `bundleIdentifier`; throws outside an application
    /// bundle, where UserNotifications is unavailable.
    init(bundleIdentifier: String) throws(PresenterSetupError) {
        presenter = try UserNotificationPresenter()
        registration = ServiceManagementRegistration(bundleIdentifier: bundleIdentifier)
        processes = RunningProcessProbe()
        launcher = ApplicationLauncher(time: .system, environment: ProbeWindowScreen.environment())
        signals = DistributedProcessSignals(namespace: bundleIdentifier)
    }

    /// Always `.productionAdapters`.
    var backend: ProbeBackend { .productionAdapters }

    /// Fabric's category table in the base-language words.
    func registerCategories() async {
        await presenter.registerCategories(vocabulary: .base)
    }

    /// `ServiceManagementRegistration.register()`, and the status afterwards.
    func register() async -> [String: String] {
        do {
            try await registration.register()
            return ["outcome": "registered", "status": AdapterNames.status(await registration.status())]
        } catch {
            return AdapterNames.failure(error).merging(["status": AdapterNames.status(await registration.status())]) { current, _ in current }
        }
    }

    /// `ServiceManagementRegistration.unregister()`, and the status afterwards.
    func unregister() async -> [String: String] {
        do {
            try await registration.unregister()
            return ["outcome": "unregistered", "status": AdapterNames.status(await registration.status())]
        } catch {
            return AdapterNames.failure(error).merging(["status": AdapterNames.status(await registration.status())]) { current, _ in current }
        }
    }

    /// `ServiceManagementRegistration.status()`.
    func registrationStatus() async -> [String: String] {
        ["status": AdapterNames.status(await registration.status())]
    }

    /// `UserNotificationPresenter.add` of a message-category notification with `identifier`.
    func post(identifier: String, role: ProbeRole) async -> [String: String] {
        let request: PresenterRequest
        do {
            request = try AdapterNotifications.request(identifier: identifier, role: role)
        } catch {
            return ["outcome": "failed", "identifier": identifier, "reason": "identifierRefused"]
        }
        do {
            try await presenter.add(request)
            return ["outcome": "posted", "identifier": identifier]
        } catch {
            return ["outcome": "failed", "identifier": identifier, "reason": String(describing: error)]
        }
    }

    /// `UserNotificationPresenter.delivered()`.
    func listDelivered() async -> [String: String] {
        do {
            let identifiers = try await presenter.delivered().map(\.identifier.rawValue).sorted()
            return ["delivered": identifiers.joined(separator: ","), "count": String(identifiers.count)]
        } catch {
            return ["outcome": "failed", "reason": String(describing: error)]
        }
    }

    /// `UserNotificationPresenter.remove` of one identifier.
    func remove(identifier: String) async -> [String: String] {
        do {
            await presenter.remove([try NotificationIdentifier(identifier)])
            return ["removed": identifier]
        } catch {
            return ["outcome": "failed", "identifier": identifier, "reason": "identifierRefused"]
        }
    }

    /// `UserNotificationPresenter.remove` of everything `delivered()` lists, which is every Fabric notification of
    /// the bundle.
    func removeAllDelivered() async -> [String: String] {
        do {
            let delivered = try await presenter.delivered().map(\.identifier)
            await presenter.remove(delivered)
            return ["removed": "all", "count": String(delivered.count)]
        } catch {
            return ["outcome": "failed", "reason": String(describing: error)]
        }
    }

    /// `UserNotificationPresenter.authorization()`, by `PresenterAuthorization` name.
    func authorization() async -> [String: String] {
        ["authorization": AdapterNames.authorization(await presenter.authorization())]
    }

    /// `UserNotificationPresenter.requestAuthorization()`.
    func requestAuthorization() async -> [String: String] {
        ["decision": AdapterNames.decision(await presenter.requestAuthorization())]
    }

    /// `RunningProcessProbe.identify(pid:)`: `classification` (`headlessRole`, `uiRole`, `unconfirmed` or
    /// `notRunning`), which is what decides whether the app may send `SIGTERM` (backbone 3.3).
    func resolveApplication(pid: Int32) async -> [String: String] {
        ["classification": AdapterNames.classification(await processes.identify(pid: pid)), "pid": String(pid)]
    }

    /// `ApplicationLauncher.openFreshInstance(.request(sequence))`; the adapter does not report the launched pid, so
    /// the check finds the launched process by the sequence it records.
    func openFreshInstance(sequence: Int) async -> [String: String] {
        let outcome = await launcher.openFreshInstance(.request(ActivationSequence(value: Int64(sequence))))
        return AdapterNames.launch(outcome).merging(["sequence": String(sequence)]) { current, _ in current }
    }

    /// `DistributedProcessSignals.post(.accountsChanged)`.
    func postSignal() -> [String: String] {
        signals.post(.accountsChanged)
        return ["posted": ProbeSignal.name]
    }

    /// `DistributedProcessSignals.incoming()`, each signal recorded by name.
    func observeSignals(recordingWith recorder: ProbeRecorder) async {
        for await signal in signals.incoming() {
            recorder.record(.signalReceived, values: ["signal": AdapterNames.signal(signal)])
        }
    }

    /// `ApplicationLauncher.yieldToRunningInterface()`: `yield` names the outcome, `target` the running UI role.
    func yieldToRunningInterface() -> [String: String] {
        AdapterNames.yield(launcher.yieldToRunningInterface())
    }
}
