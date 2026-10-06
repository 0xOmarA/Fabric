package import FabricRuntime

/// The words of Fabric's notification categories (PN 1.8.6): the action titles, the reply field's button and
/// placeholder, and the hidden-previews placeholders.
///
/// The composition root passes the localised words; `base` holds the base-language words, the fallback compiled into
/// the binary, so a category is never registered without titles. The words carry no user content.
///
/// ```swift
/// await presenter.registerCategories(vocabulary: .base)
/// ```
package struct CategoryVocabulary: Sendable, Equatable {
    /// Titles of the action buttons.
    package let actions: ActionTitles
    /// The reply field's send button.
    package let send: String
    /// The reply field's placeholder.
    package let replyPlaceholder: String
    /// The hidden-previews placeholders.
    package let placeholders: PlaceholderTitles

    /// A vocabulary from its parts.
    package init(actions: ActionTitles, send: String, replyPlaceholder: String, placeholders: PlaceholderTitles) {
        self.actions = actions
        self.send = send
        self.replyPlaceholder = replyPlaceholder
        self.placeholders = placeholders
    }

    /// The base-language words.
    package static let base = CategoryVocabulary(
        actions: ActionTitles(
            reply: "Reply", markRead: "Mark as Read", accept: "Accept", decline: "Decline", answer: "Answer", callBack: "Call Back",
            verify: "Verify", ignore: "Ignore", open: "Open"),
        send: "Send", replyPlaceholder: "Message",
        placeholders: PlaceholderTitles(
            message: "Message", invitation: "Invitation", call: "Call", missedCall: "Missed call", messages: "Messages",
            verificationRequest: "Verification request", messageNotSent: "Message not sent", newActivity: "New activity"))

    /// The title of `action`.
    package func title(_ action: NotificationAction) -> String {
        switch action {
        case .reply: actions.reply
        case .markRead: actions.markRead
        case .accept: actions.accept
        case .decline: actions.decline
        case .answer: actions.answer
        case .callBack: actions.callBack
        case .verify: actions.verify
        case .ignore: actions.ignore
        case .open: actions.open
        }
    }

    /// The text of `placeholder`.
    package func placeholder(_ placeholder: PlaceholderText) -> String {
        switch placeholder {
        case .message: placeholders.message
        case .invitation: placeholders.invitation
        case .call: placeholders.call
        case .missedCall: placeholders.missedCall
        case .messages: placeholders.messages
        case .verificationRequest: placeholders.verificationRequest
        case .messageNotSent: placeholders.messageNotSent
        case .newActivity: placeholders.newActivity
        }
    }
}

/// The title of every action button.
package struct ActionTitles: Sendable, Equatable {
    /// Reply.
    package let reply: String
    /// Mark as Read.
    package let markRead: String
    /// Accept.
    package let accept: String
    /// Decline.
    package let decline: String
    /// Answer.
    package let answer: String
    /// Call Back.
    package let callBack: String
    /// Verify.
    package let verify: String
    /// Ignore.
    package let ignore: String
    /// Open.
    package let open: String

    /// Titles from their parts.
    package init(
        reply: String, markRead: String, accept: String, decline: String, answer: String, callBack: String, verify: String, ignore: String, open: String
    ) {
        self.reply = reply
        self.markRead = markRead
        self.accept = accept
        self.decline = decline
        self.answer = answer
        self.callBack = callBack
        self.verify = verify
        self.ignore = ignore
        self.open = open
    }
}

/// The text of every hidden-previews placeholder.
package struct PlaceholderTitles: Sendable, Equatable {
    /// "Message".
    package let message: String
    /// "Invitation".
    package let invitation: String
    /// "Call".
    package let call: String
    /// "Missed call".
    package let missedCall: String
    /// "Messages".
    package let messages: String
    /// "Verification request".
    package let verificationRequest: String
    /// "Message not sent".
    package let messageNotSent: String
    /// "New activity".
    package let newActivity: String

    /// Placeholders from their parts.
    package init(
        message: String, invitation: String, call: String, missedCall: String, messages: String, verificationRequest: String,
        messageNotSent: String, newActivity: String
    ) {
        self.message = message
        self.invitation = invitation
        self.call = call
        self.missedCall = missedCall
        self.messages = messages
        self.verificationRequest = verificationRequest
        self.messageNotSent = messageNotSent
        self.newActivity = newActivity
    }
}
