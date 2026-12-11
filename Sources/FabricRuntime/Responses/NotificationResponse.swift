package import FabricCore
package import FabricNotify
package import FabricWork

/// A user response to a notification, decoded by whichever role received it (PN 1.8.7).
///
/// PN 1.8.7 lists the first six cases; `ignoreVerification` is the "Ignore" action of a verification request
/// (PN 1.8.6 table), which PN 1.8.7's effect table submits as EI's `cancelVerification` but its enum does not name.
package enum NotificationResponse: Sendable, Equatable {
    /// Default click.
    case open(NotificationDestination)
    /// Inline reply text.
    case reply(NotificationDestination, UserText)
    /// Mark as Read.
    case markRead(NotificationDestination, MarkReadScope)
    /// Accept or decline an invite.
    case invite(NotificationDestination, InviteAnswer)
    /// Answer or decline a ring.
    case call(NotificationDestination, CallAnswer)
    /// Call back from a missed call.
    case callBack(NotificationDestination)
    /// Ignore a verification request.
    case ignoreVerification(NotificationDestination)
}

/// What Mark as Read covers.
package enum MarkReadScope: Sendable, Equatable {
    /// The notified event, in its timeline.
    case event
    /// The whole room: one unthreaded receipt at its newest event (summaries, PN 1.8.7).
    case room
}

/// An invite answer.
package enum InviteAnswer: Sendable, Equatable {
    /// Join.
    case accept
    /// Leave (decline).
    case decline
}

/// A ring answer.
package enum CallAnswer: Sendable, Equatable {
    /// Answer: opens the call in the UI role, whose VoIP answers (media is UI-only).
    case answer
    /// Decline: ES's reject through DC's room send, without opening a window (V5).
    case decline
}

/// What a response does; every command is in the inbox before the OS completion handler runs (PN 1.8.7).
package enum ResponseEffect: Sendable, Equatable {
    /// Open the UI on the destination (or on its last state when the notification carried none Fabric reads).
    case activate(ActivationTarget)
    /// Submit a command to the account's inbox (the owner executes it).
    case submit(Command)
    /// Both, command first.
    case submitThenActivate(Command, ActivationTarget)
    /// Submit a Reply's send; when the inbox cannot take it, keep the reply (`keepReply`).
    case submitReply(Command, UnsentReply)
    /// A Reply that cannot be recorded: its text goes back into the conversation's message box, which says it was not
    /// sent, so nothing typed is lost.
    case keepReply(UnsentReply)
    /// Nothing (a dismissal: the reconciler learns it from the delivered list).
    case none
}

/// The text typed into a notification's Reply that was not recorded, and the conversation it answered.
package struct UnsentReply: Sendable, Equatable {
    /// The notification's conversation (and thread).
    package let destination: NotificationDestination
    /// What the person typed.
    package let text: UserText

    /// A reply of `text` to `destination`.
    package init(destination: NotificationDestination, text: UserText) {
        self.destination = destination
        self.text = text
    }

    /// Where the conversation opens.
    package var target: ActivationTarget {
        .url(ActivationURL(.notification(destination)))
    }
}

/// Where an activation opens the UI.
package enum ActivationTarget: Sendable, Equatable {
    /// This destination.
    case url(ActivationURL)
    /// The UI's last state: the notification carried no destination this build can read; the click still brings
    /// the UI forward.
    case lastState
}

/// The action identifiers Fabric's notification categories register (PN 1.8.6) and responses carry: one definition
/// for the presenter's categories and the router.
package enum NotificationAction: String, Sendable, Equatable, CaseIterable {
    /// Reply (text input).
    case reply
    /// Mark as Read.
    case markRead
    /// Accept an invite.
    case accept
    /// Decline an invite or a ring (destructive).
    case decline
    /// Answer a ring (foreground).
    case answer
    /// Call back a missed call (foreground).
    case callBack
    /// Verify (foreground).
    case verify
    /// Ignore a verification request.
    case ignore
    /// Open (foreground): alerts and health notices.
    case open
}

