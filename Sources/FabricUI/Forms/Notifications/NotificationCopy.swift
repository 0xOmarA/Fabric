internal import FabricPresentation
package import FabricNotify
package import FabricRuntime

/// The sentences of Settings → Notifications (ES 1.8.11, PN 1.10, 1.12), each chosen by an exhaustive switch.
///
/// ```swift
/// Text(NotificationCopy.state(snapshot.effective))
/// ```
nonisolated package enum NotificationCopy {
    /// Title of the pane.
    package static let title = "Notifications"
    /// Label of the switch for this Mac.
    package static let onThisMac = "Notifications on this Mac"
    /// Label of the background switch.
    package static let background = "Deliver notifications while Fabric is closed"
    /// Explanation of the background switch.
    package static let backgroundExplanation = "Fabric keeps a small helper running in the background so new messages can notify you after you quit the app. You can switch it off; Fabric then never runs in the background."
    /// Label of the privacy picker.
    package static let privacy = "Notification content"
    /// Label of the group rooms picker.
    package static let groupRooms = "Group rooms notify for"
    /// Label of the direct chats switch.
    package static let directChats = "Direct chats"
    /// Label of the calls switch.
    package static let calls = "Calls"
    /// Label of the invites switch.
    package static let invites = "Invitations"
    /// Label of the keywords section.
    package static let keywords = "Keywords"
    /// Label of the new keyword field.
    package static let newKeyword = "Add a keyword"
    /// The add button.
    package static let add = "Add"
    /// The remove button of one keyword.
    package static let remove = "Remove"
    /// The button that undoes another client's "everything off".
    package static let turnEverythingBackOn = "Turn Notifications Back On"
    /// The text of another client's "everything off".
    package static let everythingOff = "Notifications are switched off for your whole account, possibly from another app."
    /// The button that opens Login Items.
    package static let openLoginItems = "Open Login Items"
    /// Title of the rooms section.
    package static let rooms = "Rooms with their own setting"
    /// Label of the status line.
    package static let helper = "Background helper"

    /// What the account's notifications are like, in words.
    package static func state(_ state: EffectiveNotificationState) -> String {
        switch state {
        case .on: "Notifications arrive while Fabric is open and while it is closed."
        case .onlyWhileOpen(let problem): "Notifications arrive only while Fabric is open. " + BannerCopy.delivery(problem)
        case .off(.masterRule): "Notifications are switched off for your account."
        case .off(.deviceDeliveryOff): "Notifications are switched off on this Mac."
        case .off(.backgroundDeliveryOff): "Notifications arrive only while Fabric is open, because background delivery is off."
        case .degraded(let problem): "Notifications may not arrive. " + BannerCopy.delivery(problem)
        }
    }

    /// The status line of the background helper.
    package static func agent(_ line: AgentStatusLine) -> String {
        switch line {
        case .running: "Running."
        case .waitingForHelper: "Waiting for the helper to start…"
        case .unavailable(let problem): BannerCopy.delivery(problem)
        case .off: "Off."
        }
    }

    /// The label of a privacy level.
    package static func privacy(_ privacy: NotificationPrivacy) -> String {
        switch privacy {
        case .full: "Sender and message"
        case .senderOnly: "Sender only"
        case .hidden: "Nothing"
        }
    }

    /// The label of a room's setting.
    package static func roomSetting(_ setting: RoomNotificationSetting) -> String {
        switch setting {
        case .allMessages: "Every message"
        case .mentionsAndKeywords: "Mentions and keywords only"
        case .mute: "Nothing"
        case .defaultSetting: "Account default"
        }
    }

    /// The label of a group rooms setting.
    package static func groupRooms(_ setting: GroupRoomsSetting) -> String {
        switch setting {
        case .everyMessage: "Every message"
        case .mentionsAndKeywordsOnly: "Mentions and keywords only"
        }
    }

    /// What a failed or slow change says.
    package static func notice(_ notice: NotificationSettingsNotice) -> String {
        switch notice {
        case .timedOut: "That is taking longer than expected. It may still be applied; look again in a moment."
        case .failed(_, .connection(let notice)): AuthCopy.connection(notice)
        case .failed(_, .storage): "Fabric could not save that setting."
        case .failed(.backgroundDelivery, .registration): "macOS did not let Fabric change its background item. Check Login Items in System Settings."
        case .failed(_, .registration): "Fabric could not change that setting."
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        }
    }
}
