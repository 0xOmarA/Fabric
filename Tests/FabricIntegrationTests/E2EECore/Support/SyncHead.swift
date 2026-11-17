import FabricCore
import FabricJSON
import FabricProtocol

/// The head sections of one `/sync` response as `CryptoIngest` takes them: to-device events item by item and
/// the key metadata, each part unknown when the response omitted it (backbone 5.5).
struct SyncHead {
    /// `next_batch`.
    let nextBatch: SyncToken
    /// `to_device.events`.
    let toDevice: [Decoded<ToDeviceEvent>]
    /// `device_lists`, `device_one_time_keys_count`, `device_unused_fallback_key_types`.
    let keyMetadata: KeyMetadata

    /// Reads a response body.
    init(json: JSONView) throws {
        nextBatch = try json.decode(SyncToken.self, at: "next_batch")
        toDevice = try json["to_device"]?["events"]?.elements().map { Decoded<ToDeviceEvent>.decode(from: $0) } ?? []
        keyMetadata = KeyMetadata(
            deviceLists: try json["device_lists"].map { .known(try DeviceListChanges(json: $0)) } ?? .unknown(.notReportedByServer),
            oneTimeKeyCounts: try json["device_one_time_keys_count"].map { .known(try OneTimeKeyCounts(json: $0)) }
                ?? .unknown(.notReportedByServer),
            unusedFallbackKeyTypes: try json["device_unused_fallback_key_types"].map { .known(try $0.decode([String].self)) }
                ?? .unknown(.notReportedByServer),
            membershipEventUsers: Self.membershipEventUsers(in: json))
    }

    /// The users the membership events of the response's joined rooms' timelines are about, as the app's head reads them.
    private static func membershipEventUsers(in json: JSONView) -> Set<UserId> {
        var users: Set<UserId> = []
        for member in (try? json["rooms"]?["join"]?.members()) ?? [] {
            guard let id = try? RoomId(member.key.rawValue) else {
                continue
            }
            let events = (try? member.value["timeline"]?["events"]?.elements()) ?? []
            users.formUnion(KeyMetadata.membershipEventUsers(of: events.map { TimelineEvent.decode($0, room: .container(id)) }))
        }
        return users
    }
}
