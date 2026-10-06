import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import Testing

/// The rotation triggers of EI 1.19, each fired between a send's `prepareShares` and its `encrypt`.
enum RotationTriggerCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Another send's encryption reaches the room's one-message limit.
    case messageLimit
    /// Eight days pass on the homeserver clock, with nothing else touching the room.
    case periodElapsed
    /// The identity gate's boot-session transaction marks every session retiring.
    case bootSessionChange
    /// Bob leaves, as the batch's membership step reports it.
    case memberLeft
    /// Carol's invite arrives in a limited timeline.
    case limitedNonJoin
    /// Bob's phone disappears from his list, as an applied `/keys/query` records it.
    case deviceDeleted
    /// Bob publishes an identity that did not sign his phone.
    case newlyExcludedByPolicy
    /// The history visibility becomes `joined`.
    case historyVisibilityChanged

    /// The case's name in test reports.
    var testDescription: String { rawValue }

    /// The room's encryption parameters for the case.
    var parameters: RoomEncryptionParameters {
        switch self {
        case .messageLimit:
            RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .declared(1))
        case .periodElapsed, .bootSessionChange, .memberLeft, .limitedNonJoin, .deviceDeleted, .newlyExcludedByPolicy,
            .historyVisibilityChanged:
            .megolm
        }
    }

    /// The messages the held session encrypted before its send's `encrypt`: the message-limit case spends the one
    /// message the room allows on another send.
    var messagesBeforeHeld: Int64 {
        switch self {
        case .messageLimit: 1
        case .periodElapsed, .bootSessionChange, .memberLeft, .limitedNonJoin, .deviceDeleted, .newlyExcludedByPolicy,
            .historyVisibilityChanged:
            0
        }
    }

    /// Fires the trigger in `room` of `unit`, whose prepared session is `prepared`, for `member` and `device`.
    func fire(on unit: EncryptionUnit, room: RoomId, prepared: OutboundSessionRef, member: UserId, device: DeviceId) async throws {
        switch self {
        case .messageLimit:
            let other = try await unit.preparedSession(room, send: IntentID.random())
            _ = try await unit.encrypt(try OutgoingContent.text("from the call lane"), in: room, with: other)
        case .periodElapsed:
            unit.clock.advance(by: .seconds(8 * 24 * 3_600))
        case .bootSessionChange:
            try await unit.markAllRetiring()
        case .memberLeft:
            unit.facts.update(room) { $0.recipients = .known(ShareRecipients(joined: [unit.user], invited: [])) }
            try await unit.applyMembership(
                MembershipChanges(
                    encryption: .encrypted, transitions: [MembershipTransition(user: member, before: .present(.join), after: .present(.leave))],
                    timeline: .continuous),
                room: room)
        case .limitedNonJoin:
            try await unit.applyMembership(
                MembershipChanges(
                    encryption: .encrypted,
                    transitions: [MembershipTransition(user: try UserId("@carol:fabric.test"), before: .absent, after: .present(.invite))],
                    timeline: .limited),
                room: room)
        case .deviceDeleted:
            try await unit.deleteDevice(device, of: member)
        case .newlyExcludedByPolicy:
            try await unit.publishIdentity(of: member)
        case .historyVisibilityChanged:
            unit.facts.update(room) { $0.visibility = .known(.joined) }
        }
    }
}

/// The four encryption states of a room and the decision each yields for message events.
enum RoomStateCase: String, CaseIterable, Sendable {
    /// Never seen.
    case unknown
    /// Confirmed unencrypted.
    case unencrypted
    /// Megolm.
    case megolm
    /// An algorithm Fabric does not implement.
    case unsupported

    /// The room fact.
    var fact: RoomEncryptionFact {
        switch self {
        case .unknown: .unknown
        case .unencrypted: .unencrypted(confirmedBy: Self.confirmation)
        case .megolm: .encrypted(.megolm, downgrade: .none)
        case .unsupported:
            .encrypted(
                RoomEncryptionParameters(algorithm: .unknown("org.example.cipher"), period: .specDefault, messages: .specDefault),
                downgrade: .none)
        }
    }

    /// The decision every message type gets.
    var expected: EncryptionDecision {
        switch self {
        case .unknown: .awaitState(.encryptionState)
        case .unencrypted: .plaintext(confirmedBy: Self.confirmation)
        case .megolm:
            .encrypt(MegolmSettings(limits: RotationLimits(period: .specDefault, messages: .specDefault), downgrade: .none))
        case .unsupported: .refuse(.unsupportedAlgorithm("org.example.cipher"))
        }
    }

