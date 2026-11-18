internal import FabricCore
package import FabricJSON
internal import FabricStore
internal import FabricSync
internal import FabricVoIP

/// The sealed form of a presentation request (`notify_presented.payload`, PN 1.7.10): a versioned JSON object
/// whose enums are tagged arrays (`["message", room, sender, preview]`), so every case round-trips and an
/// unknown tag fails to decode instead of reading as a default.
///
/// User text is read out of its wrapper only by `UserText.payloadValue` below, which puts it into the payload the
/// writer seals (this file is on the reveal allowlist, BB 7.3).
extension PresentationRequest: JSONCodable {
    /// The payload format written by this build.
    static let formatVersion: Int64 = 1

    /// Decodes a sealed payload.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard try json.member("v").int64() == Self.formatVersion else {
            throw PayloadJSON.violation("version")
        }
        let groupView = try json.member("group")
        let account = try groupView.decode(AccountKey.self, at: "account")
        self.init(
            identifier: try json.decode(NotificationIdentifier.self, at: "identifier"),
            group: NotificationGroup(
                account: account, room: try PayloadJSON.room(groupView["room"]), threadRoot: try PayloadJSON.event(groupView["thread"])),
            category: try PayloadJSON.enumerated(NotificationCategory.self, json.member("category")),
            text: try NotificationText(payload: json.member("text")),
            sound: try PayloadJSON.enumerated(NotificationSound.self, json.member("sound")),
            interruption: try PayloadJSON.enumerated(Interruption.self, json.member("interruption")),
            destination: try NotificationDestination(payload: json.member("destination")),
            relevance: try PayloadJSON.enumerated(NotificationRelevanceScore.self, json.member("relevance")))
    }

    /// Encodes the payload.
    package func jsonValue() -> JSONValue {
        let group = JSONObject(
            members: [
                JSONObject.Member(key: "account", value: group.account.jsonValue()),
                group.room.map { JSONObject.Member(key: "room", value: .number(JSONNumber($0.value))) },
                group.threadRoot.map { JSONObject.Member(key: "thread", value: .number(JSONNumber($0.value))) },
            ].compactMap { $0 })
        return [
            "v": .number(JSONNumber(Self.formatVersion)), "identifier": identifier.jsonValue(), "group": .object(group),
            "category": .string(category.rawValue), "text": text.payloadValue, "sound": .string(sound.rawValue),
            "interruption": .string(interruption.rawValue), "destination": destination.payloadValue, "relevance": .string(relevance.rawValue),
        ]
    }
}

/// Tagged-array coding of the text.
extension NotificationText {
    /// The tagged array.
    var payloadValue: JSONValue {
        switch self {
        case .message(let room, let sender, let preview): ["message", room.payloadValue, sender.payloadValue, preview.payloadValue]
        case .messageViaOtherUsersDevice(let room, let sender, let owner, let preview):
            [
                "messageViaOtherUsersDevice", room.payloadValue, sender.payloadValue, owner.label.payloadValue, owner.user.jsonValue(),
                preview.payloadValue,
            ]
        case .messageFromUnverifiedDevice(let room, let sender): ["messageFromUnverifiedDevice", room.payloadValue, sender.payloadValue]
        case .messageNotEncrypted(let room, let sender, let preview): ["messageNotEncrypted", room.payloadValue, sender.payloadValue, preview.payloadValue]
        case .newMessage(let room, let sender): ["newMessage", room.payloadValue, sender.payloadValue]
        case .invite(let room, let inviter): ["invite", room.payloadValue, inviter.payloadValue]
        case .incomingCall(let room, let caller, let media): ["incomingCall", room.payloadValue, caller.payloadValue, PayloadJSON.media(media)]
        case .callWaiting(let room, let caller, let media): ["callWaiting", room.payloadValue, caller.payloadValue, PayloadJSON.media(media)]
        case .missedCall(let room, let caller, let media): ["missedCall", room.payloadValue, caller.payloadValue, PayloadJSON.media(media)]
        case .unsupportedCall(let room, let caller): ["unsupportedCall", room.payloadValue, caller.payloadValue]
        case .summary(let room, let count):
            [
                "summary", room.payloadValue, .number(JSONNumber(count.messages)), .number(JSONNumber(count.mentions)),
                .number(JSONNumber(count.more.rawValue)),
            ]
        case .activity(let account): ["activity", account.user.jsonValue()]
        case .verificationRequest(let account, let requester, let supportedMethod):
            ["verificationRequest", account.user.jsonValue(), requester.payloadValue, .bool(supportedMethod)]
        case .responseNotSent(let room, let reason): ["responseNotSent", room.payloadValue, .string(reason.rawValue)]
        case .quarantinedActivity(let room): ["quarantinedActivity", room.payloadValue]
        }
    }

