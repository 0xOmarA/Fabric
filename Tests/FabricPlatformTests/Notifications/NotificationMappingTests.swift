import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import Foundation
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing
import UserNotifications

/// The presenter's mapping to UserNotifications (PN 1.8.6, 1.8.1, 1.8.7): the category table of PN 1.8.6, the content
/// fields of a request, the delivered list read back with health tags, the permission states and the decoding of
/// responses. Nothing here touches the notification center, which needs an application bundle.
@Suite(.scratchDirectory)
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
        let ringContent = NotificationContentMapping.content(of: ring, sounds: .played)
        let healthContent = NotificationContentMapping.content(of: health, sounds: .played)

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

    /// A suite bundle's notifications make no sound (ES 1.6.6, E5): every request, the ring and the standard sound
    /// included, maps to content without a sound, and its presenter asks for alerts and the badge; the shipping app's keep their
    /// sounds and ask for both, each with the Dock badge (E11).
    @Test func suiteBundleNotificationsCarryNoSound() throws {
        // Arrange
        let requests = try [NotificationSound.ring, .standard, .none].map { sound in
            try NotificationFixture.request(category: .ring, sound: sound, interruption: .active, relevance: .other, marker: .plain)
        }

        // Act
        let silent = requests.map { NotificationContentMapping.content(of: $0, sounds: .silent).sound }
        let played = requests.map { NotificationContentMapping.content(of: $0, sounds: .played).sound }

        // Assert
        #expect(silent == [nil, nil, nil])
        #expect(played == [UNNotificationSound(named: UNNotificationSoundName("fabric-ring.caf")), .default, nil])
        #expect(NotificationSounds.silent.authorizationOptions == [.alert, .badge])
        #expect(NotificationSounds.played.authorizationOptions == [.alert, .sound, .badge])
    }

    /// Only an application bundle without the suite key plays notification sounds: a bundle `bundle.sh --suite`
    /// assembled, which both roles of a suite run from, a folder that is no application bundle and this test runner's
    /// own main bundle are silent.
    @Test func onlyTheShippingAppsNotificationsPlaySounds() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "bundles")
        let shipping = try NotificationFixture.bundle(in: root, named: "Fabric.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier])
        let suite = try NotificationFixture.bundle(
            in: root, named: "Suite.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier, NotificationSounds.suiteKey: "gui"])
        let plain = try NotificationFixture.bundle(in: root, named: "Fabric.bundle", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier])

        // Act
        let sounds = [shipping, suite, plain, Bundle.main].map(NotificationSounds.init(of:))

        // Assert
        #expect(sounds == [.played, .silent, .silent, .silent])
        #expect(NotificationSounds.suiteKey == "FabricTestSuite")
    }

    /// A suite bundle's presenter never asks for the notification permission, which would raise the system prompt (no
    /// test raises one, docs/TESTING.md 2 "Devices"): its permission reads the center and answers from the permission as
    /// it stands, granted while authorised, asking the center nothing. Only the shipping app's asks, for alerts, sounds
    /// and the Dock badge (E11: without the badge, macOS hides the badge once notifications are allowed).
    @Test func suiteBundleNeverAsksForThePermissionAndAnswersFromItsStanding() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "bundles")
        let suite = try NotificationFixture.bundle(
            in: root, named: "Suite.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier, NotificationSounds.suiteKey: "gui"])
        let shipping = try NotificationFixture.bundle(in: root, named: "Fabric.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier])
        let suiteCenters = PresenterAuthorization.allCases.map { PermissionCenter(standing: $0, answer: .granted) }
        let shippingCenter = PermissionCenter(standing: .notDetermined, answer: .notGranted)

        // Act
        var suiteAnswers: [AuthorizationRequestOutcome] = []
        for center in suiteCenters {
            suiteAnswers.append(await NotificationPermission(of: suite, center: center).request())
        }
        let shippingAnswer = await NotificationPermission(of: shipping, center: shippingCenter).request()

        // Assert
        #expect(PresenterAuthorization.allCases == [.authorized, .alertsOff, .denied, .notDetermined])
        #expect(suiteAnswers == [.granted, .granted, .notGranted, .notGranted])
        #expect(suiteCenters.map(\.calls) == Array(repeating: ["standing"], count: 4))
        #expect(shippingAnswer == .notGranted)
        #expect(shippingCenter.calls == ["ask alert, sound, badge"])
    }

    /// A permission already allowed whose Dock badge macOS never recorded (allowed while Fabric asked for alerts and
    /// sounds alone) is asked again once per process for every option, the shipping app's and a suite bundle's alike,
    /// since macOS shows no prompt once the permission is decided; a permission undecided or denied, or one with the badge
    /// recorded, is never asked from a read (E11).
    @Test func aDecidedPermissionWithoutTheBadgeIsAskedForItOnce() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "bundles")
        let shipping = try NotificationFixture.bundle(in: root, named: "Fabric.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier])
        let suite = try NotificationFixture.bundle(
            in: root, named: "Suite.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier, NotificationSounds.suiteKey: "gui"])
        let allowed = PermissionCenter(standing: .authorized, answer: .granted, badge: .neverAsked)
        let suiteAllowed = PermissionCenter(standing: .alertsOff, answer: .granted, badge: .neverAsked)
        let recorded = PermissionCenter(standing: .authorized, answer: .granted, badge: .off)
        let undecided = PermissionCenter(standing: .notDetermined, answer: .granted, badge: .neverAsked)
        let denied = PermissionCenter(standing: .denied, answer: .granted, badge: .neverAsked)

        // Act
        let permission = NotificationPermission(of: shipping, center: allowed)
        _ = await permission.read()
        _ = await permission.read()
        _ = await NotificationPermission(of: suite, center: suiteAllowed).read()
        for center in [recorded, undecided, denied] {
            _ = await NotificationPermission(of: shipping, center: center).read()
        }

        // Assert
        #expect(allowed.calls == ["standing", "badge", "ask alert, sound, badge", "standing", "badge"])
        #expect(suiteAllowed.calls == ["standing", "badge", "ask alert, badge"])
        #expect(recorded.calls == ["standing", "badge"])
        #expect(undecided.calls == ["standing"])
        #expect(denied.calls == ["standing"])
    }

    /// A request whose alert the person has not answered ends the moment its task is cancelled (a quit, a log out, a
    /// restart, a stop of the background part), as abandoned, and an answer that comes after that changes nothing: no
    /// stop of either role waits for the alert. The stand-in center never shows anything.
    @Test func aRequestTheAlertHasNotAnsweredEndsAbandonedWhenItsTaskIsCancelled() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "bundles")
        let shipping = try NotificationFixture.bundle(in: root, named: "Fabric.app", info: ["CFBundleIdentifier": Channel.tests.bundleIdentifier])
        let center = PermissionCenter(standing: .notDetermined, answer: nil)
        let permission = NotificationPermission(of: shipping, center: center)
        let asking = Task { await permission.request() }
        var asked = center.asked.makeAsyncIterator()
        _ = await asked.next()

        // Act
        asking.cancel()
        center.answerWaitingRequest(.granted)
        let outcome = await asking.value

        // Assert
        #expect(center.calls == ["ask alert, sound, badge"])
        #expect(outcome == .abandoned)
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

    /// The permission self-tests report each status, alert setting and alert style by its own name, the names the
    /// acceptance runner reads (`authorized` and `enabled` let a notification row run), so no other state can pass
    /// for permission.
    @Test func permissionReadingsNameEachState() {
        // Arrange
        let statuses: [UNAuthorizationStatus] = [.authorized, .denied, .notDetermined, .provisional]
        let settings: [UNNotificationSetting] = [.enabled, .disabled, .notSupported]
        let styles: [UNAlertStyle] = [.none, .banner, .alert]

        // Act
        let statusNames = statuses.map { NotificationPermissionCheck.name(of: $0) }
        let settingNames = settings.map { NotificationPermissionCheck.name(of: $0) }
        let styleNames = styles.map { NotificationPermissionCheck.name(of: $0) }

        // Assert
        #expect(statusNames == ["authorized", "denied", "notDetermined", "provisional"])
        #expect(settingNames == ["enabled", "disabled", "notSupported"])
        #expect(styleNames == ["none", "banner", "alert"])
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
        let time = ManualTimeSource().timeSource

        // Act
        let error = #expect(throws: PresenterSetupError.self) { try UserNotificationPresenter(bundle: bundle, time: time) }

        // Assert
        #expect(error == .notInAnApplicationBundle)
    }
}

