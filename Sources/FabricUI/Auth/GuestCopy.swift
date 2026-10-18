package import FabricCore
package import FabricPresentation
package import FabricRuntime

/// The sentences ES 1.4.7 gives a guest account: failed joins, token-less reads a server refused, a room that stopped
/// allowing guests, the invite hint and the removal confirmations. Each is chosen by an exhaustive switch over
/// FabricPresentation's typed reason, so a new reason asks for its sentence. English until FabricStrings carries these
/// keys, as `BannerCopy`'s are.
///
/// ```swift
/// Text(GuestCopy.joinFailure(.roomDoesNotAllowGuests))
/// ```
nonisolated package enum GuestCopy {
    /// The button every guest sentence offers.
    package static let createAccount = "Create Account…"
    /// The help text of a disabled Remove Guest Account… while an upgrade attempt or its recovery runs.
    package static let creatingYourAccount = "Creating your account…"
    /// The line of the "Leave conversations" checkbox.
    package static let leaveConversationsLine = "Other people will see that you left."

    /// The sentence of a guest's failed join; `nil` for a failure worded as a member's (`memberRefusal`, `other`), which
    /// the join's own copy words.
    package static func joinFailure(_ failure: GuestJoinFailure) -> String? {
        switch failure {
        case .roomDoesNotAllowGuests: "This room doesn't allow guests."
        case .unreachableFromGuest(let server): "\(server.rawValue) can't reach this room from a guest account."
        case .memberRefusal, .other: nil
        }
    }

    /// The sentence shown in place of a token-less read the server refused; `nil` where the surface shows what it has
    /// instead, without an error (a profile card from the member event, a preview from the listed state reads).
    package static func tokenlessRefusal(_ refusal: GuestTokenlessRefusal) -> String? {
        switch refusal {
        case .directoryHidden(let server): "\(server.rawValue) doesn't show its room directory to guests."
        case .profileFromMemberEvent, .summaryFromState: nil
        }
    }

    /// The line of a room the guest left because it stopped allowing guests; `nil` for a departure worded as a member's.
    package static func departure(_ departure: RoomDeparture) -> String? {
        switch departure {
        case .roomStoppedAllowingGuests: "This room no longer allows guests."
        case .left, .removed: nil
        }
    }

    /// The invite sheet's hint under someone on another server than the guest's own.
    package static let inviteAcrossServersHint =
        "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably."

    /// The confirmation sentence of a guest's removal on `server` for `user`; `nil` where the member removal applies.
    package static func removal(_ confirmation: GuestRemovalConfirmation, user: UserId, server: ServerName) -> String? {
        switch confirmation {
        case .guest, .endedGuest:
            "This guest account can't be signed into again once it is removed."
        case .interruptedUpgrade:
            "If \(server.rawValue) already created your account, you can still sign in as \(user.rawValue) with the password you chose. Otherwise this guest account can't be signed into again."
        case .oldSession(let account):
            "This removes the old guest session's data from this Mac. Your account \(account.rawValue) is not affected."
        case .unavailable:
            creatingYourAccount
        case .notAGuest:
            nil
        }
    }
}
