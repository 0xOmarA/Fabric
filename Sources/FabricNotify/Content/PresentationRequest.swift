package import FabricCore
package import FabricStore

/// Everything the reconciler needs to present one notification (PN 1.7.10; sealed in
/// `notify_presented.payload`).
///
/// The ledger builds it at commit time; the reconciler renders `text` with `FabricStrings` and hands the rest
/// to the presenter (PN 1.8.6). Re-adding the identifier replaces the earlier notification.
package struct PresentationRequest: Sendable, Equatable {
    /// Identifier (re-adding it replaces the earlier notification).
    package let identifier: NotificationIdentifier
    /// Grouping: account and room, plus thread root for thread notifications.
    package let group: NotificationGroup
    /// Category, which selects actions.
    package let category: NotificationCategory
    /// Typed text, rendered and localised by the reconciler.
    package let text: NotificationText
    /// Sound after the sound rules of PN 1.7.4 step 9 and 1.7.5.
    package let sound: NotificationSound
    /// `.active` for presents and ring re-alerts, `.passive` for updates and summaries; the reconciler adds a
    /// stale first present `.passive` whatever this says (PN 1.8.3).
    package let interruption: Interruption
    /// Where a click goes.
    package let destination: NotificationDestination
    /// The presenter's relevance hint (PN 1.8.6): highlight 1.0, two-member room 0.8, other 0.5, summary 0.3.
    package let relevance: NotificationRelevanceScore

    /// A request from its parts.
    package init(
        identifier: NotificationIdentifier, group: NotificationGroup, category: NotificationCategory, text: NotificationText,
        sound: NotificationSound, interruption: Interruption, destination: NotificationDestination, relevance: NotificationRelevanceScore
    ) {
        self.identifier = identifier
        self.group = group
        self.category = category
        self.text = text
        self.sound = sound
        self.interruption = interruption
        self.destination = destination
        self.relevance = relevance
    }

    /// The same request as a silent, passive update (PN 1.8.2: an update never alerts).
    package var silentUpdate: PresentationRequest {
        PresentationRequest(
            identifier: identifier, group: group, category: category, text: text, sound: .none, interruption: .passive,
            destination: destination, relevance: relevance)
    }

    /// The same request with another text (a stricter privacy level's, `LedgerPreferences.setPrivacy`).
    package func with(text: NotificationText) -> PresentationRequest {
        PresentationRequest(
            identifier: identifier, group: group, category: category, text: text, sound: sound, interruption: interruption,
            destination: destination, relevance: relevance)
    }

    /// The same request with another sound and interruption (the sound rules decide them after the content).
    package func with(sound: NotificationSound, interruption: Interruption) -> PresentationRequest {
        PresentationRequest(
            identifier: identifier, group: group, category: category, text: text, sound: sound, interruption: interruption,
            destination: destination, relevance: relevance)
    }
}

/// How notifications of one account and room (and thread) group in Notification Center (PN 1.8.6:
/// `threadIdentifier` `fab1.<AccountKey>.g.<room>[.<thread root>]`).
package struct NotificationGroup: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The room, absent for alerts that name no room.
    package let room: RoomNid?
    /// The thread root, for notifications of a thread.
    package let threadRoot: EventNid?

    /// A group from its parts.
    package init(account: AccountKey, room: RoomNid?, threadRoot: EventNid?) {
        self.account = account
        self.room = room
        self.threadRoot = threadRoot
    }

    /// The `threadIdentifier` the presenter sets.
    package var threadIdentifier: String {
        let room = room.map { ".\($0.value)" } ?? ""
        let thread = threadRoot.map { ".\($0.value)" } ?? ""
        return "\(NotificationIdentifier.accountPrefix(account))g\(room)\(thread)"
    }
}

