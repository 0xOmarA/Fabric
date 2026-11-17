package import FabricCore
package import FabricJSON

/// The key-related head sections of one sync response, as EI's `CryptoIngest.applyKeyMetadata` consumes them
/// (backbone 2.2 step 3; EI 1.13, 1.14, 1.16).
///
/// Absence has meaning here: a response without `device_lists` (every response without `since`) says
/// nothing about device changes, and a missing one-time-key count is not zero (backbone 5.5), so each part
/// is `Knowledge`, `.unknown(.notReportedByServer)` when the section was absent.
package struct KeyMetadata: Sendable, Equatable {
    /// `device_lists`.
    package let deviceLists: Knowledge<DeviceListChanges>
    /// `device_one_time_keys_count`.
    package let oneTimeKeyCounts: Knowledge<OneTimeKeyCounts>
    /// `device_unused_fallback_key_types`.
    package let unusedFallbackKeyTypes: Knowledge<[String]>
    /// The users a membership event of this response's joined rooms' timelines is about (its state key): a server may name
    /// such a user in `device_lists.changed` for the event alone, a display name change included (EI 1.14).
    package let membershipEventUsers: Set<UserId>
    /// Whether the response carried a `device_lists` section that could not be read (the wrong shape): its changes
    /// are lost, so `deviceLists` is `unknown` and every tracked list must be read again (audit once-and-order-2,
    /// G1-3). An absent section is not unreadable: it says nothing changed.
    package let deviceListsUnreadable: Bool

    /// Metadata from the sections a response carried.
    package init(
        deviceLists: Knowledge<DeviceListChanges>, oneTimeKeyCounts: Knowledge<OneTimeKeyCounts>,
        unusedFallbackKeyTypes: Knowledge<[String]>, membershipEventUsers: Set<UserId> = [], deviceListsUnreadable: Bool = false
    ) {
        self.deviceLists = deviceLists
        self.oneTimeKeyCounts = oneTimeKeyCounts
        self.unusedFallbackKeyTypes = unusedFallbackKeyTypes
        self.membershipEventUsers = membershipEventUsers
        self.deviceListsUnreadable = deviceListsUnreadable
    }

    /// The users the membership events of `timeline` are about.
    package static func membershipEventUsers(of timeline: [Decoded<TimelineEvent>]) -> Set<UserId> {
        var users: Set<UserId> = []
        for case .valid(let event, _) in timeline where event.type.rawValue == "m.room.member" {
            if case .state(let key) = event.category, let user = try? UserId(key.rawValue) {
                users.insert(user)
            }
        }
        return users
    }
}

/// `device_lists`: users whose device lists changed or who no longer share an encrypted room.
package struct DeviceListChanges: Sendable, Equatable {
    /// `changed`, decoded per user.
    package let changed: [Decoded<UserId>]
    /// `left`, decoded per user.
    package let left: [Decoded<UserId>]
}

/// `device_lists` decodes both arrays per item; absent arrays are empty.
extension DeviceListChanges: JSONDecodable {
    /// Decodes a `device_lists` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        changed = try json["changed"].map { view throws(JSONDecodingError) in try view.elementsOrThrow(at: "changed").map { Decoded<UserId>.decode(from: $0) } } ?? []
        left = try json["left"].map { view throws(JSONDecodingError) in try view.elementsOrThrow(at: "left").map { Decoded<UserId>.decode(from: $0) } } ?? []
    }
}

/// `device_one_time_keys_count`: unclaimed one-time keys per algorithm.
package struct OneTimeKeyCounts: Sendable, Equatable {
    /// Count per algorithm name (`signed_curve25519`); algorithms are an open set (EI 1.4).
    package let counts: [String: Int64]
}

/// One-time key counts decode an object of integers.
extension OneTimeKeyCounts: JSONDecodable {
    /// Decodes a `device_one_time_keys_count` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        var counts: [String: Int64] = [:]
        for member in try json.members() {
            do {
                counts[member.key.rawValue] = WireNumber.count(try member.value.int64())
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.counts = counts
    }
}