    /// Decodes the tagged array.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let parts = try PayloadJSON.tagged(json)
        switch (parts.tag, parts.values.count) {
        case ("message", 3):
            self = .message(
                room: try RoomLabel(payload: parts.values[0]), sender: try SenderLabel(payload: parts.values[1]),
                preview: try MessagePreview(payload: parts.values[2]))
        case ("messageViaOtherUsersDevice", 5):
            self = .messageViaOtherUsersDevice(
                room: try RoomLabel(payload: parts.values[0]), sender: try SenderLabel(payload: parts.values[1]),
                owner: SessionOwner(label: try SenderLabel(payload: parts.values[2]), user: try parts.values[3].decode(UserId.self)),
                preview: try MessagePreview(payload: parts.values[4]))
        case ("messageNotEncrypted", 3):
            self = .messageNotEncrypted(
                room: try RoomLabel(payload: parts.values[0]), sender: try SenderLabel(payload: parts.values[1]),
                preview: try MessagePreview(payload: parts.values[2]))
        case ("messageFromUnverifiedDevice", 2):
            self = .messageFromUnverifiedDevice(room: try RoomLabel(payload: parts.values[0]), sender: try SenderLabel(payload: parts.values[1]))
        case ("newMessage", 2):
            self = .newMessage(room: try RoomLabel(payload: parts.values[0]), sender: try SenderLabel(payload: parts.values[1]))
        case ("invite", 2):
            self = .invite(room: try RoomLabel(payload: parts.values[0]), inviter: try SenderLabel(payload: parts.values[1]))
        case ("incomingCall", 3), ("callWaiting", 3), ("missedCall", 3):
            let room = try RoomLabel(payload: parts.values[0])
            let caller = try SenderLabel(payload: parts.values[1])
            let media = try PayloadJSON.media(parts.values[2])
            switch parts.tag {
            case "incomingCall": self = .incomingCall(room: room, caller: caller, media: media)
            case "callWaiting": self = .callWaiting(room: room, caller: caller, media: media)
            default: self = .missedCall(room: room, caller: caller, media: media)
            }
        case ("unsupportedCall", 2):
            self = .unsupportedCall(room: try RoomLabel(payload: parts.values[0]), caller: try SenderLabel(payload: parts.values[1]))
        case ("summary", 4):
            guard let more = MoreMessages(rawValue: try parts.values[3].int64()) else {
                throw PayloadJSON.violation("summaryMore")
            }
            self = .summary(
                room: try RoomLabel(payload: parts.values[0]),
                count: SummaryCount(
                    messages: Int(clamping: try parts.values[1].int64()), mentions: Int(clamping: try parts.values[2].int64()), more: more))
        case ("activity", 1):
            self = .activity(AccountLabel(user: try parts.values[0].decode(UserId.self)))
        case ("verificationRequest", 2):
            self = .verificationRequest(
                account: AccountLabel(user: try parts.values[0].decode(UserId.self)), requester: try VerificationRequester(payload: parts.values[1]),
                supportedMethod: true)
        case ("verificationRequest", 3):
            self = .verificationRequest(
                account: AccountLabel(user: try parts.values[0].decode(UserId.self)), requester: try VerificationRequester(payload: parts.values[1]),
                supportedMethod: try parts.values[2].bool())
        case ("responseNotSent", 2):
            self = .responseNotSent(
                room: try RoomLabel(payload: parts.values[0]), reason: try PayloadJSON.enumerated(NotSentReason.self, parts.values[1]))
        case ("quarantinedActivity", 1):
            self = .quarantinedActivity(room: try RoomLabel(payload: parts.values[0]))
        default:
            throw PayloadJSON.violation("text")
        }
    }
}

