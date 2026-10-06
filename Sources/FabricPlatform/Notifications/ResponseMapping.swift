internal import FabricCore
internal import FabricNotify
package import FabricRuntime
package import UserNotifications

/// The fields of a `UNNotificationResponse` that a response decodes from (PN 1.8.7), read once from the response so
/// the decoding is a pure function of values.
///
/// ```swift
/// let fields = ResponseFields(response)
/// if case .fabric(let delivered) = ResponseMapping.read(fields) { await router.handle(delivered) }
/// ```
package struct ResponseFields: Sendable, Equatable {
    /// The notification's request identifier.
    package let identifier: String
    /// Its category identifier.
    package let category: String
    /// The response's action identifier.
    package let action: String
    /// The text the user typed, for a text-input response.
    package let reply: ReplyField
    /// `userInfo["x-fabric-open"]`, when it is a string.
    package let activation: ActivationText

    /// Fields from their parts.
    package init(identifier: String, category: String, action: String, reply: ReplyField, activation: ActivationText) {
        self.identifier = identifier
        self.category = category
        self.action = action
        self.reply = reply
        self.activation = activation
    }

    /// The fields of `response`.
    package init(_ response: UNNotificationResponse) {
        let request = response.notification.request
        identifier = request.identifier
        category = request.content.categoryIdentifier
        action = response.actionIdentifier
        if let text = response as? UNTextInputNotificationResponse {
            reply = .typed(text.userText)
        } else {
            reply = .none
        }
        if let url = request.content.userInfo[NotificationContentMapping.activationKey] as? String {
            activation = .present(url)
        } else {
            activation = .absent
        }
    }
}

/// Whether a response carries typed text.
package enum ReplyField: Sendable, Equatable {
    /// A text-input response with this text.
    case typed(String)
    /// A click, a button or a dismissal.
    case none
}

/// Reads a response's fields as the runtime's `DeliveredResponse` (PN 1.8.7).
package enum ResponseMapping {
    /// The delivered response, or `foreign` for a notification that is not Fabric's. Typed text decodes as a reply
    /// whatever the action identifier (only Reply has a text field); the default and dismiss identifiers decode as
    /// the click and the dismissal; another identifier is a registered action or, from a newer build, an unknown one,
    /// which the router opens rather than drops.
    package static func read(_ fields: ResponseFields) -> ResponseReading {
        guard let identifier = try? NotificationIdentifier(fields.identifier) else {
            return .foreign
        }
        let category: CategoryReading =
            if let known = NotificationCategory(rawValue: fields.category) { .known(known) } else { .unknown(fields.category) }
        return .fabric(DeliveredResponse(identifier: identifier, category: category, action: action(of: fields), activation: fields.activation))
    }

    /// The action of the fields.
    private static func action(of fields: ResponseFields) -> ResponseAction {
        if case .typed(let text) = fields.reply {
            return .reply(UserText(text))
        }
        switch fields.action {
        case UNNotificationDefaultActionIdentifier: return .defaultClick
        case UNNotificationDismissActionIdentifier: return .dismissed
        default:
            guard let action = NotificationAction(rawValue: fields.action) else {
                return .unknown(fields.action)
            }
            return .action(action)
        }
    }
}

/// A response as the platform reads it.
package enum ResponseReading: Sendable, Equatable {
    /// A response to one of Fabric's notifications.
    case fabric(DeliveredResponse)
    /// The notification is not of Fabric's identifier format.
    case foreign
}
