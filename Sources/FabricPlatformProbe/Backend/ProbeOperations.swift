/// The platform calls behind the commands of PN-P1 to PN-P6, one implementation per `ProbeBackend`, so the same
/// checks run once through direct calls and once through FabricPlatform's production adapters.
///
/// Each call answers with the record values of its command. Both implementations use the same keys and the same
/// value names wherever the platform answer is the same (`outcome`, `status`, `authorization`, `delivered`,
/// `decision`), so the checks read either backend alike; where an adapter answers in its own vocabulary (a process
/// classification instead of the raw application, a launch outcome without the pid) the key differs and the checks
/// assert that backend's key. Calls run on the main actor, like every AppKit call of the probe; the adapters hop off
/// it themselves.
@MainActor
protocol ProbeOperations {
    /// Which backend this is, recorded in every launch record.
    var backend: ProbeBackend { get }

    /// Registers the notification categories both roles register at start (PN 1.8.7).
    func registerCategories() async

    /// Registers the agent job of the bundle's launch-agent plist (PN-P1, PN-P2): `outcome` and `status`.
    func register() async -> [String: String]

    /// Unregisters the agent job: `outcome` and `status`; from the headless role the answer may never come (W0-9).
    func unregister() async -> [String: String]

    /// The agent job's status by name: `status`.
    func registrationStatus() async -> [String: String]

    /// Posts a notification with `identifier`, naming `role` and its pid in the body: `outcome` and `identifier`.
    func post(identifier: String, role: ProbeRole) async -> [String: String]

    /// The identifiers of the bundle's delivered notifications, sorted and comma separated: `delivered`, `count`.
    func listDelivered() async -> [String: String]

    /// Removes the delivered notification with `identifier`: `removed`.
    func remove(identifier: String) async -> [String: String]

    /// Removes every delivered notification this backend lists: `removed`.
    func removeAllDelivered() async -> [String: String]

    /// The notification permission by name: `authorization`.
    func authorization() async -> [String: String]

    /// Requests notification permission, which may show the system prompt: `decision`.
    func requestAuthorization() async -> [String: String]

    /// What this backend learns about `pid` (W0-12, backbone F24).
    func resolveApplication(pid: Int32) async -> [String: String]

    /// Launches a fresh UI-role instance with the activation argument `sequence` (PN 1.8.7, PN-P3): `outcome` and
    /// `sequence`.
    func openFreshInstance(sequence: Int) async -> [String: String]

    /// Posts the process signal PN-P4 waits for in the headless role: `posted`.
    func postSignal() -> [String: String]

    /// Records every process signal another process posts, as `signalReceived` with `signal`, for as long as the
    /// role runs.
    func observeSignals(recordingWith recorder: ProbeRecorder) async

    /// An activator's warm path (PN 1.8.7 step 3, W0-3): yields to the running UI role and reports its pid as
    /// `target` when there is one.
    func yieldToRunningInterface() -> [String: String]
}

/// The process signal the checks send between roles, by the name both backends record.
enum ProbeSignal {
    /// `ProcessSignal.accountsChanged`: global and payload-free, so it needs no account key.
    static let name = "accountsChanged"
}
