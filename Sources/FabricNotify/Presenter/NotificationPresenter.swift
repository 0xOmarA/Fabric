package import FabricCore

/// The boundary to the operating system's notification center (PN 1.8.6; backbone G2, 10.2): declared here, at the
/// lowest consuming level, implemented by FabricPlatform's `UserNotificationPresenter` over `UNUserNotificationCenter`
/// and by FabricTestDoubles' `RecordingPresenter`.
///
/// Both roles have one bundle identifier, so every presenter of the bundle lists and removes the same notifications
/// and reads the same permission (F-PN12, F-PN21). Presenters are actors and run off the main thread; the poster
/// calls them sequentially within a pass, and `delivered()` always returns before the pass reads its store snapshot
/// (PN 1.8.3), which is what lets the reconciler remove `D − L` without ever removing what it just posted.
///
/// ```swift
/// let delivered = try await presenter.delivered()           // read first
/// let rows = try await readers.read { try PresentedSnapshot.read(in: $0) }   // store second
/// try await presenter.add(request)                          // re-adding an identifier replaces in place
/// ```
package protocol NotificationPresenter: Actor {
    /// The bundle's notification permission, read now (`notificationSettings()`); it cannot fail.
    func authorization() async -> PresenterAuthorization

    /// Asks the user for permission (`requestAuthorization(options: [.alert, .sound])`); shows the system prompt
    /// while the permission is `notDetermined` (F-PN20).
    func requestAuthorization() async -> AuthorizationRequestOutcome

    /// Every delivered notification of the bundle, whichever process added it.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification]

    /// Adds `request`, replacing a delivered notification with the same identifier.
    func add(_ request: PresenterRequest) async throws(PresenterFailure)

    /// Removes delivered notifications, and requests still waiting for their delay (`PresentationTiming.after`), by
    /// identifier; an identifier the center does not hold is ignored.
    func remove(_ identifiers: [NotificationIdentifier]) async

    /// Returns once the center lists every notification this presenter added, or when the calling task is cancelled
    /// (the caller bounds the wait). A yielding owner waits for it before it lets the account go, so the next owner's
    /// delivered list holds the yielding owner's last adds and none is read as dismissed (`UnlistedAdds`).
    func awaitListing() async
}

extension NotificationPresenter {
    /// A presenter whose center lists each add as it completes has nothing to wait for.
    package func awaitListing() async {}
}

/// One notification as the presenter hands it to the notification center: the typed request rendered into text
/// and mapped to the presenter's fields (PN 1.8.6).
package struct PresenterRequest: Sendable, Equatable {
    /// The request identifier.
    package let identifier: NotificationIdentifier
    /// `threadIdentifier`: `fab1.<AccountKey>.g.<room>[.<thread root>]`, or the health notices' group.
    package let threadIdentifier: String
    /// `categoryIdentifier`, which selects the actions.
    package let category: NotificationCategory
    /// Title, subtitle and body.
    package let content: RenderedNotificationText
    /// The sound.
    package let sound: NotificationSound
    /// The interruption level.
    package let interruption: Interruption
    /// `userInfo["x-fabric-open"]`: where a click goes.
    package let activation: ActivationURL
    /// `relevanceScore`.
    package let relevance: NotificationRelevanceScore
    /// What the notification carries in `userInfo` beyond its identifier.
    package let marker: NotificationMarker
    /// When the center shows it: at once, or after a delay that a removal of its identifier before then cancels (the
    /// update notice of PN 1.4).
    package let timing: PresentationTiming

    /// A request from its parts.
    package init(
        identifier: NotificationIdentifier, threadIdentifier: String, category: NotificationCategory, content: RenderedNotificationText,
        sound: NotificationSound, interruption: Interruption, activation: ActivationURL, relevance: NotificationRelevanceScore,
        marker: NotificationMarker, timing: PresentationTiming = .now
    ) {
        self.timing = timing
        self.identifier = identifier
        self.threadIdentifier = threadIdentifier
        self.category = category
        self.content = content
        self.sound = sound
        self.interruption = interruption
        self.activation = activation
        self.relevance = relevance
        self.marker = marker
    }

    /// The presenter request of a ledger row's `request`, with the sound and interruption the reconciler decided
    /// (the payload's own, or silent and passive for a stale first present, PN 1.8.3).
    package init(
        presenting request: PresentationRequest, sound: NotificationSound, interruption: Interruption, renderer: NotificationTextRenderer,
        accountForSubtitle: UserId? = nil, isDirect: Bool = false
    ) {
        self.init(
            identifier: request.identifier, threadIdentifier: request.group.threadIdentifier, category: request.category,
            content: renderer.render(request.text, accountForSubtitle: accountForSubtitle, isDirect: isDirect), sound: sound, interruption: interruption,
            activation: ActivationURL(.notification(request.destination)), relevance: request.relevance, marker: .plain)
    }
}

/// When the notification center shows a request.
package enum PresentationTiming: Sendable, Hashable {
    /// As soon as it is added.
    case now
    /// This long after it is added, unless a removal of its identifier comes first (a time-interval trigger); until
    /// then the delivered list does not hold it.
    case after(Duration)
}

/// What a notification carries in `userInfo` beyond its identifier and activation URL.
package enum NotificationMarker: Sendable, Hashable {
    /// Nothing more: a ledger notification, whose identifier names everything (also a delivered health notice
    /// whose tag could not be read, which `HealthNoticePlanner` replaces).
    case plain
    /// A health notice's scope and problem (PN 1.10.2).
    case healthNotice(HealthNoticeTag)
}

/// One entry of the delivered list.
package struct DeliveredNotification: Sendable, Hashable {
    /// Its identifier.
    package let identifier: NotificationIdentifier
    /// What it carries beyond the identifier.
    package let marker: NotificationMarker

    /// An entry from its parts.
    package init(identifier: NotificationIdentifier, marker: NotificationMarker) {
        self.identifier = identifier
        self.marker = marker
    }
}

/// Why a presenter call failed.
package enum PresenterFailure: Error, Sendable, Equatable {
    /// The notification center refused this request as invalid: retrying cannot help, so the row is rejected
    /// (`rejected(.presenterRejected)`) and the lane continues (PN 1.8.3).
    case refused(PresenterRefusal)
    /// The notification center did not answer; the pass is retried under the backbone's retry policy, and five
    /// minutes without progress is `posterStalled` (PN 1.8.3, 1.10.2).
    case unavailable(PresenterUnavailability)
}

/// Why a request was refused.
package enum PresenterRefusal: Sendable, Equatable {
    /// Its content or identifier was not accepted.
    case invalidRequest
}

/// Why the notification center did not answer.
package enum PresenterUnavailability: Sendable, Equatable {
    /// The center reported an error that may pass.
    case centerError
    /// The call did not complete in time.
    case timedOut
}
