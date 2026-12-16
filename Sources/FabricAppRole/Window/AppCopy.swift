package import FabricCallMedia
package import FabricCore
package import FabricMedia
package import FabricPresentation
package import FabricSync
package import FabricVoIP
internal import Foundation
internal import FabricStrings
internal import FabricUI

/// The sentences of the app role's own surfaces (window states, the migration banner, the Export Logs sheet's chrome).
///
/// Like the copies of FabricUI's forms they are base-language text in one place; they carry no user content, so no
/// placeholder can disagree with a translation.
nonisolated package enum AppCopy {
    /// The window title.
    package static let windowTitle = "Fabric"
    /// The question Quit asks, attached on top of a sheet that holds work, before AppKit may terminate
    /// (`FabricApplication`, DESIGN.md 3.30.4).
    package static let quitWithSheetTitle = "Quit Fabric?"
    /// The button of that question that quits.
    package static let quitWithSheetQuit = "Quit"
    /// What quitting while an act the person confirmed is still being saved risks (`QuitPreparing.confirmedActsBeingSaved`).
    package static let quitLosesConfirmedAct =
        "Something you just confirmed is still being saved on this Mac. If you quit now, it may be lost and not sent. To keep it, cancel and quit again in a moment."
    /// The button of that question that quits all the same.
    package static let quitAnyway = "Quit Anyway"

    /// What that question says about New Room's sheet.
    package static let quitLosesNewRoom = "The room you were setting up has not been created. If you quit, it is lost."
    /// What that question says about Invite People's sheet.
    package static let quitLosesInvitations = "The people you chose have not been invited yet. If you quit, no invitation is sent."
    /// What that question says about a report's sheet.
    package static let quitLosesReport = "Your report has not been sent. If you quit, it is lost."
    /// What that question says about a sheet waiting for the person's password.
    package static let quitCancelsAuthentication = "The action waiting for your password has not been carried out. If you quit, it is cancelled."

    /// What that question says about the open sheet, by its title when it has one.
    package static func quitWithSheet(named title: String) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return "A sheet is still open in Fabric. If you quit, what you entered there is lost."
        }
        return "\u{201C}\(name)\u{201D} is still open. If you quit, what you entered there is lost."
    }
    /// The conversation card while the shown account has no conversation selected (DESIGN.md 3.3.5).
    package static let noRoomSelected = "No Conversation Selected"
    /// The pane while the account's store cannot be read (C81).
    package static let storeUnavailable = "Fabric can't read this account's messages right now. Your data is unchanged; check Settings › Storage."
    /// A notification, link or menu named an account that is no longer signed in on this Mac (3.19).
    package static let accountNotSignedIn = "That account is no longer signed in on this Mac, so Fabric can't open it."
    /// A notification, link or menu named an account while the list of accounts on this Mac could not be read.
    package static let accountsUnreadable =
        "Fabric can't read the list of accounts on this Mac right now, so it can't open that account. No account was signed out."
    /// The window in place of an account while the list of accounts on this Mac cannot be read (at launch, after a
    /// sign-in, or when the shown account left): no account is taken for signed out and no sign-in is offered.
    package static let accountsListUnreadable =
        "Fabric can't read the list of accounts on this Mac right now. No account was signed out; your accounts show again once Fabric can read the list."
    /// The Dock menu's first line while the list of accounts on this Mac cannot be read: the accounts it lists are the
    /// ones read last.
    package static let dockAccountsUnreadable = "Can't read the list of accounts right now"
    /// The store page's button, which opens Settings › Storage.
    package static let openStorageSettings = "Open Storage Settings…"
    /// The store page of a copy of Fabric older than the Mac's data (`NewerStoreCheck`): a newer copy already changed the
    /// account's data, so this one changes nothing and asks to be quit.
    package static let olderVersion = "This is an older version of Fabric. Your account was opened by a newer one. Open the newer Fabric."
    /// The older-version page's one button, which quits Fabric.
    package static let quit = "Quit"
    /// The pane while the process could not be composed.
    package static let startupFailed = "Fabric couldn't open its data. Your data is unchanged. Export Logs from the Help menu to report this."
    /// The sidebar while the room list loads.
    package static let loadingRooms = "Loading rooms…"
    /// The banner of a running data migration.
    package static let migrationRunning = "Updating your messages for this version of Fabric. You can keep using Fabric meanwhile."
    /// The title of the Export Logs sheet's close button.
    package static let done = "Done"
    /// The title of the Settings window.
    package static let settingsTitle = "Settings"
    /// The title of the button that closes a message.
    package static let ok = "OK"
    /// The title of a button that cancels a question.
    package static let cancel = "Cancel"
    /// The title of the reaction menu.
    package static let react = "React"
    /// The question of Room › Leave, for a conversation whose name is not known.
    package static let leaveQuestion = "Leave this room?"
    /// The question of Room › Leave, naming the conversation it leaves, so a sheet still showing after the window moved
    /// to another conversation says which one it acts on.
    package static func leaveQuestion(named name: String) -> String {
        "Leave “\(name)”?"
    }
    /// What Room › Leave does.
    package static let leaveDetail = "You will stop receiving its messages. You can join again if the room allows it."
    /// The confirming button of Room › Leave.
    package static let leaveConfirm = "Leave"
    /// What the server's refusal of a leave or a declined invite (`server_notices.md`) says, in a sheet on the window
    /// until W14.10's Can't Leave and Can't Decline alerts (DESIGN 3.30) take over: the server notices room explains
    /// itself; any other refusal says what the room forms say of it.
    package static func departureRefused(_ refusal: DepartureRefusal, of departure: Departure) -> String {
        let opening =
            switch departure {
            case .leave: "You can't leave this room."
            case .decline: "You can't decline this invitation."
            }
        let reason =
            switch refusal {
            case .serverNoticeRoom: "Your server uses this conversation for notices about your account."
            case .other(let failure): RoomAdminCopy.failure(failure)
            }
        return "\(opening) \(reason)"
    }
    /// The placeholder of the search field of Edit › Search All Rooms.
    package static let searchPlaceholder = "Search all rooms"
    /// The inspector while it shows nothing.
    package static let inspectorEmpty = "Choose Members, Threads or Room Info from the View and Room menus."
    /// The room information while the room's settings cannot be read.
    package static let roomInfoUnavailable = "Fabric can't read this room's settings right now."
    /// The first line of the Help window.
    package static let helpIntroduction = "Every command of Fabric is in its menus. These are their keyboard shortcuts:"
    /// The accessibility label of the thread list.
    package static let threadsLabel = "Threads"
    /// A thread whose root cannot be shown.
    package static let threadRootHidden = "Message not shown"
    /// A thread whose root is not stored and is being fetched (C89).
    package static let threadRootLoading = "Loading message…"
    /// A thread whose root the server does not have.
    package static let threadRootNotFound = "Message not found"
    /// Show Original's message is further back in the thread than the thread card reads.
    package static let originalUnreachable = "Fabric couldn't find this message in the thread."
    /// Send as File on an unsent message whose account is no longer the one the window shows: nothing was sent.
    package static let sendAsFileAccountNotShown = "Fabric couldn't send this message as a file because its account isn't shown in this window any more. Show that account, then try again."
    /// Show Original's message is in a part of the thread that could not be loaded (offline, a server error); Show
    /// Original tries again.
    package static let originalNotLoaded = "Fabric couldn't load this part of the thread. Check your connection, then try Show Original again."
    /// A thread whose root the server refused to give.
    package static let threadRootForbidden = "You can't see this message"
    /// A thread whose root's fetch keeps failing; it is retried.
    package static let threadRootUnavailable = "Message can't be loaded right now"
    /// The root could not be read or written on this Mac.
    package static let threadRootStoreUnavailable = "Fabric couldn't read this message on this Mac"

    /// The question of a row's Delete.
    package static let deleteQuestion = "Delete this message?"
    /// The question of Forward…'s conversation chooser (DESIGN.md 3.8.5).
    package static let forwardQuestion = "Forward this message to…"
    /// What the chooser's Forward does.
    package static let forwardDetail = "A copy of the message is sent to the conversation you choose. It mentions nobody."
    /// The chooser's confirming button.
    package static let forwardConfirm = "Forward"
    /// The chooser's first line, before a conversation is chosen.
    package static let forwardChoose = "Choose a conversation"
    /// Pin to Conversation or Unpin from Conversation that the room's power levels refuse (DESIGN.md 3.8.5).
    package static let pinRefused = "You can't change the pinned messages of this conversation."
    /// What a row's Delete does.
    package static let deleteDetail = "It is removed for everyone in the room. This can't be undone."
    /// The confirming button of a row's Delete.
    package static let deleteConfirm = "Delete"
    /// A row's View Source when the store no longer holds the event.
    package static let sourceUnavailable = "Fabric no longer keeps this event's source."
    /// Source is reading from this account's store.
    package static let sourceReading = "Reading the event source…"
    /// The store could not be read; the same local read can be tried again.
    package static let sourceReadFailed = "Couldn’t read the event source."

    /// The question before a link whose text shows another address than the one it goes to opens (ES 1.7.4): the real
    /// host first, then the one the text shows; Open Link opens it, Cancel, the default, does not.
    package static func mismatchedLink(shown: String, real: String) -> Confirmation {
        Confirmation(
            message: "This link goes to \(real).", detail: "The text shows \(shown).", confirmTitle: "Open Link", defaultButton: .cancel)
    }
    /// The question before a link whose address itself misleads opens: one that begins with a name before an `@`
    /// (`reads`), which a person takes for the site, or whose host is written to look like another (`reads` nil).
    package static func misleadingLink(real: String, reads: String?) -> Confirmation {
        let detail =
            reads.map { "Its address begins with \($0), which is not where it goes." } ?? "Its address is written to look like another site's."
        return Confirmation(message: "This link goes to \(real).", detail: detail, confirmTitle: "Open Link", defaultButton: .cancel)
    }
    /// What a pressed link that opened nothing says (DESIGN 3.0: no press ends without a word).
    package static func linkRefused(_ refusal: LinkRefusal) -> String {
        switch refusal {
        case .unreadable: "Fabric can't open this link. It doesn't name a person, conversation or message that Fabric can show."
        case .messageNotFound: L10n.timelineJumpNotFound()
        case .unreadableLinks(let count):
            "Fabric can't open \(count) links it was given. They don't name a person, conversation or message that Fabric can show."
        case .noAccount: "Sign in to Fabric to open this link."
        case .kindNotOpened: "Fabric opens web and email links only. Copy this link's address to open it in another app."
        }
    }
    /// Join was pressed on a call that ended or left the conversation.
    package static let joinCallEnded = "This call has ended."
    /// Join was pressed on a call that cannot be joined now (another call is under way, or the conversation does not let
    /// this account answer).
    package static let joinCallNotNow = "Fabric can't join this call right now."
    /// Copy Image fetched a file that is no picture Fabric can read.
    package static let imageNotCopied = "Fabric couldn't read this picture, so nothing was copied."
    /// The question before a link to a conversation no account on this Mac is in is looked up (the owner's rule: nothing
    /// another party can see happens because someone opened something): it names the server that would be asked; for a
    /// link from another app it says so, with the address as the link gave it, and what the link would do.
    /// `server` is the server the link names, nil when it names none (a room ID of a newer room version has no server
    /// part): the question then says no server at all rather than "another server", which the account's own may well be
    /// (C-96). The detail always names the address the link gives, so the question says which conversation it is.
    package static func lookUpQuestion(server: String?, address: String, action: LinkAction, origin: LinkOrigin) -> Confirmation {
        let named = origin == .window ? ["The link names \(address)."] : []
        guard let server else {
            return Confirmation(
                message: "This link points to a conversation you are not in. Look it up?",
                detail: (outsideLines(address: address, origin: origin) + named + [linkDoes(action)]).joined(separator: "\n"),
                confirmTitle: "Look Up", defaultButton: .cancel)
        }
        return Confirmation(
            message: "This link points to a conversation on \(server) that you are not in. Look it up?",
            detail: (outsideLines(address: address, origin: origin) + named + [linkDoes(action), lookUpTells(server)]).joined(separator: "\n"),
            confirmTitle: "Look Up", defaultButton: .cancel)
    }
    /// The question before a link opens when more than one account on this Mac is in its conversation.
    package static func accountQuestion(address: String, origin: LinkOrigin) -> Confirmation {
        Confirmation(
            message: "Open this link in which account?",
            detail: (outsideLines(address: address, origin: origin) + ["More than one of your accounts is in this conversation."]).joined(separator: "\n"),
            confirmTitle: "Open")
    }
    /// The question before a link from another app starts a conversation with `user`, which no account on this Mac has
    /// one with yet.
    package static func chatQuestion(_ user: UserId) -> Confirmation {
        Confirmation(
            message: "Start a conversation with \(user.rawValue)?",
            detail: (outsideLines(address: user.rawValue, origin: .outside) + ["Nothing is sent until you write a message."]).joined(separator: "\n"),
            confirmTitle: "Start", defaultButton: .cancel)
    }
    /// The line a question about a link from another app begins with: where it came from, and the address as given.
    package static func outsideLines(address: String, origin: LinkOrigin) -> [String] {
        switch origin {
        case .window: []
        case .outside: ["This link was opened from outside Fabric: \(address)"]
        }
    }
    /// What a link would do once agreed.
    private static func linkDoes(_ action: LinkAction) -> String {
        switch action {
        case .openConversation: "It would open that conversation."
        case .openMessage: "It would open a message in that conversation."
        case .join: "It asks to join that conversation. Nothing is joined unless you agree to that too."
        }
    }
    /// What looking a link up tells the server it names.
    private static func lookUpTells(_ server: String) -> String {
        "Looking it up lets \(server) see that someone on your server asked about it."
    }
    /// The question before a person link from another app looks up someone no account on this Mac has met.
    package static func personLookUpQuestion(_ user: UserId) -> Confirmation {
        let server = user.server.rawValue
        return Confirmation(
            message: "This link points to a person on \(server) you haven't met in Fabric. Look them up?",
            detail: (outsideLines(address: user.rawValue, origin: .outside) + ["Looking them up lets \(server) see that someone on your server asked about them."])
                .joined(separator: "\n"),
            confirmTitle: "Look Up", defaultButton: .cancel)
    }
    /// The server a question names when a room's ID names none and the link gives no server to ask.
    package static let anotherServer = "another server"
    /// A room link names an address the server does not know.
    package static let aliasUnknown = "Fabric couldn't find this room. Check the address, or try again when you're online."
    /// What joining a linked room does.
    package static let joinDetail = "You'll see its messages, and its members see that you joined."
    /// The confirming button of joining a linked room.
    package static let joinConfirm = "Join"

    /// Quote only details supplied by the room summary. A missing count or alias contributes no line.
    package static func previewQuestion(_ summary: RoomPreviewSummary, asking: Bool, account: UserId?) -> Confirmation {
        let name = UserText(RoomPreviewText.name(of: summary))
        let count = summary.joinedMembers > 0 ? Int(clamping: summary.joinedMembers) : nil
        var lines: [String] = []
        switch (summary.alias?.rawValue, count) {
        case (let address?, let count?): lines.append(L10n.joinLinkAddressAndCount(address: address, count: count))
        case (let address?, nil): lines.append(L10n.joinLinkAddress(address: address))
        case (nil, let count?): lines.append(L10n.joinLinkCount(count: count))
        case (nil, nil): break
        }
        if asking { lines.append(L10n.knockLinkManagers()) }
        return Confirmation(
            message: asking ? L10n.knockLinkTitle(room: name) : L10n.joinLinkTitle(room: name),
            detail: joinDetail(lines: lines, account: account, asking: asking),
            confirmTitle: asking ? L10n.joinLinkAskToJoin() : L10n.joinLinkJoin())
    }

    /// Both the direct link and the preview name the account when the user has a choice.
    static func joinDetail(lines: [String], account: UserId?, asking: Bool = false) -> String {
        var lines = lines
        if let account {
            lines.append(asking ? L10n.knockLinkAskingAs(user: account.rawValue) : L10n.joinLinkJoiningAs(user: account.rawValue))
        }
        return lines.joined(separator: "\n")
    }
    /// The standing bar's line for an invite (DESIGN C14).
    package static let invitedLine = "You're invited to this room."
    /// The standing bar's line in place of the message box while the account's store was written by a newer version of
    /// Fabric, which this build may not write, so nothing typed here could be sent (the banner says the same).
    package static let newerStoreLine = "This account was written by a newer version of Fabric. Update Fabric to send messages."
    /// The standing bar's button that accepts an invite.
    package static let acceptInvite = "Accept"
    /// The standing bar's button that declines an invite.
    package static let declineInvite = "Decline"
    /// What each command in the composer's `/` list takes, after the command on its first line, bracketed as Slack's
    /// command menu writes arguments; a command that takes nothing has none.
    package static let slashCommandArguments: [String: String] = [
        "me": "[action]", "shrug": "[message]", "plain": "[message]", "spoiler": "[message]", "myroomnick": "[name]", "topic": "[topic]",
        "invite": "[@person]", "join": "[#address]", "ban": "[@person] [reason]", "unban": "[@person]", "kick": "[@person] [reason]",
    ]
    /// What each command does, on the second line of its row in the composer's `/` list.
    package static let slashCommandDescriptions: [String: String] = [
        "me": "Show your message as an action",
        "shrug": "Add \u{00AF}\\_(\u{30C4})_/\u{00AF} to your message",
        "plain": "Send as plain text, without formatting",
        "spoiler": "Hide your message until someone clicks it",
        "myroomnick": "Change your name in this conversation only",
        "topic": "Set this conversation\u{2019}s topic",
        "invite": "Invite someone to this conversation",
        "join": "Join a room by its address",
        "leave": "Leave this conversation",
        "ban": "Ban someone from this conversation",
        "unban": "Let a banned person join again",
        "kick": "Remove someone from this conversation",
    ]
    /// `/invite` names someone already in the room or already invited.
    package static let alreadyInRoom = "That person is already in the room or invited."
    /// `/myroomnick` in a room the account is not joined to.
    package static let roomNickNotJoined = "You can change your name only in a room you have joined."
    /// `/myroomnick` while the room's members cannot be read.
    package static let roomNickUnreadable = "Fabric can't read your membership of this room right now. Try again in a moment."
    /// `/myroomnick` in a joined room whose own member event is missing or cannot be read.
    package static let roomNickMemberEventUnreadable = "Fabric can't read your membership details in this room, so it can't change your name here."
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
    /// Room Info's button that opens the report form.
    package static let reportRoom = "Report Room…"
    /// Room Info's button that opens the space explorer.
    package static let exploreSpace = "Explore Space"

    /// A file whose send could not be recorded.
    package static let fileNotRecorded = "Fabric couldn't save this file's message. Your file is unchanged; try again."
    /// Send as File sent the file, but the unsent message it replaces could not be removed (DESIGN 3.12.3).
    package static let replacedMessageNotDropped =
        "Your file was sent, but Fabric couldn't remove the message it replaces. Choose Delete Message on that message to remove it."

    /// Why a file could not be sent.
    package static func fileNotSent(_ failure: MediaPreparationFailure) -> String {
        switch failure {
        case .unreadable: "Fabric couldn't read this file."
        case .tooLarge(let limit): "This file is larger than the \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .binary)) your server accepts."
        case .storage: "Fabric couldn't prepare this file because there isn't enough space."
        case .cipher: "Fabric couldn't encrypt this file."
        case .locationNotRemovable(.picture): "Fabric couldn't remove where this picture was taken, so it wasn't sent."
        case .locationNotRemovable(.video): "Fabric couldn't remove where this video was recorded, so it wasn't sent."
        case .locationNotRemovable(.recording): "Fabric couldn't remove where this recording was made, so it wasn't sent."
        case .locationNotCheckable(.picture): "Fabric can't check this kind of picture for location details yet, so it wasn't sent."
        case .locationNotCheckable(.video): "Fabric can't check this kind of video for location details yet, so it wasn't sent."
        case .locationNotCheckable(.recording): "Fabric can't check this kind of recording for location details yet, so it wasn't sent."
        case .locationNotRemovable(.file): "Fabric couldn't remove where this file was made, so it wasn't sent."
        case .locationNotCheckable(.file): "Fabric can't check this kind of file for location details yet, so it wasn't sent."
        }
    }

    /// The question before opening `name`, a received file `warning` describes (hostile-input audit A5): what kind of file
    /// it is, and that opening it can run it.
    package static func openReceivedFileQuestion(_ name: String, _ warning: ReceivedFileWarning) -> Confirmation {
        let detail: String =
            switch warning {
            case .runs(let kind):
                "“\(name)” is \(kind), which can run commands or install software on this Mac. Open it only if you trust the person who sent it."
            case .typeDiffers(let kind, let declared):
                "“\(name)” was sent as \(declared), but its name makes it \(kind). Open it only if you trust the person who sent it."
            }
        return Confirmation(message: "Open “\(name)”?", detail: detail, confirmTitle: "Open")
    }

    /// The Appearance pane's text size label.
    package static let textSizeLabel = "Text size:"
    /// A text size in points.
    package static func points(_ points: Double) -> String {
        points == 15 ? "15 pt (Actual Size)" : "\(Int(points)) pt"
    }
    /// The Media pane's line while the cache is measured.
    package static let mediaCacheMeasuring = "Measuring the media cache…"
    /// The Media pane's line when the cache could not be measured.
    package static let mediaCacheUnreadable = "Fabric couldn't read the media cache's size."
    /// The media cache's use.
    package static func mediaCacheUse(_ bytes: Int64) -> String {
        "Downloaded media uses \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) on this Mac."
    }
    /// The Media pane's clear button.
    package static let clearMediaCache = "Clear Media Cache…"
    /// The question before the media cache is cleared.
    package static let clearMediaCacheQuestion = Confirmation(
        message: "Clear the media cache?", detail: "Downloaded pictures, videos and files are removed from this Mac. Fabric downloads them again when you open them.",
        confirmTitle: "Clear Media Cache")
    /// The question before Sign Out… signs `user` out of this Mac (3.24.2), saying what the sign-out loses (EI 1.11's
    /// logout confirmation): the message keys no backup this Mac trusts holds and whether such a backup exists, with
    /// where to keep them first; `risk` nil when it could not be read, which is never said to be safe.
    /// With anything still waiting to be sent (`unsent`, the send queue's own count, H-2), the detail first says how many
    /// and that signing out discards them; with nothing waiting it reads as before; a count that could not be read is
    /// never said to be none.
    package static func signOutQuestion(_ user: String, risk: SignOutRisk?, unsent: UnsentSends = .counted(0)) -> Confirmation {
        Confirmation(
            message: "Sign out of \(user)?",
            detail: unsentLost(unsent) + "This Mac's conversations and keys for this account are removed. " + keysLost(risk),
            confirmTitle: DepartureAnswerRow.signOutTitle, destructive: true, defaultButton: .cancel, confirmSpan: .accountDeparture)
    }

    /// The sign-out question's sentences about the sends it discards, each ending with a space; none when nothing waits.
    static func unsentLost(_ unsent: UnsentSends) -> String {
        switch unsent {
        case .counted(let count) where count <= 0: ""
        case .counted(1): "1 message hasn't been sent yet. Signing out discards it. "
        case .counted(let count): "\(count) messages haven't been sent yet. Signing out discards them. "
        case .unreadable: "Fabric couldn't check whether any messages are still waiting to be sent. Signing out discards any that are. "
        }
    }

    /// The warning card of Sign Out of All Devices? (DESIGN 3.30.5, Y-38): the keys-at-risk sentence when this Mac holds
    /// message keys no trusted backup has, and also when the backup's state could not be read (`risk` nil), since not
    /// knowing is not safe; no card only when every key is known to be backed up or there are none.
    package static func signOutEverywhereKeys(_ risk: SignOutRisk?) -> String? {
        guard let risk else {
            return keysLost(nil)
        }
        return risk.keysAtRisk > 0 ? keysLost(risk) : nil
    }

    /// The sign-out question's sentences about the message keys it loses; when the backup's state could not be read
    /// (`risk` nil) it says so and what is at stake, never that nothing is.
    static func keysLost(_ risk: SignOutRisk?) -> String {
        guard let risk else {
            return "Fabric couldn't check whether your message keys are backed up. If they are not, you will lose access to your encrypted messages."
        }
        let keys = risk.keysAtRisk == 1 ? "1 message key" : "\(risk.keysAtRisk) message keys"
        switch (risk.trustedBackup, risk.keysAtRisk) {
        case (true, 0) where !risk.recoverySetUp:
            return "Every message key is in your key backup, but no recovery key is set up, so only another signed-in device can unlock "
                + "the backup after you sign out. To keep earlier encrypted messages, cancel, then set up recovery in Privacy & security."
        case (true, 0):
            return "Every message key is in your key backup, so your recovery key unlocks earlier encrypted messages when you sign in again."
        case (false, 0):
            return "This Mac holds no message keys, so no encrypted messages are lost."
        case (true, _):
            return "\(keys) on this Mac \(risk.keysAtRisk == 1 ? "isn't" : "aren't") in your key backup yet. The messages they unlock can't be "
                + "read again unless another device has them. To keep them, cancel, then wait for the backup or export your keys in Privacy & security."
        case (false, _):
            return "This Mac has no key backup it can use, so \(keys) on this Mac \(risk.keysAtRisk == 1 ? "isn't" : "aren't") backed up. The "
                + "messages they unlock can't be read again unless another device has them. To keep them, cancel, then turn on key backup or "
                + "export your keys in Privacy & security."
        }
    }

    /// The question before Remove Guest Account… (3.22.11, ES 1.4.7): Remove is destructive and Cancel the default.
    package static let removeGuestQuestion = Confirmation(
        message: "Remove this guest account?", detail: "It can't be signed into again.", confirmTitle: "Remove", destructive: true)
    /// The "Leave conversations" checkbox of a signed-in guest's removal, on by default (ES 1.4.7).
    package static let leaveConversationsOption = ConfirmationOption(title: "Leave conversations", line: "Other people will see that you left.", isOn: true)

    /// The question before removing a guest whose upgrade is unresolved (interrupted, or ended with its result unknown):
    /// the account may already exist, so it says how to sign in to it; no checkbox (ES 1.4.7).
    package static func removeInterruptedGuestQuestion(user: String, server: String) -> Confirmation {
        Confirmation(
            message: "Remove this guest account?",
            detail: "If \(server) already created your account, you can still sign in as \(user) with the password you chose. Otherwise this guest account can't be signed into again.",
            confirmTitle: "Remove", destructive: true)
    }
    /// A sign-out that could not start.
    package static func signOutFailed(_ user: String) -> String {
        "Fabric couldn't sign out of \(user). Try again."
    }

    /// A guest removal that could not start.
    package static let removeGuestFailed = "Fabric couldn't remove this guest account. Try again."
    /// The Media pane's automatic download label.
    package static let automaticDownloadLabel = "Download pictures automatically:"
    /// An automatic download limit.
    package static func automaticDownload(_ bytes: Int64) -> String {
        bytes == 0 ? "Never" : "Up to \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }
    /// The Calls pane's camera label.
    package static let cameraLabel = "Camera:"
    /// The camera menu's first item.
    package static let systemDefaultCamera = "System Default"
    /// The button that opens the privacy pane of a capture permission.
    package static let openPrivacySettings = "Open Privacy Settings…"
    /// A capture permission's line.
    package static func access(_ kind: CaptureKind, _ authorization: CaptureAuthorization) -> String {
        let device =
            switch kind {
            case .camera: "Camera"
            case .microphone: "Microphone"
            case .screen: "Screen recording"
            }
        return switch authorization {
        case .authorized: "\(device): allowed"
        case .denied: "\(device): not allowed"
        case .notDetermined: "\(device): Fabric asks when a call first needs it"
        }
    }
    /// A Settings pane of an account while no account is signed in.
    package static let paneNeedsAccount = "Sign in to change these settings."

    /// Sign In Again found the account signed in already.
    package static let reauthenticationNotNeeded = "This account is signed in already."
    /// Sign In Again cannot be offered now.
    package static let reauthenticationUnavailable = "Fabric can't sign this account in again right now. Check your connection and try again."

    /// The title of the View Source window of `event`.
    package static func sourceTitle(_ event: String) -> String {
        "Source of \(event)"
    }

    /// A thread's reply count.
    package static func threadReplies(_ count: Int64) -> String {
        count == 1 ? "1 reply" : "\(count) replies"
    }

    /// The Threads tab's line for the replies a card does not show (Slack's "Show 14 more replies", `threads/032`).
    package static func threadShowMoreReplies(_ count: Int64) -> String {
        count == 1 ? "Show 1 more reply" : "Show \(count) more replies"
    }

    /// A thread's reply count when the server reported more replies than are known.
    package static func threadRepliesAtLeast(_ count: Int64) -> String {
        "\(count)+ replies"
    }
}

/// How many of an account's messages, edits, files, reactions and removals have not reached the server, as the sign-out
/// question says it (H-2).
nonisolated package enum UnsentSends: Sendable, Equatable {
    /// The send queue counted this many.
    case counted(Int)
    /// The queue could not be read (no session of the account is open, or its store failed); never read as none.
    case unreadable

    /// Whether a sign-out confirmed with `shown` in front of the person would discard more than it said: a larger count,
    /// or a count that can no longer be read after one that could.
    package func exceeds(_ shown: UnsentSends) -> Bool {
        switch (self, shown) {
        case (.counted(let now), .counted(let said)): now > said
        case (.unreadable, .counted): true
        case (.counted, .unreadable), (.unreadable, .unreadable): false
        }
    }
}
