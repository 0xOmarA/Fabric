internal import FabricStrings
internal import FabricPresentation
package import FabricNotify
package import FabricRuntime

/// The sentences of Settings → Notifications (ES 1.8.11, PN 1.10, 1.12), each chosen by an exhaustive switch.
///
/// ```swift
/// Text(NotificationCopy.state(snapshot.effective))
/// ```
nonisolated package enum NotificationCopy {
    /// A first read or retry is in progress.
    package static let reading = "Reading the notification settings…"
    /// The store could not provide the account's notification facts.
    package static let unreadable = "Fabric couldn't read this account's notification settings."
    /// A preference is being written; its previous value remains visible.
    package static let saving = "Saving this setting…"

    /// Title of the pane.
    package static let title = "Notifications"
    /// The app-wide section.
    package static let onThisMacSection = "On this Mac"
    /// The section of how the chosen account notifies.
    package static let howToNotify = "How to notify you"
    /// The section of the push-rule rows.
    package static let whatToNotify = "What to notify you about"
    /// Label of the switch for this Mac.
    package static let onThisMac = "Notifications on this Mac"
    /// Label of the background switch.
    package static let background = "Receive messages while Fabric is closed"
    /// Explanation of the background switch.
    package static let backgroundExplanation = "Fabric keeps a small helper running so messages reach you after you quit."
    /// Said under the background switch when its setting could not be read: the switch shows the default.
    package static let backgroundUnread = "Fabric couldn't read this setting on this Mac, so the switch shows the default."
    /// Label of the preview choice.
    package static let privacy = "Notification previews"
    /// Label of the group conversations choice.
    package static let groupRooms = "Messages in group conversations"
    /// Label of the direct messages switch.
    package static let directChats = "Direct messages"
    /// Label of the calls switch.
    package static let calls = "Calls"
    /// Label of the invites switch.
    package static let invites = "Invitations"
    /// Label of the keywords section.
    package static let keywords = "Keywords"
    /// The keywords section's description.
    package static let keywordsDescription = "Messages with these words notify you like a mention."
    /// The keywords field's help.
    package static let keywordsHelp = "Separate keywords with commas."
    /// The button that undoes another client's "everything off".
    package static let turnEverythingBackOn = "Turn Notifications Back On"
    /// The text of another client's "everything off".
    package static let everythingOff = "Notifications are switched off for this account on every device, possibly by another app."
    /// The button that opens Login Items.
    package static let openLoginItems = "Open Login Items"
    /// Title of the exceptions section.
    package static let rooms = "Conversations with their own setting"
    /// The exceptions card's empty line.
    package static let noRooms = "No conversation has its own setting."
    /// An exception row's remove button.
    package static func useAccountDefault(for room: String) -> String { "Use Account Default for \(room)" }
    /// Label of the status line.
    package static let helper = "Background helper"
    /// The sounds and banners line.
    package static let soundsAndBanners = "Sounds and banners follow System Settings › Notifications › Fabric."
    /// Its button.
    package static let openNotificationSettings = "Open Notification Settings…"
    /// The guest line of the pane.
    package static let guestLine = "With a full account you can also choose keywords and which messages notify you."

    /// The help line of a preview choice.
    package static func privacyHelp(_ privacy: NotificationPrivacy) -> String? {
        switch privacy {
        case .full: L10n.notificationFullExample()
        case .senderOnly: L10n.notificationSenderExample()
        case .hidden: L10n.notificationHiddenExample()
        }
    }

    /// What the account's notifications are like, in words.
    package static func state(_ state: EffectiveNotificationState) -> String {
        switch state {
        case .on: "Notifications arrive while Fabric is open and while it's closed."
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
        case .hidden: "No details"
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

    /// What the window says when a conversation's notification change from the bell, the Conversation menu or a row's
    /// menu was not made: the server's refusal or a failed request in the server's words, a write the Mac could not
    /// make as the other presses say it (V2N-24, C-391: a server's 403 read "Fabric could not save this on your Mac.").
    package static func conversationChangeFailed(_ failure: NotificationSettingsFailure, storage: String) -> String {
        switch failure {
        case .connection(let notice): "The notifications of this conversation were not changed. \(AuthCopy.connection(notice))"
        case .storage: storage
        case .registration: "The notifications of this conversation were not changed."
        }
    }
}
