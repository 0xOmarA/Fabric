import FabricCore
import FabricJSON

/// End-to-end keys, to-device messages and account data, with the rules FakeServerModelInteropTests checks against
/// tuwunel.
///
/// - `POST /keys/upload` stores the device keys as uploaded (a device-list change of the user), adds one-time keys
///   whose IDs are new (an ID uploaded again is ignored) and replaces the fallback key; it answers the remaining
///   one-time keys per algorithm, `signed_curve25519` always listed.
/// - `POST /keys/query` answers the stored device keys of the named users' devices (every device for an empty list),
///   and the cross-signing keys of the named users that published some: `master_keys` and `self_signing_keys`, and
///   `user_signing_keys` for the caller's own user only.
/// - `POST /keys/device_signing/upload` publishes the user's cross-signing keys while the user has none, or again with
///   the same master key, without user-interactive authentication (a device-list change of the user); replacing a
///   published master key asks for the password stage (401 with a session) unless the upload carries an `auth` of type
///   `m.login.password`, which the model takes as the stage completed (it keeps no passwords), as a peer replacing its
///   user's identity sends it.
/// - `POST /keys/signatures/upload` adds each signature to the device keys or cross-signing key it names (a device ID,
///   or the key's public key) and is a device-list change of the signed user; it answers no failures.
/// - `POST /keys/claim` hands out the first one-time key of the algorithm in key-ID order and deletes it; with none
///   left it hands out the fallback key (`"fallback": true`) and keeps it, marking it used; a device with neither, or
///   one that does not exist, gets nothing.
/// - `PUT /sendToDevice/{type}/{txnId}` queues the content for each named device (`*` for every device of the user),
///   once per transaction ID of the sending device.
/// - Account data is the caller's own: another user's is refused with 403 `M_FORBIDDEN`, a type never written is 404
///   `M_NOT_FOUND`; room account data may be written for any room ID.
extension ModelState {
    /// `POST /keys/upload`.
    mutating func uploadKeys(_ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        guard let index = deviceIndex(device) else {
            throw .unknownToken
        }
        if let keys = body.field("device_keys") {
            devices[index].deviceKeys = keys
            deviceListChanges.append(DeviceListChange(user: device.user, position: nextPosition()))
        }
        for member in body.field("one_time_keys")?.objectMembers ?? [] {
            let id = member.key.rawValue
            guard !devices[index].oneTimeKeys.contains(where: { $0.id == id }) else {
                continue
            }
            devices[index].oneTimeKeys.append(UploadedKey(id: id, value: member.value))
        }
        devices[index].oneTimeKeys.sort { $0.id < $1.id }
        if let fallback = body.field("fallback_keys")?.objectMembers?.last {
            devices[index].fallback = FallbackRecord(key: UploadedKey(id: fallback.key.rawValue, value: fallback.value), used: false)
        }
        return .ok(.members([ModelMember("one_time_key_counts", devices[index].oneTimeKeyCounts)]))
    }

    /// `POST /keys/query` by `caller`.
    func queryKeys(_ request: ModelRequest, by caller: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        var users: [ModelMember] = []
        var masters: [ModelMember] = []
        var selfSigning: [ModelMember] = []
        var userSigning: [ModelMember] = []
        for member in body.field("device_keys")?.objectMembers ?? [] {
            let user = member.key.rawValue
            let wanted = member.value.arrayElements?.compactMap(\.textValue) ?? []
            let keys = devices.filter { $0.user == user && (wanted.isEmpty || wanted.contains($0.device)) }
                .compactMap { device in device.deviceKeys.map { ModelMember(device.device, $0) } }
            users.append(ModelMember(user, .members(keys)))
            let published = crossSigning[user]
            if let master = published?.master {
                masters.append(ModelMember(user, master))
            }
            if let key = published?.selfSigning {
                selfSigning.append(ModelMember(user, key))
            }
            if user == caller.user, let key = published?.userSigning {
                userSigning.append(ModelMember(user, key))
            }
        }
        var answer = [ModelMember("device_keys", .members(users)), ModelMember("failures", .members([]))]
        if !masters.isEmpty {
            answer.append(ModelMember("master_keys", .members(masters)))
        }
        if !selfSigning.isEmpty {
            answer.append(ModelMember("self_signing_keys", .members(selfSigning)))
        }
        if !userSigning.isEmpty {
            answer.append(ModelMember("user_signing_keys", .members(userSigning)))
        }
        return .ok(.members(answer))
    }

    /// `POST /keys/device_signing/upload` by `device`.
    mutating func uploadSigningKeys(_ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        var record = crossSigning[device.user] ?? CrossSigningRecord()
        if let published = record.master, let uploaded = body.field("master_key"),
            Self.publicKey(of: uploaded) != Self.publicKey(of: published), body.field("auth")?.field("type")?.textValue != "m.login.password"
        {
            let flows: JSONValue = .array([.members([ModelMember("stages", .array([.string("m.login.password")]))])])
            return .json(
                status: 401,
                .members([ModelMember("flows", flows), ModelMember("params", .members([])), ModelMember("session", .string(newSession()))]))
        }
        record.master = body.field("master_key") ?? record.master
        record.selfSigning = body.field("self_signing_key") ?? record.selfSigning
        record.userSigning = body.field("user_signing_key") ?? record.userSigning
        crossSigning[device.user] = record
        deviceListChanges.append(DeviceListChange(user: device.user, position: nextPosition()))
        return .ok(.members([]))
    }

