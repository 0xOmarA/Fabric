internal import FabricPresentation
internal import FabricCore
internal import FabricMedia
package import FabricSearch
package import FabricSync
internal import Foundation
internal import FabricStrings

/// The sentences of the room forms: create room, invite, room settings, directory, space explorer and report
/// (ES 1.8.1), each chosen by an exhaustive switch over the form's typed state.
///
/// ```swift
/// Text(RoomCopy.problem(.addressMissing))
/// ```
nonisolated package enum RoomCopy {
    /// Common: the cancel button.
    package static let cancel = "Cancel"
    /// Common: the done button.
    package static let done = "Done"
    /// Common: the try-again button.
    package static let tryAgain = "Try Again"
    /// Common: progress while a request runs.
    package static let working = "Working…"
    /// Common: no answer in time.
    package static let timedOut = "That is taking longer than expected. It may still go through; look again in a moment."

    // MARK: Create room

    /// Title of the create-room form.
    package static let createTitle = "New Room"
    /// Label of the name field.
    package static let nameField = "Name"
    /// Label of the topic field.
    package static let topicField = "Topic (optional)"
    /// Label of the visibility picker.
    package static let visibilityField = "Who can join"
    /// The private choice.
    package static let privateRoom = "Invited people only"
    /// The public choice.
    package static let publicRoom = "Anyone, listed in the directory"
    /// Label of the address field.
    package static let addressField = "Address"
    /// Label of the encryption switch.
    package static let encryptionField = "Encrypt messages"
    /// Label of the guest-access switch.
    package static let guestsField = "Guests can join"
    /// Explanation of the encryption switch.
    package static let encryptionNote = "Encryption cannot be switched off later."
    /// Label of the invitation field.
    package static let inviteesField = "Invite people (Matrix IDs, separated by commas)"
    /// Label of the space switch.
    package static let spaceField = "This is a space"
    /// The create button.
    package static let createButton = "Create"
    /// Progress text while the room is created.
    package static let creating = "Creating the room…"

    /// What is wrong with the create-room form.
    package static func problem(_ problem: CreateRoomProblem) -> String {
        switch problem {
        case .addressMissing: "A public room needs an address."
        case .addressInvalid: "The address cannot contain spaces, # or :."
        case .addressTooLong(let maximum): "An address on this server can have at most \(maximum) characters."
        case .inviteeInvalid(let entry): "\"\(entry)\" is not a Matrix ID."
        case .topicTooLong(let maximum): "A topic can have at most \(maximum) characters."
        case .restrictionNotOffered: "This server cannot create a room limited to a space's members."
        case .requestsNotOffered: "This server can't create a room using that request-to-join rule."
        case .allowedSpaceMissing: "Choose at least one space whose members can join."
        case .coCreatorsNotOffered: "This server cannot create rooms with co-creators."
        case .coCreatorInvalid(let entry): "\"\(entry)\" is not a Matrix ID."
        case .refused(.versionNotOffered): "This server offers no room version for these choices."
        case .refused(.topicTooLong(let maximum)): "A topic can have at most \(maximum) characters."
        case .refused(.placement(let refusal)): placement(refusal)
        case .refused(.emailInvitationsUnavailable): L10n.newRoomEmailInviteesUnavailable()
        }
    }

    /// Why a room cannot be added to a space, as New Room and the space's room list say it.
    package static func placement(_ refusal: SpacePlacementRefusal) -> String {
        switch refusal {
        case .spaceInItself: "A space cannot contain itself."
        case .wouldLoop: "That space is already inside this one."
        case .notASpace: "That is not a space."
        case .belowChildLevel: "You don't have permission to add rooms to this space."
        case .noServer: "Fabric could not name a server for this room."
        }
    }

    // MARK: Invite

    /// Title of the invite form.
    package static let inviteTitle = "Invite People"
    /// Label of the people field.
    package static let peopleField = "Matrix IDs, separated by commas or spaces"
    /// The invite button.
    package static let inviteButton = "Invite"
    /// Progress text while people are looked up.
    package static let peopleSearching = "Looking for people…"
    /// The local people directory cannot be read now.
    package static let peopleUnavailable = "People in your rooms cannot be searched right now."

    /// The label of one suggested person: the display name and the Matrix ID, or the ID alone.
    package static func suggestion(_ person: PersonResult) -> String {
        guard let name = person.displayName?.revealForDisplay(), !name.isEmpty else {
            return person.user.rawValue
        }
        return "\(name) (\(person.user.rawValue))"
    }

    /// The display name a profile lookup found, for a profile's title; `nil` when it found none or failed, and the
    /// profile shows the Matrix ID alone.
    package static func profileName(_ lookup: ProfileLookup) -> String? {
        guard case .found(let found?) = lookup else {
            return nil
        }
        let name = found.revealForDisplay()
        return name.isEmpty ? nil : name
    }

    /// What the people search could not do on the server; `nil` when nothing failed or the search was replaced.
    package static func peopleServerFailure(_ failure: PeopleDirectoryFailure?) -> String? {
        switch failure {
        case .failed?: "The server's user directory could not be searched; showing people from your rooms."
        case .cancelled?, nil: nil
        }
    }
    /// Progress text while inviting.
    package static func inviting(remaining: Int) -> String {
        "Inviting… \(remaining) left"
    }

    /// What is wrong with the invitation list.
    package static func problem(_ problem: InviteProblem) -> String {
        switch problem {
        case .nobody: "Name at least one person."
        case .invalid(let entry): "\"\(entry)\" is not a Matrix ID."
        case .notAllowed: "You can no longer add people to this conversation."
        }
    }

    /// How one invitation ended.
    package static func result(_ result: InviteResult) -> String {
        let person = result.invitee.text
        switch result.outcome {
        case .invited?: return "Invited \(person)."
        case .alreadyMember?: return "\(person) is already in the room."
        case .failed(let failure)?: return "\(person): " + RoomAdminCopy.failure(failure)
        case .invitedByEmail?: return "\(person): " + L10n.inviteSentByEmail()
        case .notInvitedByEmail(let refusal)?: return "\(person): " + emailRefusal(refusal)
        case nil: return "\(person): the invitation did not finish in time."
        }
    }

    /// Why an email address was not invited (DESIGN 3.17.4).
    package static func emailRefusal(_ refusal: EmailInviteRefusal) -> String {
        switch refusal {
        case .identityServerOff: L10n.inviteEmailIdentityServerOff()
        case .termsNotAccepted: L10n.inviteEmailTermsNotAccepted()
        case .refusedByServer: L10n.inviteEmailRefusedByServer()
        case .failed: L10n.inviteEmailFailed()
        }
    }

    // MARK: Room settings

    /// Title of the room settings form.
    package static let settingsTitle = "Room Settings"
    /// Label of the join rule picker.
    package static let joinRuleField = "Who can join"
    /// Label of the history picker.
    package static let historyField = "Who can read earlier messages"
    /// The save button.
    package static let saveButton = "Save"
    /// Title of the encryption confirmation.
    package static let encryptionConfirmTitle = "Turn on encryption?"
    /// Body of the encryption confirmation.
    package static let encryptionConfirmBody = "Once encryption is on, it cannot be turned off for this room. Messages sent before stay readable as they were."
    /// The confirm button.
    package static let encryptionConfirmButton = "Turn On Encryption"
    /// A read-only switch that is on (the settings of an account not offered changes, ES 1.4.7).
    package static let settingOn = "On"
    /// A read-only switch that is off.
    package static let settingOff = "Off"

    /// The label of a join rule.
    package static func joinRule(_ rule: RoomJoinRule) -> String {
        switch rule {
        case .invite: "Invited people only"
        case .publicRoom: "Anyone"
        case .knock: "Anyone who asks and is let in"
        case .restricted: "Members of chosen spaces or rooms"
        case .knockRestricted: "Members of chosen spaces or rooms, or anyone who asks"
        case .unrecognised(let name): "Other (\(name))"
        }
    }

    /// The label of a history visibility.
    package static func history(_ history: RoomHistory) -> String {
        switch history {
        case .invited: "Invited people, from when they were invited"
        case .joined: "Members, from when they joined"
        case .shared: "Joined members, all history"
        case .worldReadable: "Anyone, all history without joining"
        }
    }

    /// How one change ended.
    package static func result(_ result: RoomSettingResult) -> String {
        Self.result(result, server: "")
    }

    /// How one change ended; an account limit names `server`, the account's, where the caller knows it (C-303).
    package static func result(_ result: RoomSettingResult, server: String) -> String {
        let what = change(result.change)
        switch result.outcome {
        case .applied?: return "\(what): saved."
        case .failed(let failure)?: return "\(what): " + RoomAdminCopy.failure(failure, server: server)
        case .refused(let refusal)?: return "\(what): " + Self.refusal(refusal)
        case nil: return "\(what): did not finish in time."
        }
    }

    /// The name of a change.
    private static func change(_ change: RoomSettingChange) -> String {
        switch change {
        case .name: "Name"
        case .topic: "Topic"
        case .joinRule: "Who can join"
        case .history: "History"
        case .enableEncryption, .retryEncryptionChange, .keepUnencrypted: "Encryption"
        case .guests: "Guest access"
        case .photo, .removePhoto: "Photo"
        }
    }

    /// What a refused change says; `/topic` says it in a sheet too.
    package static func refusal(_ refusal: RoomSettingRefusal) -> String {
        switch refusal {
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        case .notPermitted: "You don't have permission to change this in this room."
        case .photoNotPrepared(.notAnImage): "Choose a photo or another image."
        case .photoNotPrepared(.preparation(.tooLarge(limit: let limit))): "This photo is larger than the server allows (\(Self.bytes(limit)))."
        case .photoNotPrepared(.preparation(.unreadable)): "Fabric could not read this photo."
        case .photoNotPrepared(.preparation(.locationNotRemovable)): "Fabric could not remove where this photo was taken, so it was not used."
        case .photoNotPrepared(.preparation(.locationNotCheckable)): "Fabric can't check this kind of photo for location details yet, so it was not used."
        case .photoNotPrepared(.preparation(.storage)), .photoNotPrepared(.preparation(.cipher)): "Fabric could not save this on your Mac."
        case .joinRuleNotSupported: "This room's version does not support that choice."
        case .topicTooLong(let maximum): "A topic can have at most \(maximum) characters."
        }
    }

    /// A byte count as the user reads it.
    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    // MARK: Directory and spaces

    /// Title of the directory.
    package static let directoryTitle = "Room Directory"
    /// Label of the search field.
    package static let searchField = "Search public rooms"
    /// Label of the server field.
    package static let serverField = "Server (blank for yours)"
    /// The search button.
    package static let searchButton = "Search"
    /// The join button.
    package static let joinButton = "Join"
    /// Shown for a room joined from the list.
    package static let joined = "Joined"
    /// The knock button of a room whose join rule lets anyone ask (DESIGN [C14]).
    package static let askToJoinButton = "Ask to Join"
    /// Shown for a room the user asked to join from the list (DESIGN [C14]).
    package static let requestSent = "Request sent"
    /// Shown for a room only an invitation lets the user into (DESIGN [C14]).
    package static let needsInvitation = "You need an invitation to join this conversation"
    /// Shown when a `knock_restricted` room refused the restricted join and the user can still ask to join.
    package static let knockOffered = "You can't join this conversation directly, but you can ask to join."
    /// The more button.
    package static let moreButton = "Show More"
    /// Shown when nothing matches.
    package static let nothingFound = "No public rooms found."
    /// Title of the space explorer.
    package static let spaceTitle = "Rooms in This Space"
    /// The join-all button.
    package static let joinAllButton = "Join All Rooms of This Space"
    /// Shown for a space with no children.
    package static let spaceEmpty = "This space has no rooms you can see."

    /// The member count of a room.
    package static func members(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    /// What a directory or space action ended with.
    package static func notice(_ notice: DirectoryNotice) -> String {
        switch notice {
        case .failed(let failure): RoomAdminCopy.failure(failure)
        case .timedOut: timedOut
        case .hiddenFromGuests(let server): GuestCopy.directoryHidden(server)
        case .joinRefused(let refusal): GuestCopy.joinRefusal(refusal)
        case .knockOffered: knockOffered
        case .needsInvitation: needsInvitation
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        }
    }

    /// What a space action ended with.
    package static func notice(_ notice: SpaceExplorerNotice) -> String {
        switch notice {
        case .failed(let failure): RoomAdminCopy.failure(failure)
        case .timedOut: timedOut
        case .joinedAll(let report): joinedAll(report)
        case .nothingToJoin: nothingToJoin
        }
    }

    /// Join All found nothing it could join.
    package static let nothingToJoin = "There's no room here you can join without asking."

    /// How Join All ended: how many rooms were joined, how many will be shortly, and which were not.
    package static func joinedAll(_ report: JoinAllReport) -> String {
        var parts = [report.joined == 1 ? "Joined 1 room." : "Joined \(report.joined) rooms."]
        if report.queued > 0 {
            parts.append(report.queued == 1 ? "1 more will be joined shortly." : "\(report.queued) more will be joined shortly.")
        }
        if !report.failed.isEmpty {
            parts.append("Couldn't join \(report.failed.joined(separator: ", ")).")
        }
        if !report.unfinished.isEmpty {
            parts.append("No answer in time for \(report.unfinished.joined(separator: ", ")); \(report.unfinished.count == 1 ? "it" : "they") may still be joined.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: Report

    /// Label of the reason field.
    package static let reasonField = "Reason (Optional)"
    /// The message report's question above its reasons (C-161).
    package static let reportReasonQuestion = "Why are you reporting this message?"
    /// A message report's reason: unwanted or repeated messages.
    package static let reportReasonSpam = "Spam"
    /// A message report's reason: harassment or hateful words.
    package static let reportReasonAbuse = "Harassment or hate"
    /// A message report's reason: illegal or harmful content.
    package static let reportReasonHarmful = "Illegal or harmful content"
    /// A message report's reason: anything else, which the person's words say.
    package static let reportReasonOther = "Something else"
    /// The send button.
    package static let reportButton = "Report"
    /// While the report is on its way.
    package static let reportSending = "Sending your report…"
    /// Under the spinner while the report is on its way: nothing claims to stop it.
    package static let reportCannotBeStopped = "You can close this dialog while Fabric sends the report. Once it reaches your server, it cannot be withdrawn."
    /// The server has not answered in time.
    package static let reportWaiting =
        "Your server hasn't answered yet. Close and Keep Sending lets delivery continue in the background. Don't Send withdraws the report if it is still on this Mac."
    /// Dismisses the dialog while the queued report continues.
    package static let reportKeepSending = "Close and Keep Sending"
    /// Don't Send, offered once the server has not answered in time.
    package static let reportDontSend = "Don't Send"
    /// While Don't Send takes the report back.
    package static let reportTakingBack = "Taking your report back…"
    /// Don't Send took the report back.
    package static let reportWithdrawn = "Your report was not sent."
    /// Don't Send came too late.
    package static let reportTooLate = "It's too late to take your report back: it may already have reached your server's administrators."
    /// Don't Send could not take the report back.
    package static let reportNotTakenBack = "Fabric couldn't take your report back. It may still be sent."

    /// What is wrong with the report form.
    package static func problem(_ problem: ReportProblem) -> String {
        switch problem {
        case .reasonTooLong(let limit): "The reason can be at most \(limit) characters."
        }
    }
}
