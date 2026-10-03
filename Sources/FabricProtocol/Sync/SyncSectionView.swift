package import FabricCore
package import FabricJSON

/// One section or one room of a `/sync` response, typed (backbone 2.1 "Parse to normalise", the boundary
/// between `JSONStreamReader` and DC's normaliser).
///
/// The normaliser walks `JSONStreamReader.items()` (head sections first, then rooms, whatever their order
/// in the bytes) and turns each item into one `SyncSectionView`; a room's partitioned state arrays are read
/// afterwards with `RoomStatePartView`. Decoding is grammar-strict (the reader already validated the body)
/// and content-lenient: events decode per item, a section of the wrong shape becomes `malformed` with its
/// bytes, and a section or membership group this spec version does not define is kept as `unknown`.
///
/// ```swift
/// var items = reader.items()
/// while let item = try items.next() {
///     switch SyncSectionView(item) { ... }
/// }
/// ```
package enum SyncSectionView: Sendable, Equatable {
    /// `next_batch`.
    case nextBatch(SyncToken)
    /// `account_data.events`, the global account data.
    case accountData([Decoded<AccountDataEvent>])
    /// `presence.events`.
    case presence([Decoded<PresenceEvent>])
    /// `to_device.events`, in server order.
    case toDevice([Decoded<ToDeviceEvent>])
    /// `device_lists`.
    case deviceLists(DeviceListChanges)
    /// `device_one_time_keys_count`.
    case oneTimeKeyCounts(OneTimeKeyCounts)
    /// `device_unused_fallback_key_types`.
    case unusedFallbackKeyTypes([String])
    /// One room of one membership section.
    case room(RoomSectionView)
    /// A section, or a room of a membership group, this spec version does not define; kept verbatim.
    case unknown(path: [JSONKey], RawJSON)
    /// A section or room whose structure is defective; kept with its bytes and the reason.
    case malformed(path: [JSONKey], RawJSON, JSONDecodingError)

    /// The typed view of one stream item.
    package init(_ item: JSONStreamItem) {
        switch item {
        case .section(let section, let view):
            self = Self.section(path: section.path, view: view)
        case .member(let member, let view):
            self = Self.room(member: member, view: view)
        }
    }

    /// A head section (or a defective `rooms` group the reader yielded whole).
    private static func section(path: [JSONKey], view: JSONView) -> SyncSectionView {
        guard let key = path.first, path.count == 1 else {
            return .malformed(path: path, view.raw, JSONDecodingError(.typeMismatch(expected: .object, found: view.kind)))
        }
        do throws(JSONDecodingError) {
            switch key {
            case "next_batch": return .nextBatch(try SyncToken(json: view))
            case "account_data": return .accountData(try EventList.elements(of: view, at: key).map { Decoded.decode(from: $0) })
            case "presence": return .presence(try EventList.elements(of: view, at: key).map { Decoded.decode(from: $0) })
            case "to_device": return .toDevice(try EventList.elements(of: view, at: key).map { Decoded.decode(from: $0) })
            case "device_lists": return .deviceLists(try DeviceListChanges(json: view))
            case "device_one_time_keys_count": return .oneTimeKeyCounts(try OneTimeKeyCounts(json: view))
            case "device_unused_fallback_key_types": return .unusedFallbackKeyTypes(try [String](json: view))
            case "rooms": throw JSONDecodingError(.typeMismatch(expected: .object, found: view.kind))
            default: return .unknown(path: path, view.raw)
            }
        } catch {
            return .malformed(path: path, view.raw, error)
        }
    }

    /// A room member of a membership group.
    private static func room(member: IndexedMember, view: JSONView) -> SyncSectionView {
        let path: [JSONKey] = ["rooms", member.group, member.key]
        guard let group = MembershipGroup(key: member.group) else {
            return .unknown(path: path, view.raw)
        }
        guard let room = try? RoomId(member.key.rawValue) else {
            return .malformed(path: path, view.raw, JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.roomId"))))
        }
        do {
            return .room(try RoomSectionView(room: room, group: group, member: member, view: view))
        } catch {
            return .malformed(path: path, view.raw, error)
        }
    }
}