    /// `POST /keys/signatures/upload` by `device`.
    mutating func uploadSignatures(_ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        for user in body.field("signatures")?.objectMembers ?? body.objectMembers ?? [] {
            let userId = user.key.rawValue
            for signed in user.value.objectMembers ?? [] {
                let keyId = signed.key.rawValue
                let added = signed.value.field("signatures") ?? .members([])
                if let index = devices.firstIndex(where: { $0.user == userId && $0.device == keyId }), let keys = devices[index].deviceKeys {
                    devices[index].deviceKeys = Self.adding(added, to: keys)
                } else if var record = crossSigning[userId] {
                    if let master = record.master, Self.publicKey(of: master) == keyId {
                        record.master = Self.adding(added, to: master)
                    } else if let key = record.selfSigning, Self.publicKey(of: key) == keyId {
                        record.selfSigning = Self.adding(added, to: key)
                    } else if let key = record.userSigning, Self.publicKey(of: key) == keyId {
                        record.userSigning = Self.adding(added, to: key)
                    } else {
                        continue
                    }
                    crossSigning[userId] = record
                } else {
                    continue
                }
                deviceListChanges.append(DeviceListChange(user: userId, position: nextPosition()))
            }
        }
        return .ok(.members([ModelMember("failures", .members([]))]))
    }

    /// The public key of a cross-signing key: the one `ed25519:` key ID's suffix, which signature uploads name it by.
    private static func publicKey(of key: JSONValue) -> String? {
        key.field("keys")?.objectMembers?.first.map { member in
            let id = member.key.rawValue
            return id.hasPrefix("ed25519:") ? String(id.dropFirst("ed25519:".count)) : id
        }
    }

    /// `target` with every signature of `added` (`{signer: {keyId: signature}}`) merged into its `signatures`.
    private static func adding(_ added: JSONValue, to target: JSONValue) -> JSONValue {
        var signatures = target.field("signatures") ?? .members([])
        for signer in added.objectMembers ?? [] {
            var existing = signatures.field(signer.key.rawValue) ?? .members([])
            for signature in signer.value.objectMembers ?? [] {
                existing = existing.setting(signature.key.rawValue, to: signature.value)
            }
            signatures = signatures.setting(signer.key.rawValue, to: existing)
        }
        return target.setting("signatures", to: signatures)
    }

    /// `POST /keys/claim`.
    mutating func claimKeys(_ request: ModelRequest) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        var users: [ModelMember] = []
        for user in body.field("one_time_keys")?.objectMembers ?? [] {
            var claimed: [ModelMember] = []
            for wanted in user.value.objectMembers ?? [] {
                guard let algorithm = wanted.value.textValue,
                    let key = claim(algorithm, of: DeviceRef(user: user.key.rawValue, device: wanted.key.rawValue))
                else {
                    continue
                }
                claimed.append(ModelMember(wanted.key.rawValue, .members([ModelMember(key.id, key.value)])))
            }
            if !claimed.isEmpty {
                users.append(ModelMember(user.key.rawValue, .members(claimed)))
            }
        }
        return .ok(.members([ModelMember("failures", .members([])), ModelMember("one_time_keys", .members(users))]))
    }

    /// Claims one key of `algorithm` from `device`: its first one-time key, else its fallback key.
    private mutating func claim(_ algorithm: String, of device: DeviceRef) -> UploadedKey? {
        guard let index = deviceIndex(device) else {
            return nil
        }
        if let position = devices[index].oneTimeKeys.firstIndex(where: { $0.algorithm == algorithm }) {
            return devices[index].oneTimeKeys.remove(at: position)
        }
        guard let fallback = devices[index].fallback, fallback.key.algorithm == algorithm else {
            return nil
        }
        devices[index].fallback?.used = true
        return fallback.key
    }

    /// `PUT /sendToDevice/{eventType}/{txnId}`.
    mutating func sendToDevice(_ request: ModelRequest, type: String, transactionId: String, by device: DeviceRef)
        throws(ModelRefusal) -> ServerResponse
    {
        let body = try request.requireJSON()
        let transaction = EventTransaction(device: device, id: transactionId)
        guard toDeviceTransactions.insert(transaction).inserted else {
            return .ok(.members([]))
        }
        for user in body.field("messages")?.objectMembers ?? [] {
            for target in user.value.objectMembers ?? [] {
                let recipients = devices.indices.filter {
                    devices[$0].user == user.key.rawValue
                        && (target.key.rawValue == "*" || devices[$0].device == target.key.rawValue)
                }
                for recipient in recipients {
                    devices[recipient].toDevice.append(
                        QueuedToDevice(position: nextPosition(), sender: device.user, type: type, content: target.value))
                }
            }
        }
        return .ok(.members([]))
    }

    /// `PUT /user/{userId}/account_data/{type}` and `PUT /user/{userId}/rooms/{roomId}/account_data/{type}`.
    mutating func putAccountData(_ request: ModelRequest, user: String, room: String?, type: String, by device: DeviceRef)
        throws(ModelRefusal) -> ServerResponse
    {
        guard user == device.user else {
            throw .forbidden("M_FORBIDDEN: You cannot set account data for other users.")
        }
        let content = try request.requireJSON()
        accountData.append(AccountDataEntry(user: user, room: room, type: type, content: content, position: nextPosition()))
        return .ok(.members([]))
    }

    /// `GET /user/{userId}/account_data/{type}` and `GET /user/{userId}/rooms/{roomId}/account_data/{type}`.
    func getAccountData(user: String, room: String?, type: String, by device: DeviceRef) throws(ModelRefusal)
        -> ServerResponse
    {
        guard user == device.user else {
            throw .forbidden("M_FORBIDDEN: You cannot get account data of other users.")
        }
        guard let entry = accountData.last(where: { $0.user == user && $0.room == room && $0.type == type }) else {
            throw .notFound("M_NOT_FOUND: Data not found.")
        }
        return .ok(entry.content)
    }
}
