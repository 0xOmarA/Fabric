package import FabricRuntime

/// The words of Fabric's notification categories (PN 1.8.6): the action titles, the reply field's button and
/// placeholder, and the hidden-previews placeholders.
///
/// The composition root passes the localised words; `base` holds the base-language words, the fallback compiled into
/// the binary, so a category is never registered without titles. The words carry no user content.
package struct CategoryVocabulary: Sendable, Equatable {
    package let actions: ActionTitles
    /// The reply field's send button.
    package let send: String
    package let replyPlaceholder: String
    /// The hidden-previews placeholders.
    package let placeholders: PlaceholderTitles

    /// The base-language words.
    package static let base = CategoryVocabulary(
        actions: ActionTitles(
            reply: "Reply", markRead: "Mark as Read", accept: "Accept", decline: "Decline", answer: "Answer", callBack: "Call Back",
            verify: "Verify", ignore: "Ignore", open: "Open"),
        send: "Send", replyPlaceholder: "Message",
        placeholders: PlaceholderTitles(
            message: "Message", invitation: "Invitation", call: "Call", missedCall: "Missed call", messages: "Messages",
            verificationRequest: "Verification request", messageNotSent: "Message not sent", newActivity: "New activity"))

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
    package let reply: String
    package let markRead: String
    package let accept: String
    package let decline: String
    package let answer: String
    package let callBack: String
    package let verify: String
    package let ignore: String
    package let open: String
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
}
