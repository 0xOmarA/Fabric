package import FabricCore
package import FabricStore

/// Where the owner's to-device processing records the events agent access may report (agent access 8.2, CR-W12-53
/// (5)): FabricSync's arrival journal, which EI cannot import, implements it and the owner's composition passes it in.
/// Every to-device event whose type is not key material is recorded, type and sender only, whether it arrived
/// Olm-encrypted or in plaintext: verification messages, among others, travel in plaintext, and a kind decides from the
/// encryption whether it trusts the sender.
package protocol ToDeviceArrivalSink: Sendable {
    /// Records one to-device event of `type` from `sender`, inside the ingest's transaction.
    func record(type: String, sender: UserId, encryption: ToDeviceArrivalChannel, in txn: inout WriteTransaction) throws(StoreFailure)
}

/// How a to-device event arrived.
package enum ToDeviceArrivalChannel: Sendable, Hashable {
    /// Olm-encrypted, then decrypted and checked.
    case olmEncrypted
    /// In plaintext.
    case plaintext

    /// How an event that came over `channel` arrived.
    package init(_ channel: ToDeviceChannel) {
        switch channel {
        case .plaintext: self = .plaintext
        case .olm: self = .olmEncrypted
        }
    }
}

/// No journal: a composition without agent access records nothing.
package struct NoToDeviceArrivals: ToDeviceArrivalSink {
    /// Nothing.
    package init() {}

    /// Records nothing.
    package func record(type: String, sender: UserId, encryption: ToDeviceArrivalChannel, in txn: inout WriteTransaction) throws(StoreFailure) {}
}

/// EI's key-material list (agent access 8.2): to-device types the journal never records, because they carry keys,
/// secrets or requests for them, or nothing at all.
package enum ToDeviceKeyMaterial {
    /// The exact types.
    package static let types: Set<String> = [
        "m.room_key", "m.forwarded_room_key", "m.room_key_request", "m.room_key.withheld", "m.dummy", "m.room_key_bundle",
    ]

    /// Whether `type` is key material: one of `types`, or any `m.secret.*`.
    package static func covers(_ type: String) -> Bool {
        types.contains(type) || type.hasPrefix("m.secret.")
    }
}