/// The category of a notification, which selects its actions (PN 1.8.6).
package enum NotificationCategory: String, Sendable, Equatable, CaseIterable {
    /// Reply, Mark as Read.
    case message
    /// Mark as Read.
    case placeholder
    /// Accept, Decline.
    case invite
    /// Answer, Decline.
    case ring
    /// Answer, Decline (silent).
    case callWaiting
    /// Call Back.
    case missedCall
    /// Mark as Read.
    case summary
    /// Verify, Ignore.
    case verificationRequest
    /// Ignore only: a verification request whose methods hold none Fabric offers (DESIGN 3.27.3, PN 1.7.10, CR-W14-23).
    case verificationRequestUnsupported
    /// No actions; a click opens the conversation (DESIGN 3.27.2: the default click is the HIG's Open).
    case responseNotSent
    /// No actions; a click opens the conversation.
    case quarantinedActivity
    /// No actions; a click opens the notice's fix (health notices, W8.1).
    case health
    /// No actions.
    case unsupportedCall
    /// Agent access: an app asks to be approved (agent access 4.4 step 3; CR-W14-29); no actions, a click opens the
    /// approval sheet.
    case agentRequest = "fab1.a.request"
    /// Agent access: a Fabric-side step only the user can answer (4.7); no actions, a click opens the step sheet.
    case agentStep = "fab1.a.step"
    /// Agent access: an agent's operation waits for the user (4.7); no actions, a click opens the destination's sheet.
    case agentAttention = "fab1.a.attention"
    /// Agent access: an agent sent a message ("Notify me when it sends", 4.2); no actions, a click opens the
    /// conversation.
    case agentSent = "fab1.a.sent"

    /// Whether the notification uses the ordinary message title and subtitle policy.
    var usesMessageTitle: Bool { self == .message || self == .placeholder }
}

/// The sound a notification plays.
package enum NotificationSound: String, Sendable, Equatable, CaseIterable {
    /// None.
    case none
    /// The system default sound.
    case standard
    /// Fabric's ring (`fabric-ring.caf`).
    case ring
}

/// How a notification interrupts (`.timeSensitive` needs an entitlement this build does not embed, PN 1.8.6).
package enum Interruption: String, Sendable, Equatable, CaseIterable {
    /// Banner and sound as allowed.
    case active
    /// Quietly to Notification Center.
    case passive
}

/// The presenter's relevance hint (PN 1.8.6).
package enum NotificationRelevanceScore: String, Sendable, Equatable, CaseIterable {
    /// A highlight: 1.0.
    case highlight
    /// A two-member room: 0.8.
    case twoMemberRoom
    /// Any other notification: 0.5.
    case other
    /// A summary: 0.3.
    case summary

    /// The `relevanceScore` value.
    package var score: Double {
        switch self {
        case .highlight: 1.0
        case .twoMemberRoom: 0.8
        case .other: 0.5
        case .summary: 0.3
        }
    }
}

/// Where a click on a notification goes; resolved to store nids only, so the `ActivationURL` the reconciler
/// builds carries no Matrix identifier (PN 1.8.7).
package struct NotificationDestination: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// What opens.
    package let target: DestinationTarget
    /// The store that posted the notification, carried when opening a message from macOS.
    package let storeTag: StoreTag?

    /// A destination from its parts.
    package init(account: AccountKey, target: DestinationTarget, storeTag: StoreTag? = nil) {
        self.account = account
        self.target = target
        self.storeTag = storeTag
    }
}

/// What a notification click opens.
package enum DestinationTarget: Sendable, Equatable {
    /// A room at its live end (summaries, invites, alerts naming a room).
    case room(RoomNid)
    /// An event, in its thread when it belongs to one.
    case event(room: RoomNid, event: EventNid, threadRoot: EventNid?)
    /// An incoming call (Answer opens it).
    case call(room: RoomNid, invite: EventNid)
    /// A call-start for Call Back.
    case callBack(room: RoomNid)
    /// The verification flow of an alert.
    case verification(AlertKeyDigest)
    /// The account (texts that name no room).
    case account
}
