package import FabricNotify
package import FabricRuntime
package import UserNotifications

/// Fabric's notification categories and their actions (PN 1.8.6, DESIGN 3.27.2): one table for both roles, which
/// register the same set at start because `setNotificationCategories` is per bundle, so the set is identical whichever
/// role registered last. The action identifiers are the runtime's `NotificationAction` values, the same definition the
/// response router decodes. The table follows the HIG: a notification's default click opens its destination, so no
/// category adds an Open button.
///
/// | Category | Actions | Placeholder when previews are hidden |
/// |---|---|---|
/// | `message` | Reply (text input), Mark as Read | "Message" |
/// | `placeholder` | Mark as Read | "Message" |
/// | `invite` | Accept (foreground), Decline (destructive) | "Invitation" |
/// | `ring` | Answer (foreground), Decline (destructive) | "Call" |
/// | `callWaiting` | Answer (foreground), Decline | "Call" |
/// | `missedCall` | Call Back (foreground) | "Missed call" |
/// | `summary` | Mark as Read | "Messages" |
/// | `verificationRequest` | Verify (foreground), Ignore | "Verification request" |
/// | `verificationRequestUnsupported` | Ignore | "Verification request" |
/// | `responseNotSent` | none | "Message not sent" |
/// | `quarantinedActivity` | none | "New activity" |
/// | `health` | none | none |
/// | `unsupportedCall` | none | "Call" |
/// | `fab1.a.request`, `fab1.a.step`, `fab1.a.attention` | none | none (they carry no message content) |
/// | `fab1.a.sent` | none | "New activity" |
///
/// Every action sends, answers, joins or changes something another person or the account's state sees (a reply, a read
/// receipt, a join or a decline, an answered call, a cancelled verification), so every one requires an unlocked Mac
/// (`authenticationRequired`): nobody at a locked Mac acts for the account from the lock screen. Only dismissing a
/// notification needs no unlock. What the lock screen shows of a notification's text follows the system's own setting.
///
/// The four `fab1.a.` categories are agent access's notices (agent access 2.7, PN 1.7.10; CR-W14-29): none has an
/// action, so nothing an agent asked for can be allowed from a banner.
///
/// ```swift
/// center.setNotificationCategories(NotificationCategoryTable.categories(vocabulary: .base))
/// ```
package enum NotificationCategoryTable {
    /// The actions of `category`, in display order.
    package static func actions(of category: NotificationCategory) -> [CategoryAction] {
        switch category {
        case .message: [.textInput(.reply), .button(.markRead, .plain)]
        case .placeholder, .summary: [.button(.markRead, .plain)]
        case .invite: [.button(.accept, .foreground), .button(.decline, .destructive)]
        case .ring: [.button(.answer, .foreground), .button(.decline, .destructive)]
        case .callWaiting: [.button(.answer, .foreground), .button(.decline, .plain)]
        case .missedCall: [.button(.callBack, .foreground)]
        case .verificationRequest: [.button(.verify, .foreground), .button(.ignore, .plain)]
        case .verificationRequestUnsupported: [.button(.ignore, .plain)]
        case .responseNotSent, .quarantinedActivity, .health, .unsupportedCall, .agentRequest, .agentStep, .agentAttention, .agentSent: []
        }
    }

    /// What `category` shows instead of the body when the user hides previews; health notices carry no private
    /// content and show theirs.
    package static func placeholder(of category: NotificationCategory) -> PreviewPlaceholder {
        switch category {
        case .message, .placeholder: .shown(.message)
        case .invite: .shown(.invitation)
        case .ring, .callWaiting, .unsupportedCall: .shown(.call)
        case .missedCall: .shown(.missedCall)
        case .summary: .shown(.messages)
        case .verificationRequest, .verificationRequestUnsupported: .shown(.verificationRequest)
        case .responseNotSent: .shown(.messageNotSent)
        case .quarantinedActivity: .shown(.newActivity)
        case .health, .agentRequest, .agentStep, .agentAttention: .none
        case .agentSent: .shown(.newActivity)
        }
    }

    /// Every category, as UserNotifications takes them, titled with `vocabulary`.
    package static func categories(vocabulary: CategoryVocabulary) -> Set<UNNotificationCategory> {
        Set(NotificationCategory.allCases.map { category(of: $0, vocabulary: vocabulary) })
    }

    /// One category.
    static func category(of category: NotificationCategory, vocabulary: CategoryVocabulary) -> UNNotificationCategory {
        let actions = actions(of: category).map { action(of: $0, vocabulary: vocabulary) }
        switch placeholder(of: category) {
        case .shown(let text):
            return UNNotificationCategory(
                identifier: category.rawValue, actions: actions, intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: vocabulary.placeholder(text), options: [])
        case .none:
            return UNNotificationCategory(identifier: category.rawValue, actions: actions, intentIdentifiers: [], options: [])
        }
    }

    /// One action.
    static func action(of action: CategoryAction, vocabulary: CategoryVocabulary) -> UNNotificationAction {
        switch action {
        case .textInput(let identifier):
            UNTextInputNotificationAction(
                identifier: identifier.rawValue, title: vocabulary.title(identifier), options: ActionPresentation.unlocked,
                textInputButtonTitle: vocabulary.send, textInputPlaceholder: vocabulary.replyPlaceholder)
        case .button(let identifier, let presentation):
            UNNotificationAction(identifier: identifier.rawValue, title: vocabulary.title(identifier), options: presentation.options)
        }
    }
}

/// One action of a category.
package enum CategoryAction: Sendable, Equatable {
    /// A button.
    case button(NotificationAction, ActionPresentation)
    /// A text field with a send button (Reply).
    case textInput(NotificationAction)
}

/// How a button behaves.
package enum ActionPresentation: Sendable, Equatable {
    /// Handled in the background, without opening Fabric.
    case plain
    /// Opens Fabric.
    case foreground
    /// Shown as destructive, handled in the background.
    case destructive

    /// What every action asks of the Mac: an unlocked one, since every action acts for the account.
    static let unlocked: UNNotificationActionOptions = [.authenticationRequired]

    /// The UserNotifications options, each requiring an unlocked Mac.
    var options: UNNotificationActionOptions {
        switch self {
        case .plain: Self.unlocked
        case .foreground: Self.unlocked.union([.foreground])
        case .destructive: Self.unlocked.union([.destructive])
        }
    }
}

/// Whether a category has a hidden-previews placeholder.
package enum PreviewPlaceholder: Sendable, Equatable {
    /// This text replaces the body.
    case shown(PlaceholderText)
    /// The category shows its own body.
    case none
}

/// The hidden-previews placeholders.
package enum PlaceholderText: Sendable, Equatable, CaseIterable {
    /// "Message".
    case message
    /// "Invitation".
    case invitation
    /// "Call".
    case call
    /// "Missed call".
    case missedCall
    /// "Messages".
    case messages
    /// "Verification request".
    case verificationRequest
    /// "Message not sent".
    case messageNotSent
    /// "New activity".
    case newActivity
}
