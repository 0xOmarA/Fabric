import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricSync
import Testing

/// ES 1.4.7's v1.2 gate for guests (N03, `guest_access.md`: "Guests can now send *any* event type", and the state
/// write listed from v1.2): the account fact and the per-room answer the composer, the message menu, Details and Room
/// Settings share.
@Suite
struct GuestVersionGateTests {
    /// Every action a guest sends through `PUT /rooms/{roomId}/state` or as an event type other than `m.room.message`.
    static let fromVersionOnePointTwo: [AccountAction] = [
        .invite, .removeMember, .ban, .unban, .changeRoomSettings, .removeRoomPhoto, .setRoomNickname, .editImagePack, .react, .poll, .sticker,
        .placeCall, .sendInEncryptedRoom,
    ]
    /// The `m.room.message` sends, offered on every version in an unencrypted room.
    static let messageSends: [AccountAction] = [.sendText, .reply, .replyInThread, .edit, .location]

    /// A guest on a server advertising only v1.1 is offered none of the v1.2 actions and every `m.room.message` send; on
    /// v1.2 it is offered all of them; while the versions are unknown none of the v1.2 actions; a member is offered all
    /// of them with the versions unknown.
    @Test func aGuestsStateWritesAndOtherEventTypesNeedVersionOnePointTwo() {
        // Arrange
        let older = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["r0.6.1", "v1.1"])))
        let newer = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1", "v1.2"])))
        let unknown = AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))
        let member = AccountCapabilities.member
        let every = Self.fromVersionOnePointTwo + Self.messageSends

        // Act
        let onOlder = every.map { older.availability(of: $0) }
        let onNewer = every.map { newer.availability(of: $0) }
        let onUnknown = Self.fromVersionOnePointTwo.map { unknown.availability(of: $0) }
        let forMember = every.map { member.availability(of: $0) }

        // Assert
        #expect(onOlder == Array(repeating: .needsFullAccount, count: Self.fromVersionOnePointTwo.count) + Array(repeating: .offered, count: 5))
        #expect(onNewer == Array(repeating: .offered, count: every.count))
        #expect(onUnknown == Array(repeating: .needsFullAccount, count: Self.fromVersionOnePointTwo.count))
        #expect(forMember == Array(repeating: .offered, count: every.count))
    }

    /// In an encrypted room a guest on v1.1 is offered no send, text included, and the explanation names the encrypted
    /// send; in an unencrypted room its text, replies, edits and location stay offered; while the encryption is unknown
    /// text is not yet known (the composer keeps sending and the server decides) and a reaction is refused either way.
    /// On v1.2, and for a member, every room offers every send.
    @Test func aGuestsSendsInAnEncryptedRoomNeedVersionOnePointTwo() {
        // Arrange
        let older = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1"])))
        let newer = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.2"])))
        let member = AccountCapabilities.member
        let rooms: [CapabilityEncryption] = [.encrypted, .unencrypted, .unknown]

        // Act
        let olderText = rooms.map { encryption in Self.messageSends.map { older.availability(of: $0, in: encryption) } }
        let olderReaction = rooms.map { older.availability(of: .react, in: $0) }
        let olderLeave = older.availability(of: .leave, in: .encrypted)
        let newerEvery = rooms.map { encryption in (Self.messageSends + [.react, .poll]).map { newer.availability(of: $0, in: encryption) } }
        let memberEvery = rooms.map { encryption in (Self.messageSends + [.react, .sendAttachment]).map { member.availability(of: $0, in: encryption) } }
        let explained = [older.refusedAction(for: .sendText), older.refusedAction(for: .react), older.refusedAction(for: .sendAttachment)]

        // Assert
        #expect(olderText[0] == Array(repeating: .needsFullAccount, count: 5))
        #expect(olderText[1] == Array(repeating: .offered, count: 5))
        #expect(olderText[2] == Array(repeating: .notYetKnown, count: 5))
        #expect(olderReaction == [.needsFullAccount, .needsFullAccount, .needsFullAccount])
        #expect(olderLeave == .offered)
        #expect(newerEvery.allSatisfy { $0 == Array(repeating: .offered, count: 7) })
        #expect(memberEvery.allSatisfy { $0 == Array(repeating: .offered, count: 7) })
        #expect(explained == [.sendInEncryptedRoom, .react, .sendAttachment])
    }
}
