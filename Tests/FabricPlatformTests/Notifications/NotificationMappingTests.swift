import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import Foundation
import Testing
import UserNotifications

/// The presenter's mapping to UserNotifications (PN 1.8.6, 1.8.1, 1.8.7): the category table of PN 1.8.6, the content
/// fields of a request, the delivered list read back with health tags, the permission states and the decoding of
/// responses. Nothing here touches the notification center, which needs an application bundle.
struct NotificationMappingTests {
    /// Every category has exactly the actions, identifiers, options and placeholder of DESIGN 3.27.2's HIG table: no
    /// category adds an Open button (the default click opens), a request without a supported method offers Ignore
    /// alone, and the agent-access categories have no action.
    @Test func notificationActionsFollowTheHIGTable() {
        // Arrange
        let vocabulary = CategoryVocabulary.base

        // Act
        let categories = NotificationCategoryTable.categories(vocabulary: vocabulary)
        let described = categories.sorted { $0.identifier < $1.identifier }.map(NotificationFixture.describe)

        // Assert
        #expect(
            described == [
                "callWaiting [answer:Answer:foreground, decline:Decline:] Call",
                "fab1.a.attention [] ",
                "fab1.a.request [] ",
                "fab1.a.sent [] New activity",
                "fab1.a.step [] ",
                "health [] ",
                "invite [accept:Accept:, decline:Decline:destructive] Invitation",
                "message [reply:Reply:text, markRead:Mark as Read:] Message",
                "missedCall [callBack:Call Back:foreground] Missed call",
                "placeholder [markRead:Mark as Read:] Message",
                "quarantinedActivity [] New activity",
                "responseNotSent [] Message not sent",
                "ring [answer:Answer:foreground, decline:Decline:destructive] Call",
                "summary [markRead:Mark as Read:] Messages",
                "unsupportedCall [] Call",
                "verificationRequest [verify:Verify:foreground, ignore:Ignore:] Verification request",
                "verificationRequestUnsupported [ignore:Ignore:] Verification request",
            ])
    }

    /// A request's identifier group, category, text, sound, interruption, relevance and activation URL land in the
    /// content's fields, and a health notice carries its tag.
    @Test func requestFieldsLandInTheContent() throws {
        // Arrange
        let ring = try NotificationFixture.request(category: .ring, sound: .ring, interruption: .active, relevance: .twoMemberRoom, marker: .plain)
        let tag = try HealthNoticeTag(scope: .agent, problem: HealthProblemCode("syncStalled"))
        let health = try NotificationFixture.request(category: .health, sound: .none, interruption: .passive, relevance: .other, marker: .healthNotice(tag))

        // Act
        let ringContent = NotificationContentMapping.content(of: ring)
        let healthContent = NotificationContentMapping.content(of: health)

        // Assert
        #expect(ringContent.title == "Room" && ringContent.subtitle == "Sender" && ringContent.body == "Calling")
        #expect(ringContent.threadIdentifier == ring.threadIdentifier)
        #expect(ringContent.categoryIdentifier == "ring")
        #expect(ringContent.sound == UNNotificationSound(named: UNNotificationSoundName("fabric-ring.caf")))
        #expect(ringContent.interruptionLevel == .active)
        #expect(ringContent.relevanceScore == 0.8)
        #expect(ringContent.userInfo as? [String: String] == ["x-fabric-open": ring.activation.text])
        #expect(healthContent.sound == nil && healthContent.interruptionLevel == .passive && healthContent.subtitle.isEmpty)
        #expect(healthContent.userInfo as? [String: String] == ["x-fabric-open": health.activation.text, "x-fabric-health": "agent|syncStalled"])
    }

    /// The delivered list keeps Fabric's notifications with their health tag, a health notice whose tag cannot be read
    /// as plain, and leaves foreign identifiers out.
    @Test func deliveredEntriesReadBackWithTheirHealthTag() throws {
        // Arrange
        let cases: [(String, [AnyHashable: Any])] = [
            ("fab1.00112233445566778899aabbccddeeff.e.1", ["x-fabric-open": "x"]), ("fab1.h.agent", ["x-fabric-health": "agent|syncStalled"]),
            ("fab1.h.agent", ["x-fabric-health": "broken"]), ("probe-1", [:]),
        ]

        // Act
        let readings = cases.map { NotificationContentMapping.delivered(identifier: $0.0, userInfo: $0.1) }

        // Assert
        let tag = try HealthNoticeTag(scope: .agent, problem: HealthProblemCode("syncStalled"))
        #expect(
            readings == [
                .fabric(DeliveredNotification(identifier: try NotificationIdentifier("fab1.00112233445566778899aabbccddeeff.e.1"), marker: .plain)),
                .fabric(DeliveredNotification(identifier: try NotificationIdentifier("fab1.h.agent"), marker: .healthNotice(tag))),
                .fabric(DeliveredNotification(identifier: try NotificationIdentifier("fab1.h.agent"), marker: .plain)), .foreign,
            ])
    }

    /// The permission table of PN 1.8.1: authorised or provisional with alerts or Notification Center on is
    /// `authorized`, with both off `alertsOff`; denied and undetermined map to themselves.
    @Test func settingsMapToThePermission() {
        // Arrange
        let cases: [(UNAuthorizationStatus, UNNotificationSetting, UNNotificationSetting)] = [
            (.authorized, .enabled, .enabled), (.authorized, .disabled, .enabled), (.provisional, .disabled, .enabled), (.authorized, .disabled, .disabled),
            (.denied, .enabled, .enabled), (.notDetermined, .disabled, .disabled),
        ]

        // Act
        let mapped = cases.map { NotificationContentMapping.authorization(status: $0.0, alerts: $0.1, center: $0.2) }

        // Assert
        #expect(mapped == [.authorized, .authorized, .authorized, .alertsOff, .denied, .notDetermined])
    }

    /// Responses decode to the runtime's delivered response: click and dismissal identifiers, registered actions,
    /// typed replies, unknown categories and actions, and a foreign notification.
    @Test func responsesDecodeToDeliveredResponses() throws {
        // Arrange
        let id = "fab1.00112233445566778899aabbccddeeff.e.1"
        let fields = [
            ResponseFields(identifier: id, category: "message", action: UNNotificationDefaultActionIdentifier, reply: .none, activation: .present("u")),
            ResponseFields(identifier: id, category: "message", action: UNNotificationDismissActionIdentifier, reply: .none, activation: .absent),
            ResponseFields(identifier: id, category: "message", action: "reply", reply: .typed("hi"), activation: .present("u")),
            ResponseFields(identifier: id, category: "ring", action: "decline", reply: .none, activation: .present("u")),
            ResponseFields(identifier: id, category: "future", action: "future", reply: .none, activation: .present("u")),
            ResponseFields(identifier: "probe-1", category: "probe", action: "reply", reply: .none, activation: .absent),
        ]

        // Act
        let readings = fields.map(ResponseMapping.read)

        // Assert
        let identifier = try NotificationIdentifier(id)
        #expect(
            readings == [
                .fabric(DeliveredResponse(identifier: identifier, category: .known(.message), action: .defaultClick, activation: .present("u"))),
                .fabric(DeliveredResponse(identifier: identifier, category: .known(.message), action: .dismissed, activation: .absent)),
                .fabric(DeliveredResponse(identifier: identifier, category: .known(.message), action: .reply(UserText("hi")), activation: .present("u"))),
                .fabric(DeliveredResponse(identifier: identifier, category: .known(.ring), action: .action(.decline), activation: .present("u"))),
                .fabric(DeliveredResponse(identifier: identifier, category: .unknown("future"), action: .unknown("future"), activation: .present("u"))),
                .foreign,
            ])
    }

    /// Invalid-request errors of UserNotifications refuse the request; every other error leaves the center
    /// unavailable for a retry.
    @Test func addErrorsSplitIntoRefusedAndUnavailable() {
        // Arrange
        let errors: [(String, Int)] = [
            (UNErrorDomain, UNError.Code.notificationInvalidNoContent.rawValue), (UNErrorDomain, UNError.Code.attachmentCorrupt.rawValue),
            (UNErrorDomain, UNError.Code.notificationsNotAllowed.rawValue), (NSCocoaErrorDomain, 4),
        ]

        // Act
        let failures = errors.map { PresenterErrorMapping.failure(domain: $0.0, code: $0.1) }

        // Assert
        #expect(failures == [.refused(.invalidRequest), .refused(.invalidRequest), .unavailable(.centerError), .unavailable(.centerError)])
    }

    /// Outside an application bundle (this test process) the presenter is not created, because UserNotifications
    /// would raise an exception there.
    @Test func presenterRefusesAProcessOutsideAnApplicationBundle() {
        // Arrange
        let bundle = Bundle.main

        // Act
        let error = #expect(throws: PresenterSetupError.self) { try UserNotificationPresenter(bundle: bundle) }

        // Assert
        #expect(error == .notInAnApplicationBundle)
    }
}

