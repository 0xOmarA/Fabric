internal import FabricCore
internal import FabricStrings
package import FabricSync

/// The words of a room act held for want of a connection (DESIGN 3.12.3): what the person did, as its row's text, and
/// the line under it, "Not done. There was no connection for over an hour.", or the sentence of an act whose time passed
/// for another reason.
nonisolated package enum HeldActWords {
    /// What the person did, as the row's text: "Invite @ava:example.org", "Change the topic".
    package static func text(of act: HeldAct) -> String {
        switch act.act {
        case .join: L10n.heldActJoin()
        case .knock: L10n.heldActKnock()
        case .leave: L10n.heldActLeave()
        case .forget: L10n.heldActForget()
        case .invite(let user): L10n.heldActInvite(person: user.rawValue)
        case .remove(let user): L10n.heldActRemove(person: user.rawValue)
        case .ban(let user): L10n.heldActBan(person: user.rawValue)
        case .unban(let user): L10n.heldActUnban(person: user.rawValue)
        case .setting(let type) where type.rawValue == "m.room.name": L10n.heldActRename()
        case .setting(let type) where type.rawValue == "m.room.topic": L10n.heldActTopic()
        case .setting(let type) where type.rawValue == "m.room.avatar": L10n.heldActPicture()
        case .picture: L10n.heldActPicture()
        case .setting, .administration: L10n.heldActSetting()
        }
    }

    /// The failure line's words: not done, maybe not done (a request of it may have left before the connection went), or
    /// no longer possible.
    package static func line(of act: HeldAct) -> String {
        if act.writtenInOlderVersion, act.standing == .stillPossible {
            return L10n.timelineNotDoneOlderVersion()
        }
        return switch (act.standing, act.reach) {
        case (.noLongerPossible, _): L10n.timelineActNoLongerPossible()
        case (.stillPossible, .nothingLeft): L10n.timelineNotDoneNoConnection()
        case (.stillPossible, .mayHaveLeft): L10n.timelineMaybeNotDoneNoConnection()
        }
    }

    /// The fix menu's reason.
    package static func reason(of act: HeldAct) -> String {
        if act.writtenInOlderVersion, act.standing == .stillPossible {
            return L10n.timelineReasonActOlderVersion()
        }
        return switch act.standing {
        case .stillPossible: L10n.timelineReasonActNoConnection()
        case .noLongerPossible: L10n.timelineReasonActNoLongerPossible()
        }
    }
}