/// Requests and descriptions of the mapping tests.
/// A notification center's permission fixed by the test, which records each read and each request and answers every
/// request with `answer` without showing anything; with no `answer` a request waits, as the system's alert does until
/// the person clicks, until the test answers it (`answerWaitingRequest(_:)`).
final class PermissionCenter: NotificationPermissionCenter, Sendable {
    /// The permission as it stands.
    let standingAuthorization: PresenterAuthorization
    /// The Dock badge's setting.
    let badge: BadgeSetting
    /// The answer to a request, nil when a request waits for the test.
    let answer: AuthorizationRequestOutcome?
    /// The reads and requests, in order, and the reply of a request still waiting.
    private let state = Mutex<(calls: [String], waiting: (@Sendable (AuthorizationRequestOutcome) -> Void)?)>(([], nil))
    /// Yields once for each request.
    let asked: AsyncStream<Void>
    /// The feeding side of `asked`.
    private let asking: AsyncStream<Void>.Continuation

    /// A center whose permission is `standing`, answering a request with `answer`, or leaving it waiting when nil.
    init(standing: PresenterAuthorization, answer: AuthorizationRequestOutcome?, badge: BadgeSetting = .on) {
        standingAuthorization = standing
        self.answer = answer
        self.badge = badge
        (asked, asking) = AsyncStream.makeStream(of: Void.self)
    }

    /// The reads and requests, in order: `standing`, `ask alert, sound`.
    var calls: [String] {
        state.withLock { $0.calls }
    }

    /// Records the read.
    func standing() async -> PresenterAuthorization {
        state.withLock { $0.calls.append("standing") }
        return standingAuthorization
    }

    /// Records the read of the badge setting.
    func badgeSetting() async -> BadgeSetting {
        state.withLock { $0.calls.append("badge") }
        return badge
    }

    /// Records the request with the options asked for, and answers it now or leaves it waiting.
    func ask(for options: UNAuthorizationOptions, answer reply: @escaping @Sendable (AuthorizationRequestOutcome) -> Void) {
        let named: [(UNAuthorizationOptions, String)] = [(.alert, "alert"), (.sound, "sound"), (.badge, "badge")]
        state.withLock { state in
            state.calls.append("ask " + named.filter { options.contains($0.0) }.map(\.1).joined(separator: ", "))
            if answer == nil {
                state.waiting = reply
            }
        }
        asking.yield(())
        if let answer {
            reply(answer)
        }
    }

    /// The person answers the request still waiting with `outcome`.
    func answerWaitingRequest(_ outcome: AuthorizationRequestOutcome) {
        let reply = state.withLock { state in
            defer { state.waiting = nil }
            return state.waiting
        }
        reply?(outcome)
    }
}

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

    /// A bundle folder `name` in `root` whose `Info.plist` holds `info`.
    static func bundle(in root: URL, named name: String, info: [String: String]) throws -> Bundle {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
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