/// Requests and descriptions of the mapping tests.
enum NotificationFixture {
    /// A request of `category` with the given presentation.
    static func request(
        category: NotificationCategory, sound: NotificationSound, interruption: Interruption, relevance: NotificationRelevanceScore, marker: NotificationMarker
    ) throws -> PresenterRequest {
        let account = try AccountKey("00112233445566778899aabbccddeeff")
        return PresenterRequest(
            identifier: try NotificationIdentifier("fab1.00112233445566778899aabbccddeeff.e.1"),
            threadIdentifier: "fab1.00112233445566778899aabbccddeeff.g.1", category: category,
            content: RenderedNotificationText(title: "Room", subtitle: category == .health ? nil : "Sender", body: "Calling"), sound: sound,
            interruption: interruption, activation: ActivationURL(.healthFix(.account(account))), relevance: relevance, marker: marker)
    }

    /// `identifier [action:title:kind, ...] placeholder`, kind being `text`, `foreground`, `destructive` or empty.
    static func describe(_ category: UNNotificationCategory) -> String {
        let actions = category.actions.map { action -> String in
            let kind: String
            if action is UNTextInputNotificationAction {
                kind = "text"
            } else if action.options.contains(.foreground) {
                kind = "foreground"
            } else if action.options.contains(.destructive) {
                kind = "destructive"
            } else {
                kind = ""
            }
            return "\(action.identifier):\(action.title):\(kind)"
        }
        return "\(category.identifier) [\(actions.joined(separator: ", "))] \(category.hiddenPreviewsBodyPlaceholder)"
    }
}
