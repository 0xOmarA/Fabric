package import FabricMedia
internal import Foundation

/// The sentences of the app role's own surfaces (window states, the migration banner, the Export Logs sheet's chrome).
///
/// Like the copies of FabricUI's forms they are base-language text in one place; they carry no user content, so no
/// placeholder can disagree with a translation.
nonisolated package enum AppCopy {
    /// The window title.
    package static let windowTitle = "Fabric"
    /// The pane while the shown account has no room selected.
    package static let noRoomSelected = "Select a room to read its messages."
    /// The pane while the account's store cannot be read (C81).
    package static let storeUnavailable = "Fabric can't read this account's messages right now. Your data is unchanged; check Settings › Storage."
    /// The pane while the process could not be composed.
    package static let startupFailed = "Fabric couldn't open its data. Your data is unchanged. Export Logs from the Help menu to report this."
    /// The sidebar while the room list loads.
    package static let loadingRooms = "Loading rooms…"
    /// The banner of a running data migration.
    package static let migrationRunning = "Updating your messages for this version of Fabric. You can keep using Fabric meanwhile."
    /// The title of the button that leaves a form for the one before it.
    package static let back = "Back"
    /// The title of the Export Logs sheet's close button.
    package static let done = "Done"
    /// The title of the Settings window.
    package static let settingsTitle = "Settings"
    /// A Settings pane this window does not offer yet.
    package static let paneUnavailable = "These settings are not available in this version yet."
    /// The title of the button that closes a message.
    package static let ok = "OK"
    /// The title of a button that cancels a question.
    package static let cancel = "Cancel"
    /// The title of the reaction menu.
    package static let react = "React"
    /// The question of File › New Message.
    package static let newMessageQuestion = "New Message"
    /// What File › New Message asks for.
    package static let newMessageDetail = "Enter the Matrix ID of the person to write to, such as @alex:example.org."
    /// What File › New Message says when the text is not a Matrix ID.
    package static let newMessageInvalid = "That is not a Matrix ID. Enter one such as @alex:example.org."
    /// The placeholder of the person field.
    package static let newMessagePlaceholder = "@name:server"
    /// The confirming button of File › New Message.
    package static let newMessageConfirm = "Start Chat"
    /// The question of Room › Leave.
    package static let leaveQuestion = "Leave this room?"
    /// What Room › Leave does.
    package static let leaveDetail = "You will stop receiving its messages. You can join again if the room allows it."
    /// The confirming button of Room › Leave.
    package static let leaveConfirm = "Leave"
    /// The placeholder of the search field of Edit › Search All Rooms.
    package static let searchPlaceholder = "Search all rooms"
    /// The inspector while it shows nothing.
    package static let inspectorEmpty = "Choose Members, Threads or Room Info from the View and Room menus."
    /// The thread list while the room has no thread.
    package static let noThreads = "This room has no threads."
    /// The room information while the room's settings cannot be read.
    package static let roomInfoUnavailable = "Fabric can't read this room's settings right now."
    /// The title of the Help window.
    package static let helpTitle = "Fabric Help"
    /// The first line of the Help window.
    package static let helpIntroduction = "Every command of Fabric is in its menus. These are their keyboard shortcuts:"
    /// The accessibility label of the thread list.
    package static let threadsLabel = "Threads"
    /// A thread whose root cannot be shown.
    package static let threadRootHidden = "Message not shown"

    /// The question of a row's Delete.
    package static let deleteQuestion = "Delete this message?"
    /// What a row's Delete does.
    package static let deleteDetail = "It is removed for everyone in the room. This can't be undone."
    /// The confirming button of a row's Delete.
    package static let deleteConfirm = "Delete"
    /// A row's View Source when the store no longer holds the event.
    package static let sourceUnavailable = "Fabric no longer keeps this event's source."
    /// A room link names an address the server does not know.
    package static let aliasUnknown = "Fabric couldn't find this room. Check the address, or try again when you're online."
    /// The question of a link to a room the account has not joined.
    package static let joinQuestion = "Join this room?"
    /// What joining a linked room does.
    package static let joinDetail = "You'll see its messages, and its members see that you joined."
    /// The confirming button of joining a linked room.
    package static let joinConfirm = "Join"
    /// The profile's button that writes to the user.
    package static let profileMessage = "Send Message"
    /// The profile's button that verifies the user.
    package static let profileVerify = "Verify"
    /// The label of the profile in the inspector.
    package static let profileLabel = "Profile"
    /// The profile's button that reports the user.
    package static let reportUser = "Report User…"
    /// Room Info's button that opens the invite form.
    package static let invitePeople = "Invite People…"
    /// Room Info's button that opens the room's gallery.
    package static let mediaAndFiles = "Media and Files"
    /// Room Info's button that opens the report form.
    package static let reportRoom = "Report Room…"
    /// Room Info's button that opens the space explorer.
    package static let exploreSpace = "Explore Space"

    /// A file whose send could not be recorded.
    package static let fileNotRecorded = "Fabric couldn't save this file's message. Your file is unchanged; try again."

    /// Why a file could not be sent.
    package static func fileNotSent(_ failure: MediaPreparationFailure) -> String {
        switch failure {
        case .unreadable: "Fabric couldn't read this file."
        case .tooLarge(let limit): "This file is larger than your server accepts (\(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)))."
        case .storage: "Fabric couldn't prepare this file because there isn't enough space."
        case .cipher: "Fabric couldn't encrypt this file."
        }
    }

    /// The title of the View Source window of `event`.
    package static func sourceTitle(_ event: String) -> String {
        "Source of \(event)"
    }

    /// A thread's reply count.
    package static func threadReplies(_ count: Int64) -> String {
        count == 1 ? "1 reply" : "\(count) replies"
    }

    /// A thread's reply count when the server reported more replies than are known.
    package static func threadRepliesAtLeast(_ count: Int64) -> String {
        "\(count)+ replies"
    }
}
