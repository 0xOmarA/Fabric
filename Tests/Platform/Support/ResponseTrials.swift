import FabricTestChannel
import Foundation

/// A gesture `FabricTestDriver` performs on a probe notification (PN-M1, PN-M2, PN-M4).
enum NotificationGesture: String, CaseIterable, Encodable {
    /// A click on the notification (its default action).
    case click
    /// Reply, typing `ResponseTrial.replyText`, then Send.
    case reply
    /// The "Mark as Read" action button.
    case markAsRead

    /// The driver command for this gesture on `match`, watching `target`'s presence for three seconds afterwards.
    func command(_ match: NotificationMatch, watching target: PresenceTarget) -> DriverCommand {
        let watch = PresenceWatch(target: target, milliseconds: 3000)
        return switch self {
        case .click: .clickNotification(match: match, scope: .bannerOrNotificationCenter, watch: watch)
        case .reply: .replyToNotification(match: match, scope: .bannerOrNotificationCenter, text: ResponseTrial.replyText, watch: watch)
        case .markAsRead:
            .pressNotificationAction(match: match, scope: .bannerOrNotificationCenter, action: "Mark as Read", watch: watch)
        }
    }
}

/// Which process received a notification response.
enum ResponseReceiver: String, Encodable {
    /// The UI-role process that was running when the gesture happened.
    case runningInterface
    /// The headless role.
    case headless
    /// A UI-role process that started after the gesture (macOS launched the UI itself).
    case newInterface
    /// A one-shot probe recorded it, which no designed routing does.
    case oneShot
    /// No probe process recorded the response within 15 seconds.
    case notObserved
}

/// What one gesture on one probe notification showed.
struct ResponseObservation: Encodable {
    /// The gesture.
    let gesture: NotificationGesture
    /// The role that posted the notification.
    let postedBy: ProbeRole
    /// The notification identifier.
    let notification: String
    /// Who recorded the response.
    let receiver: ResponseReceiver
    /// The receiving process.
    let receiverPid: Int32?
    /// `plain` or `textReply`, as the receiver recorded it.
    let responseKind: String?
    /// The action identifier the receiver recorded (`com.apple.UNNotificationDefaultActionIdentifier`, `reply`,
    /// `markRead`).
    let actionIdentifier: String?
    /// Where the driver found the notification and what it pressed.
    let action: ActionOutcome
    /// UI-role processes that started after the gesture.
    let interfaceLaunches: [Int32]
    /// Activator instances that yielded to a running UI role after the gesture (W0-3 warm).
    let activatorsYielded: Int
    /// The frontmost pid once the driver finished watching.
    let frontmostPid: Int32?
}

/// Runs one gesture on one freshly posted probe notification and classifies the outcome.
enum ResponseTrial {
    /// The text every reply types.
    static let replyText = "pn-reply"

    /// Posts `notification` from `role`, performs `gesture` through the driver and waits up to 15 s for a probe to
    /// record the response. `interface` is the UI-role pid running before the gesture, if any.
    static func run(
        _ gesture: NotificationGesture, postedBy role: ProbeRole, notification: String, interface: Int32?,
        bundle: ScratchBundle, driver: TestDriver
    ) async throws(PlatformCheckError) -> ResponseObservation {
        let mark = try bundle.records().count
        let post = try await bundle.perform("post", on: role, argument: notification)
        guard post.values["outcome"] == "posted" else {
            throw .processFailed("posting \(notification) from \(role) failed: \(post.values)")
        }
        let action = try driver.act(gesture.command(bundle.match(notification), watching: bundle.presenceTarget))
        let response = try await bundle.optionalRecord(within: .seconds(15)) {
            $0.kind == .notificationResponse && $0.values["notification"] == notification
        }
        let later = try bundle.records().dropFirst(mark)
        let launches = later.filter { $0.kind == .launched && $0.role == .app }.map(\.pid)
        return ResponseObservation(
            gesture: gesture, postedBy: role, notification: notification,
            receiver: receiver(of: response, interface: interface), receiverPid: response?.pid,
            responseKind: response?.values["kind"], actionIdentifier: response?.values["action"], action: action,
            interfaceLaunches: launches, activatorsYielded: later.filter { $0.kind == .activatorYielded }.count,
            frontmostPid: action.frontmost?.pid)
    }

    /// Classifies the process that recorded `response`.
    static func receiver(of response: ProbeRecord?, interface: Int32?) -> ResponseReceiver {
        guard let response else {
            return .notObserved
        }
        return switch response.role {
        case .agent: .headless
        case .app: response.pid == interface ? .runningInterface : .newInterface
        case .oneShot: .oneShot
        }
    }
}

/// Sequential asynchronous mapping for the trials, which must not overlap.
extension Sequence {
    /// The results of `transform` applied to each element in order, one after the other.
    func sequentialMap<Result, Failure: Error>(
        _ transform: (Element) async throws(Failure) -> Result
    ) async throws(Failure) -> [Result] {
        var results: [Result] = []
        for element in self {
            results.append(try await transform(element))
        }
        return results
    }
}
