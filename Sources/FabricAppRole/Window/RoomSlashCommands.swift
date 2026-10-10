package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import Foundation
package import FabricStore
internal import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The composer's room commands that carry typed text (ES 1.8.6 rule 10): `/topic`, `/myroomnick`, and the reason of
/// `/ban` and `/kick`, each one command of the account recorded through whichever process owns it (backbone 3.4) on the
/// room's lane, so it works offline like the menus' commands (DC 12.1).
///
/// The text the user typed goes into a state event or a request's reason, so this is the one file of the app role that
/// takes it out of its `UserText` wrapper for the wire (BB 7.3, lint L5); nothing here logs it.
///
/// ```swift
/// let slash = RoomSlashCommands(user: user, commands: commands, readers: readers, settings: forms.settings)
/// try await slash.moderate(bob, .ban, reason: UserText("spam"), in: room)
/// ```
nonisolated package struct RoomSlashCommands: Sendable {
    /// The account's user, whose member event `/myroomnick` changes.
    private let user: UserId
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's reader pool, where the own member event is read.
    private let readers: ReaderPool
    /// Room › Room Info's editor, which `/topic` shares so both record the same `m.room.topic` change.
    private let settings: any RoomSettingsEditing

    /// The commands of the account of `user`, submitted through `commands`, read through `readers`, the topic set through
    /// `settings`.
    package init(user: UserId, commands: any CommandSubmitter, readers: ReaderPool, settings: any RoomSettingsEditing) {
        self.user = user
        self.commands = commands
        self.readers = readers
        self.settings = settings
    }

    /// `/topic text`: the room's topic, as Room Info sets it (an empty text clears it).
    package func setTopic(_ topic: UserText, in room: RoomId) async -> RoomSettingOutcome {
        await settings.apply(.topic(topic.revealForDisplay()), in: room)
    }

    /// `/myroomnick name`: the user's display name in `room` only. The own `m.room.member` event is sent again with the
    /// new `displayname` and every other member kept (avatar, extensions), without the reason of the change it replaces.
    package func setRoomNick(_ name: UserText, in room: RoomId) async throws(RoomNickFailure) {
        let facts = RoomFacts(account: user)
        let own = user
        let reading: OwnMemberReading
        do {
            reading = try await readers.read { snapshot throws(StoreFailure) -> OwnMemberReading in
                guard case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) else {
                    return .notJoined
                }
                guard case .content(let view) = try facts.state("m.room.member", stateKey: own.rawValue, of: room, in: snapshot) else {
                    Log.ui.error("the room shows the user joined but holds no valid own member event")
                    return .unreadable
                }
                let content: MemberContent
                do throws(JSONDecodingError) {
                    content = try MemberContent(json: view)
                } catch {
                    Log.ui.error("the own member event does not decode: \(String(describing: error.failure), privacy: .public)")
                    return .unreadable
                }
                return content.membership == .join ? .joined(content) : .notJoined
            }.value
        } catch {
            Log.ui.error("the own member event could not be read: \(String(describing: error), privacy: .public)")
            throw .unreadable
        }
        var content: MemberContent
        switch reading {
        case .joined(let joined): content = joined
        case .notJoined: throw .notJoined
        case .unreadable: throw .memberEventUnreadable
        }
        content.displayName = name.revealForDisplay()
        content.reason = nil
        guard case .object(let object) = content.jsonValue() else {
            throw .notRecorded(.storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "a member content is not an object"))))
        }
        let command: SetStateCommand
        do {
            command = SetStateCommand(room: room, eventType: try EventType("m.room.member"), stateKey: StateKey(own.rawValue), content: object)
        } catch {
            throw .notRecorded(.storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.member is not a valid state type"))))
        }
        do {
            _ = try await commands.submit(try RoomCommands.command(command, lane: .serial(.room(room))))
        } catch {
            throw .notRecorded(error)
        }
    }

    /// `/ban @user reason` and `/kick @user reason`: `sync.membership` on the room's lane, with the reason when one was
    /// typed.
    package func moderate(_ member: UserId, _ moderation: Moderation, reason: UserText, in room: RoomId) async throws(CommandSubmitFailure) {
        let action: MembershipAction =
            switch moderation {
            case .ban: .ban(member)
            case .kick: .kick(member)
            }
        let typed = reason.revealForDisplay().trimmingCharacters(in: .whitespacesAndNewlines)
        let stated: StatedReason = typed.isEmpty ? .none : .stated(typed)
        _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: action, reason: stated), lane: .serial(.room(room))))
    }
}

/// Which moderation a slash command asks for.
nonisolated package enum Moderation: Sendable, Equatable {
    /// `/ban`: the member is removed and cannot join again until unbanned.
    case ban
    /// `/kick`: the member is removed and may join again.
    case kick
}

/// Why `/myroomnick` changed nothing.
nonisolated package enum RoomNickFailure: Error, Sendable, Equatable {
    /// The store does not show the user joined to the room, so there is no member event to rename.
    case notJoined
    /// The store cannot be read now, so the member event to rename is not known.
    case unreadable
    /// The store shows the user joined to the room, but its own member event is missing, invalid (read as absent, C47)
    /// or does not decode, so the members to keep are not known; a guessed event could drop the avatar or other members.
    case memberEventUnreadable
    /// The change could not be recorded in the account's inbox.
    case notRecorded(CommandSubmitFailure)
}

/// What the store holds of the own member event.
nonisolated private enum OwnMemberReading: Sendable {
    /// The user is joined, with this member content.
    case joined(MemberContent)
    /// The store does not show the user joined, or its member event states another membership.
    case notJoined
    /// The store shows the user joined but holds no member event of the user it can read.
    case unreadable
}
