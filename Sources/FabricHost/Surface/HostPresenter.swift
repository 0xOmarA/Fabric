internal import FabricCore
internal import FabricJSON
internal import FabricNotify

/// The host's presenter: the `RecordingPresenter` over the root's shared notification center, with every add and
/// removal also written as an event (PN 4.4 "presenter calls with role and timestamp"), so a test can follow one host's
/// calls in its own event stream while the center's journal holds every host's.
///
/// ```
/// ← {"event": "presenter", "data": {"call": "add", "identifier": "fab1.…", "category": "message", "sound": "standard", "role": "agent", "at": 812}}
/// ```
actor HostPresenter: NotificationPresenter {
    /// The recording presenter.
    private let base: any NotificationPresenter
    /// Where events go.
    private let output: HostOutput
    /// The host's role, carried by every event.
    private let role: HostRole

    /// A presenter forwarding to `base` and reporting to `output` as `role`.
    init(base: any NotificationPresenter, output: HostOutput, role: HostRole) {
        self.base = base
        self.output = output
        self.role = role
    }

    /// The shared permission.
    func authorization() async -> PresenterAuthorization {
        await base.authorization()
    }

    /// Asks for the permission.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        await base.requestAuthorization()
    }

    /// The delivered list.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        try await base.delivered()
    }

    /// Adds `request` and reports the call.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        try await base.add(request)
        output.event(
            "presenter",
            JSONObject(members: [
                JSONObject.Member(key: "call", value: "add"), JSONObject.Member(key: "identifier", value: .string(request.identifier.rawValue)),
                JSONObject.Member(key: "category", value: .string(request.category.rawValue)),
                JSONObject.Member(key: "sound", value: .string(request.sound.rawValue)),
                JSONObject.Member(key: "interruption", value: .string(request.interruption.rawValue)),
                JSONObject.Member(key: "role", value: .string(role.name)),
            ]))
    }

    /// Removes `identifiers` and reports the call.
    func remove(_ identifiers: [NotificationIdentifier]) async {
        await base.remove(identifiers)
        output.event(
            "presenter",
            JSONObject(members: [
                JSONObject.Member(key: "call", value: "remove"),
                JSONObject.Member(key: "identifiers", value: .array(identifiers.map { .string($0.rawValue) })),
                JSONObject.Member(key: "role", value: .string(role.name)),
            ]))
    }
}
