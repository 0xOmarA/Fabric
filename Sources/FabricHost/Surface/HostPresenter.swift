internal import FabricCore
internal import FabricJSON
internal import FabricNotify

/// The host's presenter: the `RecordingPresenter` over the root's shared notification center, with every add and
/// removal also written as an event (PN 4.4 "presenter calls with role and timestamp"), so a test can follow one host's
/// calls in its own event stream while the center's journal holds every host's.
///
/// The `presenterFailure` control line makes every later add fail as the platform's center can (PN 4.3 "presenter
/// rejection and hour-long presenter failure") until it is cleared: `unavailable` (the center does not answer, so the
/// pass is retried and five minutes without progress is `posterStalled`) or `refused` (the request is rejected as
/// invalid). A failed add is reported with `"call": "addFailed"` and never reaches the shared center.
///
/// ```
/// ← {"event": "presenter", "data": {"call": "add", "identifier": "fab1.…", "category": "message", "sound": "standard", "role": "agent", "at": 812}}
/// ← {"event": "presenter", "data": {"call": "addFailed", "identifier": "fab1.…", "failure": "unavailable", "role": "agent", "at": 913}}
/// ```
actor HostPresenter: NotificationPresenter {
    /// The recording presenter.
    private let base: any NotificationPresenter
    /// Where events go.
    private let output: HostOutput
    /// The host's role, carried by every event.
    private let role: HostRole
    /// How adds fail now.
    private var addFailure = PresenterAddFailure.succeeds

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

    /// Makes every later add fail as `failure` says, until another call changes it.
    func failAdds(_ failure: PresenterAddFailure) {
        addFailure = failure
    }

    /// Adds `request` and reports the call, or fails it as the control line asked.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        if let failure = addFailure.failure {
            output.event(
                "presenter",
                JSONObject(members: [
                    JSONObject.Member(key: "call", value: "addFailed"), JSONObject.Member(key: "identifier", value: .string(request.identifier.rawValue)),
                    JSONObject.Member(key: "failure", value: .string(addFailure.name)), JSONObject.Member(key: "role", value: .string(role.name)),
                ]))
            throw failure
        }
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

/// How the host's presenter fails adds (`presenterFailure`, PN 4.3).
enum PresenterAddFailure: Sendable, Equatable {
    /// Adds go to the shared center (the line's `none`).
    case succeeds
    /// The center does not answer: `PresenterFailure.unavailable(.centerError)`, retried by the poster.
    case unavailable
    /// The center rejects every request as invalid: `PresenterFailure.refused(.invalidRequest)`.
    case refused

    /// The mode of a control line's `adds` value.
    init?(name: String) {
        switch name {
        case "none": self = .succeeds
        case "unavailable": self = .unavailable
        case "refused": self = .refused
        default: return nil
        }
    }

    /// The failure an add throws, `nil` when adds succeed.
    var failure: PresenterFailure? {
        switch self {
        case .succeeds: nil
        case .unavailable: .unavailable(.centerError)
        case .refused: .refused(.invalidRequest)
        }
    }

    /// The name events carry.
    var name: String {
        switch self {
        case .succeeds: "none"
        case .unavailable: "unavailable"
        case .refused: "refused"
        }
    }
}
