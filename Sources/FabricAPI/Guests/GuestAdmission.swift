/// How a request may go out when the account's token is a guest's (`guest_access.md` "Client behaviour"; EI S12, ES
/// 1.2.7).
///
/// FabricAPI holds the module's list once, as data next to the generated operations, and the coordinator applies it to
/// every request that carries a guest token (ES 1.3.7): a listed operation goes with the token, an operation that needs
/// no token goes without one, and anything else is refused before it is sent.
///
/// ```swift
/// switch GuestAdmission.of(SetProfileField(userId: me, keyName: "avatar_url", content: body)) {
/// case .listed: attachToken()
/// case .anonymous: sendWithoutAuthorization()
/// case .refused: failWithGuestAccessForbidden()      // this one: only `displayname` is listed
/// }
/// ```
package enum GuestAdmission: Sendable, Equatable {
    /// On the module's list: sent with the guest's token.
    case listed
    /// Not on the list, and the operation needs no homeserver token (`AuthRequirement.none`, `.optionalToken` for a
    /// read, or `.identityToken`, which an identity server's scope carries and the guest's token never does): sent
    /// without the guest's token, as for someone who is not signed in.
    case anonymous
    /// Not on the list and needs a token: never sent for a guest.
    case refused
}

extension GuestAdmission {
    /// The admission of one request: by its operation, and for the two profile-field operations by the field the path
    /// names, since only `displayname` is listed. Applies the module's v1.19 list, every entry included.
    package static func of<E: Endpoint>(_ endpoint: E) -> GuestAdmission {
        of(operation: E.operation, auth: E.auth, effect: E.effect, profileField: ProfileFieldName.of(endpoint))
    }

    /// The admission of an operation known by its metadata (media downloads, whose request is not an `Endpoint`
    /// value): `profileField` is the field a profile-field operation names, `nil` for every other operation.
    package static func of(
        operation: OperationID, auth: AuthRequirement, effect: EffectClass, profileField: String?
    ) -> GuestAdmission {
        if GuestListedOperation.entry(for: operation, profileField: profileField) != nil {
            return .listed
        }
        switch (auth, effect) {
        case (.none, _), (.optionalToken, .read), (.identityToken, _): return .anonymous
        case (.optionalToken, .idempotentWrite), (.optionalToken, .nonIdempotentWrite), (.accessToken, _): return .refused
        }
    }

    /// Whether `operation` is on the list a server advertising `versions` gives guests: an entry the module added in a
    /// later version than the newest one the server advertises is not.
    package static func isListed(_ operation: GuestListedOperation, on versions: SupportedVersions) -> Bool {
        switch operation.since {
        case .always: true
        case .version(let version): versions.advertises(atLeast: version)
        }
    }
}

