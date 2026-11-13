package import FabricJSON

/// The one account-data entry that holds every Fabric device's rollback marker (EI 1.7):
/// `app.fabric.rollback_markers` = `{"devices": {"<device_id>": {store_id, watermark, v: 1}}}`.
///
/// Account data reaches every client of the account and the spec has no way to delete it, so a type per device
/// would leave one permanent entry on the account for every device ID that ever signed in. One type with a map
/// keeps the account to one entry: a device writes only its own key, merged onto the latest copy; the keys of
/// devices the server no longer lists are dropped whenever a device writes; a device removes its own key when it
/// signs out; and the per-device entries of older builds (`app.fabric.rollback_marker.<device_id>`) are emptied
/// to `{}`, the nearest the spec has to deleting them, when sync delivers one.
///
/// ```swift
/// switch RollbackMarkerDocument.entry(of: "ABCDEF", in: content) {
/// case .present(let marker): read(marker)
/// case .absent: firstWrite()
/// case .undecodable: refuse()
/// }
/// ```
package enum RollbackMarkerDocument {
    /// The account-data type.
    package static let type = "app.fabric.rollback_markers"
    /// The prefix of the per-device types older builds wrote, each followed by a device ID.
    package static let legacyTypePrefix = "app.fabric.rollback_marker."
    /// The member holding the map from device ID to marker.
    private static let devices: JSONKey = "devices"

    /// The marker `content` holds for `device`: `.absent` when the map has no such key (or the document has no
    /// map), `.undecodable` when the map or the entry is not an object.
    package static func entry(of device: String, in content: JSONObject) -> RollbackMarkerEntry {
        guard let map = content[devices] else {
            return .absent
        }
        guard case .object(let entries) = map else {
            return .undecodable
        }
        switch entries[JSONKey(device)] {
        case .none: return .absent
        case .some(.object(let marker)): return .present(marker)
        case .some(.null), .some(.bool), .some(.number), .some(.string), .some(.array): return .undecodable
        }
    }

    /// `content` with `marker` as `device`'s entry, or without that entry when `marker` is `nil`; every other
    /// member and entry kept. `nil` when the map is not an object, which no edit may overwrite.
    package static func setting(_ marker: JSONObject?, for device: String, in content: JSONObject) -> JSONObject? {
        var entries: JSONObject
        switch content[devices] {
        case .none: entries = JSONObject()
        case .some(.object(let existing)): entries = existing
        case .some(.null), .some(.bool), .some(.number), .some(.string), .some(.array): return nil
        }
        entries[JSONKey(device)] = marker.map(JSONValue.object)
        var updated = content
        updated[devices] = .object(entries)
        return updated
    }

    /// `content` keeping only the entries of devices in `live`: the server's device list, so a device that no
    /// longer exists on the account loses its key. A document whose map is not an object is returned unchanged.
    package static func keeping(_ live: Set<String>, in content: JSONObject) -> JSONObject {
        guard case .some(.object(let entries)) = content[devices] else {
            return content
        }
        var updated = content
        updated[devices] = .object(JSONObject(members: entries.members.filter { live.contains($0.key.rawValue) }))
        return updated
    }

    /// The device IDs `content`'s map has entries for, in order.
    package static func devices(in content: JSONObject) -> [String] {
        guard case .some(.object(let entries)) = content[devices] else {
            return []
        }
        return entries.members.map(\.key.rawValue)
    }

    /// The device whose old per-device entry `type` is, `nil` for any other type.
    package static func legacyDevice(ofType type: String) -> String? {
        guard type.hasPrefix(legacyTypePrefix) else {
            return nil
        }
        let device = String(type.dropFirst(legacyTypePrefix.count))
        return device.isEmpty ? nil : device
    }
}

/// One device's entry in `app.fabric.rollback_markers`.
package enum RollbackMarkerEntry: Sendable, Equatable {
    /// The map has no key for the device.
    case absent
    /// The entry's object, exactly as the document holds it.
    case present(JSONObject)
    /// The map or the entry is not an object.
    case undecodable
}