/// Tagged-array coding of room labels.
extension RoomLabel {
    /// The tagged array of the display name.
    var payloadValue: JSONValue {
        switch name {
        case .named(let text): ["named", text.payloadValue]
        case .alias(let alias): ["alias", alias.jsonValue()]
        case .heroes(let names, let others): ["heroes", .array(names.map(\.payloadValue)), .number(JSONNumber(others))]
        case .empty(let former): ["empty", .array(former.map(\.payloadValue))]
        case .invitedBy(let inviter): ["invitedBy", inviter.payloadValue]
        case .roomId(let room): ["roomId", room.jsonValue()]
        }
    }

    /// Decodes the tagged array.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let parts = try PayloadJSON.tagged(json)
        switch (parts.tag, parts.values.count) {
        case ("named", 1): self.init(.named(try parts.values[0].decode(UserText.self)))
        case ("alias", 1): self.init(.alias(try parts.values[0].decode(RoomAlias.self)))
        case ("heroes", 2):
            let names = try parts.values[0].elements().map { view throws(JSONDecodingError) in try view.decode(UserText.self) }
            self.init(.heroes(names, others: Int(clamping: try parts.values[1].int64())))
        case ("empty", 1):
            self.init(.empty(formerMembers: try parts.values[0].elements().map { view throws(JSONDecodingError) in try view.decode(UserText.self) }))
        case ("invitedBy", 1): self.init(.invitedBy(try parts.values[0].decode(UserText.self)))
        case ("roomId", 1): self.init(.roomId(try parts.values[0].decode(RoomId.self)))
        default: throw PayloadJSON.violation("roomLabel")
        }
    }
}

/// Tagged-array coding of sender labels.
extension SenderLabel {
    /// The tagged array.
    var payloadValue: JSONValue {
        switch self {
        case .name(let name): ["name", name.payloadValue]
        case .userId(let user): ["userId", user.jsonValue()]
        }
    }

    /// Decodes the tagged array.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let parts = try PayloadJSON.tagged(json)
        switch (parts.tag, parts.values.count) {
        case ("name", 1): self = .name(try parts.values[0].decode(UserText.self))
        case ("userId", 1): self = .userId(try parts.values[0].decode(UserId.self))
        default: throw PayloadJSON.violation("senderLabel")
        }
    }
}

/// Tagged-array coding of previews.
extension MessagePreview {
    /// The tagged array.
    var payloadValue: JSONValue {
        switch self {
        case .text(let text): ["text", text.payloadValue]
        case .emote(let text): ["emote", text.payloadValue]
        case .media(let kind): ["media", .string(kind.rawValue)]
        case .file(let name): ["file", name.name.payloadValue]
        case .poll(let question): ["poll", question.payloadValue]
        case .hidden: ["hidden"]
        }
    }

    /// Decodes the tagged array.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let parts = try PayloadJSON.tagged(json)
        switch (parts.tag, parts.values.count) {
        case ("text", 1): self = .text(try parts.values[0].decode(UserText.self))
        case ("emote", 1): self = .emote(try parts.values[0].decode(UserText.self))
        case ("media", 1): self = .media(try PayloadJSON.enumerated(MediaKind.self, parts.values[0]))
        case ("file", 1): self = .file(SafeFileName(sanitised: try parts.values[0].decode(UserText.self)))
        case ("poll", 1): self = .poll(try parts.values[0].decode(UserText.self))
        case ("hidden", 0): self = .hidden
        default: throw PayloadJSON.violation("preview")
        }
    }
}

/// Tagged-array coding of verification requesters.
extension VerificationRequester {
    /// The tagged array.
    var payloadValue: JSONValue {
        switch self {
        case .ownDevice(let device): ["ownDevice", device.jsonValue()]
        case .user(let sender): ["user", sender.payloadValue]
        }
    }

    /// Decodes the tagged array.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let parts = try PayloadJSON.tagged(json)
        switch (parts.tag, parts.values.count) {
        case ("ownDevice", 1): self = .ownDevice(try parts.values[0].decode(DeviceId.self))
        case ("user", 1): self = .user(try SenderLabel(payload: parts.values[0]))
        default: throw PayloadJSON.violation("requester")
        }
    }
}