/// A response as the platform delivers it to either role's delegate, before decoding.
package struct DeliveredResponse: Sendable, Equatable {
    /// The notification's identifier.
    package let identifier: NotificationIdentifier
    /// Its category, as registered, or the raw text of one this build does not know.
    package let category: CategoryReading
    /// What the user did.
    package let action: ResponseAction
    /// `userInfo["x-fabric-open"]`, when present.
    package let activation: ActivationText

    /// A response from its parts.
    package init(identifier: NotificationIdentifier, category: CategoryReading, action: ResponseAction, activation: ActivationText) {
        self.identifier = identifier
        self.category = category
        self.action = action
        self.activation = activation
    }
}

/// A notification's category as read from the response.
package enum CategoryReading: Sendable, Equatable {
    /// A category this build registers.
    case known(NotificationCategory)
    /// Another category identifier (a newer build's).
    case unknown(String)
}

/// What the user did with a notification.
package enum ResponseAction: Sendable, Equatable {
    /// The default click (`UNNotificationDefaultActionIdentifier`).
    case defaultClick
    /// The notification was dismissed (`UNNotificationDismissActionIdentifier`).
    case dismissed
    /// The Reply action with its text (`UNTextInputNotificationResponse`).
    case reply(UserText)
    /// Another registered action.
    case action(NotificationAction)
    /// An action identifier this build does not know.
    case unknown(String)
}

/// The `x-fabric-open` text of a response.
package enum ActivationText: Sendable, Equatable {
    /// The notification carried this text.
    case present(String)
    /// It carried none.
    case absent
}

extension NotificationResponse {
    /// Decodes a delivered response: the destination from its activation URL, the response from its category and
    /// action. A dismissal decodes to nothing; a response whose destination does not decode, or whose action this
    /// build does not know, opens the UI on its last state, so no click is ever lost.
    package static func decode(_ delivered: DeliveredResponse) -> ResponseDecoding {
        if case .dismissed = delivered.action {
            return .dismissed
        }
        guard case .present(let text) = delivered.activation, let url = try? ActivationURL(parsing: text) else {
            return .lastState
        }
        let destination: NotificationDestination
        switch url.destination {
        case .notification(let named), .callAction(let named, _): destination = named
        case .invitation(let account, let room): destination = NotificationDestination(account: account, target: .room(room))
        case .healthFix: return .healthFix(url)
        case .agentAccess: return .agentAccess(url)
        }
        let category: NotificationCategory? =
            switch delivered.category {
            case .known(let value): value
            case .unknown: nil
            }
        switch delivered.action {
        case .dismissed:
            return .dismissed
        case .defaultClick, .action(.open), .action(.verify), .action(.reply):
            return .response(.open(destination))
        case .reply(let text):
            // A reply with nothing in it is no message: it opens the conversation instead of sending an empty one.
            guard !ReplyContent.isBlank(text) else {
                return .response(.open(destination))
            }
            return .response(.reply(destination, text))
        case .action(.markRead):
            return .response(.markRead(destination, category == .summary ? .room : .event))
        case .action(.accept):
            return .response(category == .invite ? .invite(destination, .accept) : .open(destination))
        case .action(.decline):
            switch category {
            case .invite: return .response(.invite(destination, .decline))
            case .ring, .callWaiting: return .response(.call(destination, .decline))
            default: return .response(.open(destination))
            }
        case .action(.answer):
            return .response(.call(destination, .answer))
        case .action(.callBack):
            return .response(.callBack(destination))
        case .action(.ignore):
            return .response(.ignoreVerification(destination))
        case .unknown:
            return .response(.open(destination))
        }
    }
}

/// What a delivered response decodes to.
package enum ResponseDecoding: Sendable, Equatable {
    /// A response to act on.
    case response(NotificationResponse)
    /// A health notice's click: open its fix.
    case healthFix(ActivationURL)
    /// An agent-access notice's click (agent access 4.4 step 4, 4.7; CR-W14-29): open the sheet it names, which the
    /// app shows only when the URL's token verifies.
    case agentAccess(ActivationURL)
    /// The notification was dismissed: nothing to do.
    case dismissed
    /// No destination this build reads: open the UI on its last state.
    case lastState
}