/// One entry of `guest_access.md`'s list (26 operations), with the version whose `added-in` marker added it.
///
/// `setDisplayName` and `deleteDisplayName` are the two profile-field operations with key `displayname`, the only
/// profile field the module lists; `peekEvents` is "`GET /events` as used for room previews" (the deprecated
/// `getEvents` on the same path is not listed), and `joinRoomById` is the only join form listed (never `joinRoom`,
/// `/join/{roomIdOrAlias}`).
package enum GuestListedOperation: Sendable, Hashable, CaseIterable {
    /// `GET /rooms/{roomId}/state`.
    case getRoomState
    /// `GET /rooms/{roomId}/context/{eventId}`.
    case getEventContext
    /// `GET /rooms/{roomId}/event/{eventId}`.
    case getOneRoomEvent
    /// `GET /rooms/{roomId}/state/{eventType}/{stateKey}`.
    case getRoomStateWithKey
    /// `GET /rooms/{roomId}/messages`.
    case getRoomEvents
    /// `GET /rooms/{roomId}/members` (v1.1).
    case getMembersByRoom
    /// `GET /rooms/{roomId}/initialSync`.
    case roomInitialSync
    /// `GET /sync`.
    case sync
    /// `GET /events` with `room_id`, the peeking form.
    case peekEvents
    /// `GET /_matrix/client/v1/media/download/{serverName}/{mediaId}` (v1.12).
    case getContentAuthed
    /// `GET /_matrix/client/v1/media/download/{serverName}/{mediaId}/{fileName}` (v1.12).
    case getContentOverrideNameAuthed
    /// `GET /_matrix/client/v1/media/thumbnail/{serverName}/{mediaId}` (v1.12).
    case getContentThumbnailAuthed
    /// `POST /rooms/{roomId}/join`.
    case joinRoomById
    /// `POST /rooms/{roomId}/leave`.
    case leaveRoom
    /// `PUT /rooms/{roomId}/send/{eventType}/{txnId}`.
    case sendMessage
    /// `PUT /rooms/{roomId}/state/{eventType}/{stateKey}` (v1.2).
    case setRoomStateWithKey
    /// `PUT /sendToDevice/{eventType}/{txnId}`.
    case sendToDevice
    /// `PUT /profile/{userId}/displayname`.
    case setDisplayName
    /// `DELETE /profile/{userId}/displayname` (v1.16).
    case deleteDisplayName
    /// `GET /devices`.
    case getDevices
    /// `GET /devices/{deviceId}`.
    case getDevice
    /// `PUT /devices/{deviceId}`.
    case updateDevice
    /// `GET /account/whoami` (v1.2).
    case getTokenOwner
    /// `POST /keys/upload`.
    case uploadKeys
    /// `POST /keys/query`.
    case queryKeys
    /// `POST /keys/claim`.
    case claimKeys

    /// The operation of the entry.
    package var operation: OperationID {
        switch self {
        case .getRoomState: .getRoomState
        case .getEventContext: .getEventContext
        case .getOneRoomEvent: .getOneRoomEvent
        case .getRoomStateWithKey: .getRoomStateWithKey
        case .getRoomEvents: .getRoomEvents
        case .getMembersByRoom: .getMembersByRoom
        case .roomInitialSync: .roomInitialSync
        case .sync: .sync
        case .peekEvents: .peekEvents
        case .getContentAuthed: .getContentAuthed
        case .getContentOverrideNameAuthed: .getContentOverrideNameAuthed
        case .getContentThumbnailAuthed: .getContentThumbnailAuthed
        case .joinRoomById: .joinRoomById
        case .leaveRoom: .leaveRoom
        case .sendMessage: .sendMessage
        case .setRoomStateWithKey: .setRoomStateWithKey
        case .sendToDevice: .sendToDevice
        case .setDisplayName: .setProfileField
        case .deleteDisplayName: .deleteProfileField
        case .getDevices: .getDevices
        case .getDevice: .getDevice
        case .updateDevice: .updateDevice
        case .getTokenOwner: .getTokenOwner
        case .uploadKeys: .uploadKeys
        case .queryKeys: .queryKeys
        case .claimKeys: .claimKeys
        }
    }

    /// The version whose `added-in` marker added the entry to the module.
    package var since: GuestListingVersion {
        switch self {
        case .getMembersByRoom: .version(MatrixVersion(major: 1, minor: 1))
        case .setRoomStateWithKey, .getTokenOwner: .version(MatrixVersion(major: 1, minor: 2))
        case .getContentAuthed, .getContentOverrideNameAuthed, .getContentThumbnailAuthed: .version(MatrixVersion(major: 1, minor: 12))
        case .deleteDisplayName: .version(MatrixVersion(major: 1, minor: 16))
        case .getRoomState, .getEventContext, .getOneRoomEvent, .getRoomStateWithKey, .getRoomEvents, .roomInitialSync, .sync,
            .peekEvents, .joinRoomById, .leaveRoom, .sendMessage, .sendToDevice, .setDisplayName, .getDevices, .getDevice,
            .updateDevice, .uploadKeys, .queryKeys, .claimKeys:
            .always
        }
    }

    /// The profile field the entry is limited to, for the two profile-field operations.
    package var profileField: String? {
        switch self {
        case .setDisplayName, .deleteDisplayName: ProfileFieldName.displayName
        case .getRoomState, .getEventContext, .getOneRoomEvent, .getRoomStateWithKey, .getRoomEvents, .getMembersByRoom,
            .roomInitialSync, .sync, .peekEvents, .getContentAuthed, .getContentOverrideNameAuthed, .getContentThumbnailAuthed,
            .joinRoomById, .leaveRoom, .sendMessage, .setRoomStateWithKey, .sendToDevice, .getDevices, .getDevice, .updateDevice,
            .getTokenOwner, .uploadKeys, .queryKeys, .claimKeys:
            nil
        }
    }

    /// The entry an operation (with the field a profile-field operation names) is, if it is listed.
    package static func entry(for operation: OperationID, profileField: String?) -> GuestListedOperation? {
        allCases.first { entry in entry.operation == operation && entry.profileField == profileField }
    }
}

/// Since which version a guest-list entry exists.
package enum GuestListingVersion: Sendable, Hashable {
    /// The entry carries no `added-in` marker: listed on every version.
    case always
    /// The entry's `added-in` marker.
    case version(MatrixVersion)
}

/// The profile field a profile-field operation names in its path (`{keyName}`), the one place the guest list depends
/// on a parameter.
package enum ProfileFieldName {
    /// `displayname`, the only field the module lists.
    package static let displayName = "displayname"

    /// The field `endpoint` names when it is `setProfileField` or `deleteProfileField`, `nil` otherwise.
    package static func of<E: Endpoint>(_ endpoint: E) -> String? {
        switch endpoint {
        case let set as SetProfileField: set.keyName
        case let delete as DeleteProfileField: delete.keyName
        default: nil
        }
    }
}