/// Coding of destinations.
extension NotificationDestination {
    /// `{account, target}` with a tagged target.
    var payloadValue: JSONValue {
        let target: JSONValue =
            switch target {
            case .room(let room): ["room", .number(JSONNumber(room.value))]
            case .event(let room, let event, let root):
                ["event", .number(JSONNumber(room.value)), .number(JSONNumber(event.value)), root.map { .number(JSONNumber($0.value)) } ?? .null]
            case .call(let room, let invite): ["call", .number(JSONNumber(room.value)), .number(JSONNumber(invite.value))]
            case .callBack(let room): ["callBack", .number(JSONNumber(room.value))]
            case .verification(let digest): ["verification", .string(digest.hex)]
            case .account: ["account"]
            }
        return ["account": account.jsonValue(), "target": target]
    }

    /// Decodes `{account, target}`.
    init(payload json: JSONView) throws(JSONDecodingError) {
        let account = try json.decode(AccountKey.self, at: "account")
        let parts = try PayloadJSON.tagged(json.member("target"))
        let target: DestinationTarget
        switch (parts.tag, parts.values.count) {
        case ("room", 1):
            target = .room(try PayloadJSON.requiredRoom(parts.values[0]))
        case ("event", 3):
            target = .event(
                room: try PayloadJSON.requiredRoom(parts.values[0]), event: try PayloadJSON.requiredEvent(parts.values[1]),
                threadRoot: parts.values[2].isNull ? nil : try PayloadJSON.requiredEvent(parts.values[2]))
        case ("call", 2):
            target = .call(room: try PayloadJSON.requiredRoom(parts.values[0]), invite: try PayloadJSON.requiredEvent(parts.values[1]))
        case ("callBack", 1):
            target = .callBack(room: try PayloadJSON.requiredRoom(parts.values[0]))
        case ("verification", 1):
            guard let digest = try? AlertKeyDigest(hex: try parts.values[0].string()) else {
                throw PayloadJSON.violation("verificationDigest")
            }
            target = .verification(digest)
        case ("account", 0):
            target = .account
        default:
            throw PayloadJSON.violation("destination")
        }
        self.init(account: account, target: target)
    }
}

/// The helpers of the payload coding.
enum PayloadJSON {
    /// The tag and the values of a tagged array.
    struct Tagged {
        /// The first element.
        let tag: String
        /// The rest.
        let values: [JSONView]
    }

    /// Splits a tagged array.
    static func tagged(_ json: JSONView) throws(JSONDecodingError) -> Tagged {
        let elements = try json.elements()
        guard let first = elements.first else {
            throw violation("tag")
        }
        return Tagged(tag: try first.string(), values: Array(elements.dropFirst()))
    }

    /// A string-backed enum.
    static func enumerated<Value: RawRepresentable>(_ type: Value.Type, _ json: JSONView) throws(JSONDecodingError) -> Value
    where Value.RawValue == String {
        guard let value = Value(rawValue: try json.string()) else {
            throw violation(String(describing: type))
        }
        return value
    }

    /// The call media's string.
    static func media(_ media: CallMedia) -> JSONValue {
        switch media {
        case .voice: "voice"
        case .video: "video"
        }
    }

    /// Decodes call media.
    static func media(_ json: JSONView) throws(JSONDecodingError) -> CallMedia {
        switch try json.string() {
        case "voice": return .voice
        case "video": return .video
        default: throw violation("callMedia")
        }
    }

    /// An optional room nid.
    static func room(_ json: JSONView?) throws(JSONDecodingError) -> RoomNid? {
        try json.map { view throws(JSONDecodingError) in try requiredRoom(view) }
    }

    /// An optional event nid.
    static func event(_ json: JSONView?) throws(JSONDecodingError) -> EventNid? {
        try json.map { view throws(JSONDecodingError) in try requiredEvent(view) }
    }

    /// A room nid.
    static func requiredRoom(_ json: JSONView) throws(JSONDecodingError) -> RoomNid {
        guard let room = try? RoomNid(try json.int64()) else {
            throw violation("roomNid")
        }
        return room
    }

    /// An event nid.
    static func requiredEvent(_ json: JSONView) throws(JSONDecodingError) -> EventNid {
        guard let event = try? EventNid(try json.int64()) else {
            throw violation("eventNid")
        }
        return event
    }

    /// A violation of the payload format's rule `name`.
    static func violation(_ name: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "notify.payload.\(name)")))
    }
}

/// The payload's one reader of user text.
extension UserText {
    /// The text as a JSON string, the encoding `UserText(json:)` decodes.
    fileprivate var payloadValue: JSONValue {
        .string(revealForDisplay())
    }
}
