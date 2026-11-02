import FabricCore
import FabricJSON

/// End-to-end keys, to-device messages and account data, with the rules FakeServerModelInteropTests checks against
/// tuwunel.
///
/// - `POST /keys/upload` stores the device keys as uploaded (a device-list change of the user), adds one-time keys
///   whose IDs are new (an ID uploaded again is ignored) and replaces the fallback key; it answers the remaining
///   one-time keys per algorithm, `signed_curve25519` always listed.
/// - `POST /keys/query` answers the stored device keys of the named users' devices (every device for an empty list).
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

    /// `POST /keys/query`.
    func queryKeys(_ request: ModelRequest) throws(ModelRefusal) -> ServerResponse {
        let body = try request.requireJSON()
        var users: [ModelMember] = []
        for member in body.field("device_keys")?.objectMembers ?? [] {
            let user = member.key.rawValue
            let wanted = member.value.arrayElements?.compactMap(\.textValue) ?? []
            let keys = devices.filter { $0.user == user && (wanted.isEmpty || wanted.contains($0.device)) }
                .compactMap { device in device.deviceKeys.map { ModelMember(device.device, $0) } }
            users.append(ModelMember(user, .members(keys)))
        }
        return .ok(.members([ModelMember("device_keys", .members(users)), ModelMember("failures", .members([]))]))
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