    /// The confirmation of the unencrypted room.
    private static let confirmation = PlaintextConfirmation(
        evidence: .completeSnapshot, commit: (try? CommitSeq(3)) ?? CommitSeq.zeroForTests)
}

/// A room in one of the four encryption states.
struct StateRoom: Sendable {
    /// The state.
    let state: RoomStateCase
    /// The room.
    let room: RoomId
}

/// Content builders for the tests.
extension OutgoingContent {
    /// An `m.room.message` text.
    static func text(_ body: String) throws -> OutgoingContent {
        try make("m.room.message", ["msgtype": "m.text", "body": .string(body)])
    }

    /// One content of every type the decision covers.
    static func everyType() throws -> [OutgoingContent] {
        let target: JSONValue = "$target:fabric.test"
        return [
            try text("plain text"),
            try make("m.room.message", ["msgtype": "m.image", "body": "photo.png", "url": "mxc://fabric.test/photo"]),
            try make("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": target, "key": "👍"]]),
            try make(
                "m.room.message",
                [
                    "msgtype": "m.text", "body": "* edited", "m.new_content": ["msgtype": "m.text", "body": "edited"],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": target],
                ]),
            try make(
                "m.room.message", ["msgtype": "m.text", "body": "a reply", "m.relates_to": ["m.in_reply_to": ["event_id": target]]]),
            try make(
                "m.call.invite",
                ["call_id": "c1", "lifetime": 60_000, "version": "1", "party_id": "p1", "offer": ["type": "offer", "sdp": "v=0"]]),
            try make(
                "m.room.message",
                [
                    "msgtype": "m.key.verification.request", "body": "verification", "from_device": "ALICEDEVICE",
                    "methods": ["m.sas.v1"], "to": "@bob:fabric.test",
                ]),
            try make("m.sticker", ["body": "sticker", "url": "mxc://fabric.test/sticker", "info": ["mimetype": "image/png"]]),
            try make(
                "m.poll.start",
                ["m.poll": ["question": ["m.text": [["body": "Lunch?"]]], "answers": [["m.id": "a", "m.text": [["body": "Yes"]]]]]]),
        ]
    }

    /// A content of `type` from a JSON object literal.
    static func make(_ type: String, _ content: JSONValue) throws -> OutgoingContent {
        guard case .object(let object) = content else {
            throw ContentBuildError.notAnObject
        }
        return OutgoingContent(eventType: try EventType(type), content: object)
    }

    /// The Megolm plaintext payload `encrypt` builds for this content in `room`.
    func payload(in room: RoomId) -> JSONValue {
        ["type": eventType.jsonValue(), "content": .object(content), "room_id": room.jsonValue()]
    }
}

/// The cleartext relation of an `m.room.encrypted` content.
extension JSONValue {
    /// `m.relates_to`, when the content carries one.
    var relation: JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object["m.relates_to"]
    }
}

/// Why a test content could not be built.
enum ContentBuildError: Error {
    /// The literal was not an object.
    case notAnObject
}

/// A commit sequence for fixtures.
extension CommitSeq {
    /// The first commit, for fixtures whose `try` cannot fail.
    static var zeroForTests: CommitSeq {
        guard let zero = try? CommitSeq(0) else {
            preconditionFailure("0 is a valid commit")
        }
        return zero
    }
}

/// One plaintext to-device message as the tests compare it.
struct PlaintextTarget: Sendable, Equatable {
    /// The user.
    let user: UserId
    /// The device ID or `*`.
    let target: String
    /// The withheld code of the content.
    let code: String
}

/// What a queued to-device message carries.
extension ToDeviceMessage {
    /// The targets and codes of a plaintext withheld notice.
    var plaintextTargets: [PlaintextTarget]? {
        guard case .plaintext(let type, let messages) = self, type.rawValue == "m.room_key.withheld" else {
            return nil
        }
        return messages.map { message in
            let code: String =
                switch message.content {
                case .object(let object):
                    if case .string(let value) = object["code"] ?? .null { value } else { "" }
                case .null, .bool, .number, .string, .array:
                    ""
                }
            return PlaintextTarget(user: message.user, target: Self.target(of: message), code: code)
        }
    }

    /// The `session_key` of an `m.room_key` message.
    var roomKey: String? {
        guard case .encrypted(let type, .object(let content), _) = self, type.rawValue == "m.room_key",
            case .string(let key) = content["session_key"] ?? .null
        else {
            return nil
        }
        return key
    }

    /// The device part of a message's address.
    private static func target(of message: PlaintextToDevice) -> String {
        switch message.target {
        case .device(let device): device.rawValue
        case .allDevices: "*"
        }
    }
}
