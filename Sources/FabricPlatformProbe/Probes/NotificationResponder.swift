internal import AppKit
internal import UserNotifications

/// The probe's notification delegate, installed by both roles like Fabric's `NotificationResponseRouter`
/// (PN 1.8.7): it records which process received a click, a reply or an action (W0-1, W0-2; PN-M1, PN-M2) and then
/// opens the UI the way that role would.
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// Where responses are recorded.
    private let recorder: ProbeRecorder
    /// What this role does after recording a response.
    private let relay: ResponseRelay

    /// A responder for the role that `recorder` records as.
    init(recorder: ProbeRecorder, relay: ResponseRelay) {
        self.recorder = recorder
        self.relay = relay
    }

    /// Records the response (notification identifier, action, whether text came with it) and relays it.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let kind = response is UNTextInputNotificationResponse ? ResponseKind.textReply : ResponseKind.plain
        recorder.record(
            .notificationResponse,
            values: [
                "notification": response.notification.request.identifier,
                "action": response.actionIdentifier,
                "kind": kind.rawValue,
            ])
        let relay = self.relay
        let recorder = self.recorder
        DispatchQueue.main.async {
            relay.perform(recorder: recorder)
        }
        completionHandler()
    }

    /// Shows probe notifications even while a probe process is frontmost, so `FabricTestDriver` can click them; silently,
    /// because a test makes no sound.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}

/// What a role does with a notification response after recording it.
enum ResponseRelay: Sendable {
    /// The headless role: launch a fresh UI-role instance (`ActivationRelay`'s path, PN 1.8.7).
    case launchFreshInterface
    /// The UI role: bring itself to the front, unless the run asks for the built-in display (`ProbeFocus`).
    case activateSelf

    /// Performs the relay on the main thread.
    @MainActor
    func perform(recorder: ProbeRecorder) {
        switch self {
        case .launchFreshInterface:
            ActivationProbe.openFreshInstance(sequence: ActivationProbe.responseSequence) { values in
                recorder.record(.commandResult, token: "response-relay", values: values)
            }
        case .activateSelf:
            ProbeFocus.activate()
        }
    }
}

/// Whether a response carried text (an inline reply) or not (a click or an action button).
enum ResponseKind: String {
    /// A click or an action button.
    case plain
    /// An inline reply.
    case textReply
}
