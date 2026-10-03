package import FabricCore
package import FabricJSON

/// The typed content of an event, chosen by the event's type (spec `data/event-schemas`, DC 1.1).
///
/// Every `m.*` type Fabric models has a case; a type it does not model decodes as `Decoded.unrecognized`
/// and is kept verbatim. The case does not depend on where the event was found (timeline, state, account
/// data, ephemeral, to-device), because the spec gives each type one content shape. Content that fails a
/// type's required members decodes as `Decoded.malformed` with the exact bytes and the reason, never as a
/// guess.
///
/// ```swift
/// let document = try JSONDocument.parse(bytes)
/// let decoded = EventContent.decode(type: type, from: document.root)
/// ```
package enum EventContent: Sendable, Hashable {
    /// `m.room.message`.
    case message(RoomMessageContent)
    /// `m.sticker`.
    case sticker(StickerContent)
    /// `m.reaction`.
    case reaction(ReactionContent)
    /// `m.room.redaction`.
    case redaction(RedactionContent)
    /// `m.room.encrypted`, in a room or to a device.
    case encrypted(EncryptedEventContent)
    /// `m.call.invite`.
    case callInvite(CallInviteContent)
    /// `m.call.answer`.
    case callAnswer(CallAnswerContent)
    /// `m.call.candidates`.
    case callCandidates(CallCandidatesContent)
    /// `m.call.hangup`.
    case callHangup(CallHangupContent)
    /// `m.call.negotiate`.
    case callNegotiate(CallNegotiateContent)
    /// `m.call.reject`.
    case callReject(CallRejectContent)
    /// `m.call.select_answer`.
    case callSelectAnswer(CallSelectAnswerContent)
    /// `m.call.sdp_stream_metadata_changed`.
    case callStreamMetadataChanged(CallStreamMetadataChangedContent)
    /// `m.poll.start` or its unstable spelling.
    case pollStart(PollStartContent)
    /// `m.poll.response` or its unstable spelling.
    case pollResponse(PollResponseContent)
    /// `m.poll.end` or its unstable spelling.
    case pollEnd(PollEndContent)
    /// `m.room.name`.
    case roomName(RoomNameContent)
    /// `m.room.topic`.
    case roomTopic(RoomTopicContent)
    /// `m.room.avatar`.
    case roomAvatar(RoomAvatarContent)
    /// `m.room.canonical_alias`.
    case canonicalAlias(CanonicalAliasContent)
    /// `m.room.create`.
    case roomCreate(RoomCreateContent)
    /// `m.room.join_rules`.
    case joinRules(JoinRulesContent)
    /// `m.room.member`.
    case member(MemberContent)
    /// `m.room.history_visibility`.
    case historyVisibility(HistoryVisibilityContent)
    /// `m.room.guest_access`.
    case guestAccess(GuestAccessContent)
    /// `m.room.power_levels`.
    case powerLevels(PowerLevelsContent)
    /// `m.room.pinned_events`.
    case pinnedEvents(PinnedEventsContent)
    /// `m.room.server_acl`.
    case serverACL(ServerACLContent)
    /// `m.room.third_party_invite`.
    case thirdPartyInvite(ThirdPartyInviteContent)
    /// `m.room.tombstone`.
    case tombstone(TombstoneContent)
    /// `m.room.encryption`.
    case roomEncryption(RoomEncryptionContent)
    /// `m.room.image_pack`.
    case imagePack(ImagePackContent)
    /// `m.room.policy`.
    case roomPolicy(RoomPolicyContent)
    /// `m.policy.rule.user`, `m.policy.rule.room` or `m.policy.rule.server`.
    case policyRule(PolicyRuleTarget, PolicyRuleContent)
    /// `m.space.child`.
    case spaceChild(SpaceChildContent)
    /// `m.space.parent`.
    case spaceParent(SpaceParentContent)
    /// `m.direct`.
    case direct(DirectContent)
    /// `m.fully_read`.
    case fullyRead(FullyReadContent)
    /// `m.ignored_user_list`.
    case ignoredUserList(IgnoredUserListContent)
    /// `m.marked_unread`.
    case markedUnread(MarkedUnreadContent)
    /// `m.tag`.
    case tag(TagContent)
    /// `m.push_rules`.
    case pushRules(PushRulesContent)
    /// `m.receipt`.
    case receipt(ReceiptContent)
    /// `m.typing`.
    case typing(TypingContent)
    /// `m.presence`.
    case presence(PresenceContent)
    /// `m.recent_emoji`.
    case recentEmoji(RecentEmojiContent)
    /// `m.image_pack.rooms`.
    case imagePackRooms(ImagePackRoomsContent)
    /// `m.invite_permission_config`.
    case invitePermissionConfig(InvitePermissionConfigContent)
    /// `m.accepted_terms`.
    case acceptedTerms(AcceptedTermsContent)
    /// `m.identity_server`.
    case identityServer(IdentityServerContent)
    /// `m.key_backup`.
    case keyBackup(KeyBackupContent)
    /// `m.secret_storage.default_key`.
    case secretStorageDefaultKey(DefaultKeyContent)
    /// `m.secret_storage.key.<key id>`.
    case secretStorageKey(keyId: String, SecretStorageKeyDescription)
    /// A secret kept in account data: `m.cross_signing.*` and `m.megolm_backup.v1`.
    case encryptedSecret(SecretName, EncryptedSecretContent)
    /// `m.dummy`.
    case dummy(DummyContent)
    /// `m.room_key`.
    case roomKey(RoomKeyContent)
    /// `m.forwarded_room_key`.
    case forwardedRoomKey(ForwardedRoomKeyContent)
    /// `m.room_key.withheld`.
    case roomKeyWithheld(RoomKeyWithheldContent)
    /// `m.room_key_request`.
    case roomKeyRequest(RoomKeyRequestContent)
    /// `m.secret.request`.
    case secretRequest(SecretRequestContent)
    /// `m.secret.send`.
    case secretSend(SecretSendContent)
    /// `m.room_key_bundle`.
    case roomKeyBundle(RoomKeyBundleContent)
    /// `m.key.verification.*`, in a room or to a device.
    case verification(VerificationContent)

    /// Decodes the content of an event of `type`.
    ///
    /// An event type Fabric does not model throws `.unrecognized`, which `decode(type:from:)` turns into
    /// `Decoded.unrecognized`.
    package init(type: EventType, json: JSONView) throws(JSONDecodingError) {
        if let verification = VerificationEventType(wireValue: type.rawValue) {
            self = .verification(try VerificationContent(type: verification, json: json))
            return
        }
        if type.rawValue.hasPrefix(Self.secretStorageKeyPrefix) {
            let keyId = String(type.rawValue.dropFirst(Self.secretStorageKeyPrefix.count))
            self = .secretStorageKey(keyId: keyId, try SecretStorageKeyDescription(json: json))
            return
        }
        switch type.rawValue {
        case "m.room.message": self = .message(try RoomMessageContent(json: json))
        case "m.sticker": self = .sticker(try StickerContent(json: json))
        case "m.reaction": self = .reaction(try ReactionContent(json: json))
        case "m.room.redaction": self = .redaction(try RedactionContent(json: json))
        case "m.room.encrypted": self = .encrypted(try EncryptedEventContent(json: json))
        case "m.call.invite": self = .callInvite(try CallInviteContent(json: json))
        case "m.call.answer": self = .callAnswer(try CallAnswerContent(json: json))
        case "m.call.candidates": self = .callCandidates(try CallCandidatesContent(json: json))
        case "m.call.hangup": self = .callHangup(try CallHangupContent(json: json))
        case "m.call.negotiate": self = .callNegotiate(try CallNegotiateContent(json: json))
        case "m.call.reject": self = .callReject(try CallRejectContent(json: json))
        case "m.call.select_answer": self = .callSelectAnswer(try CallSelectAnswerContent(json: json))
        case "m.call.sdp_stream_metadata_changed":
            self = .callStreamMetadataChanged(try CallStreamMetadataChangedContent(json: json))
        case "m.poll.start", "org.matrix.msc3381.poll.start": self = .pollStart(try PollStartContent(json: json))
        case "m.poll.response", "org.matrix.msc3381.poll.response":
            self = .pollResponse(try PollResponseContent(json: json))
        case "m.poll.end", "org.matrix.msc3381.poll.end": self = .pollEnd(try PollEndContent(json: json))
        case "m.room.name": self = .roomName(try RoomNameContent(json: json))
        case "m.room.topic": self = .roomTopic(try RoomTopicContent(json: json))
        case "m.room.avatar": self = .roomAvatar(try RoomAvatarContent(json: json))
        case "m.room.canonical_alias": self = .canonicalAlias(try CanonicalAliasContent(json: json))
        case "m.room.create": self = .roomCreate(try RoomCreateContent(json: json))
        case "m.room.join_rules": self = .joinRules(try JoinRulesContent(json: json))
        case "m.room.member": self = .member(try MemberContent(json: json))
        case "m.room.history_visibility": self = .historyVisibility(try HistoryVisibilityContent(json: json))
        case "m.room.guest_access": self = .guestAccess(try GuestAccessContent(json: json))
        case "m.room.power_levels": self = .powerLevels(try PowerLevelsContent(json: json))
        case "m.room.pinned_events": self = .pinnedEvents(try PinnedEventsContent(json: json))
        case "m.room.server_acl": self = .serverACL(try ServerACLContent(json: json))
        case "m.room.third_party_invite": self = .thirdPartyInvite(try ThirdPartyInviteContent(json: json))
        case "m.room.tombstone": self = .tombstone(try TombstoneContent(json: json))
        case "m.room.encryption": self = .roomEncryption(try RoomEncryptionContent(json: json))
        case "m.room.image_pack": self = .imagePack(try ImagePackContent(json: json))
        case "m.room.policy": self = .roomPolicy(try RoomPolicyContent(json: json))
        case "m.policy.rule.user": self = .policyRule(.user, try PolicyRuleContent(json: json))
        case "m.policy.rule.room": self = .policyRule(.room, try PolicyRuleContent(json: json))
        case "m.policy.rule.server": self = .policyRule(.server, try PolicyRuleContent(json: json))
        case "m.space.child": self = .spaceChild(try SpaceChildContent(json: json))
        case "m.space.parent": self = .spaceParent(try SpaceParentContent(json: json))
        case "m.direct": self = .direct(try DirectContent(json: json))
        case "m.fully_read": self = .fullyRead(try FullyReadContent(json: json))
        case "m.ignored_user_list": self = .ignoredUserList(try IgnoredUserListContent(json: json))
        case "m.marked_unread": self = .markedUnread(try MarkedUnreadContent(json: json))
        case "m.tag": self = .tag(try TagContent(json: json))
        case "m.push_rules": self = .pushRules(try PushRulesContent(json: json))
        case "m.receipt", "m.receipt.private": self = .receipt(try ReceiptContent(json: json))
        case "m.typing": self = .typing(try TypingContent(json: json))
        case "m.presence": self = .presence(try PresenceContent(json: json))
        case "m.recent_emoji": self = .recentEmoji(try RecentEmojiContent(json: json))
        case "m.image_pack.rooms": self = .imagePackRooms(try ImagePackRoomsContent(json: json))
        case "m.invite_permission_config": self = .invitePermissionConfig(try InvitePermissionConfigContent(json: json))
        case "m.accepted_terms": self = .acceptedTerms(try AcceptedTermsContent(json: json))
        case "m.identity_server": self = .identityServer(try IdentityServerContent(json: json))
        case "m.key_backup": self = .keyBackup(try KeyBackupContent(json: json))
        case "m.secret_storage.default_key": self = .secretStorageDefaultKey(try DefaultKeyContent(json: json))
        case "m.cross_signing.master":
            self = .encryptedSecret(.crossSigningMaster, try EncryptedSecretContent(json: json))
        case "m.cross_signing.self_signing":
            self = .encryptedSecret(.crossSigningSelfSigning, try EncryptedSecretContent(json: json))
        case "m.cross_signing.user_signing":
            self = .encryptedSecret(.crossSigningUserSigning, try EncryptedSecretContent(json: json))
        case "m.megolm_backup.v1": self = .encryptedSecret(.megolmBackupV1, try EncryptedSecretContent(json: json))
        case "m.dummy": self = .dummy(try DummyContent(json: json))
        case "m.room_key": self = .roomKey(try RoomKeyContent(json: json))
        case "m.forwarded_room_key": self = .forwardedRoomKey(try ForwardedRoomKeyContent(json: json))
        case "m.room_key.withheld": self = .roomKeyWithheld(try RoomKeyWithheldContent(json: json))
        case "m.room_key_request": self = .roomKeyRequest(try RoomKeyRequestContent(json: json))
        case "m.secret.request": self = .secretRequest(try SecretRequestContent(json: json))
        case "m.secret.send": self = .secretSend(try SecretSendContent(json: json))
        case "m.room_key_bundle": self = .roomKeyBundle(try RoomKeyBundleContent(json: json))
        default: throw JSONDecodingError(.unrecognized)
        }
    }

    /// Decodes the content of an event of `type` as a per-item result: a modelled type that fails its
    /// required members is `.malformed`, an unmodelled type is `.unrecognized`, and both keep the bytes.
    package static func decode(type: EventType, from view: JSONView) -> Decoded<EventContent> {
        do {
            return .valid(try EventContent(type: type, json: view), view.raw)
        } catch {
            switch error.failure {
            case .unrecognized:
                return .unrecognized(view.raw)
            case .missingKey, .typeMismatch, .invalidNumber, .numberOutOfRange, .depthLimitExceeded, .constraint:
                return .malformed(view.raw, error)
            }
        }
    }

    /// The prefix of the event type of a secret-storage key description.
    private static let secretStorageKeyPrefix = "m.secret_storage.key."

    /// Encodes the content as JSON, in the spelling it was decoded from.
    package func jsonValue() -> JSONValue {
        switch self {
        case .message(let content): content.jsonValue()
        case .sticker(let content): content.jsonValue()
        case .reaction(let content): content.jsonValue()
        case .redaction(let content): content.jsonValue()
        case .encrypted(let content): content.jsonValue()
        case .callInvite(let content): content.jsonValue()
        case .callAnswer(let content): content.jsonValue()
        case .callCandidates(let content): content.jsonValue()
        case .callHangup(let content): content.jsonValue()
        case .callNegotiate(let content): content.jsonValue()
        case .callReject(let content): content.jsonValue()
        case .callSelectAnswer(let content): content.jsonValue()
        case .callStreamMetadataChanged(let content): content.jsonValue()
        case .pollStart(let content): content.jsonValue()
        case .pollResponse(let content): content.jsonValue()
        case .pollEnd(let content): content.jsonValue()
        case .roomName(let content): content.jsonValue()
        case .roomTopic(let content): content.jsonValue()
        case .roomAvatar(let content): content.jsonValue()
        case .canonicalAlias(let content): content.jsonValue()
        case .roomCreate(let content): content.jsonValue()
        case .joinRules(let content): content.jsonValue()
        case .member(let content): content.jsonValue()
        case .historyVisibility(let content): content.jsonValue()
        case .guestAccess(let content): content.jsonValue()
        case .powerLevels(let content): content.jsonValue()
        case .pinnedEvents(let content): content.jsonValue()
        case .serverACL(let content): content.jsonValue()
        case .thirdPartyInvite(let content): content.jsonValue()
        case .tombstone(let content): content.jsonValue()
        case .roomEncryption(let content): content.jsonValue()
        case .imagePack(let content): content.jsonValue()
        case .roomPolicy(let content): content.jsonValue()
        case .policyRule(_, let content): content.jsonValue()
        case .spaceChild(let content): content.jsonValue()
        case .spaceParent(let content): content.jsonValue()
        case .direct(let content): content.jsonValue()
        case .fullyRead(let content): content.jsonValue()
        case .ignoredUserList(let content): content.jsonValue()
        case .markedUnread(let content): content.jsonValue()
        case .tag(let content): content.jsonValue()
        case .pushRules(let content): content.jsonValue()
        case .receipt(let content): content.jsonValue()
        case .typing(let content): content.jsonValue()
        case .presence(let content): content.jsonValue()
        case .recentEmoji(let content): content.jsonValue()
        case .imagePackRooms(let content): content.jsonValue()
        case .invitePermissionConfig(let content): content.jsonValue()
        case .acceptedTerms(let content): content.jsonValue()
        case .identityServer(let content): content.jsonValue()
        case .keyBackup(let content): content.jsonValue()
        case .secretStorageDefaultKey(let content): content.jsonValue()
        case .secretStorageKey(_, let content): content.jsonValue()
        case .encryptedSecret(_, let content): content.jsonValue()
        case .dummy(let content): content.jsonValue()
        case .roomKey(let content): content.jsonValue()
        case .forwardedRoomKey(let content): content.jsonValue()
        case .roomKeyWithheld(let content): content.jsonValue()
        case .roomKeyRequest(let content): content.jsonValue()
        case .secretRequest(let content): content.jsonValue()
        case .secretSend(let content): content.jsonValue()
        case .roomKeyBundle(let content): content.jsonValue()
        case .verification(let content): content.jsonValue()
        }
    }
}
