package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricSync
internal import Foundation

/// The directory's bridged networks (W12.2, R048; `third_party_networks.md`, `third_party_lookup.yaml`; DC 9.9's
/// "Directory of bridged networks"): the protocols the homeserver's application services bridge with their instances,
/// public rooms scoped to one instance, and the lookups of locations and users. Every read is idempotent and held in
/// memory by the caller.
///
/// A by-protocol lookup sends only the protocol's own fields (`location_fields` or `user_fields`), each matching the
/// protocol's `field_types` regular expression; anything else is refused before a request is made. A lookup the server
/// answers 404 found nothing and reads as an empty list (`DirectoryReader`).
///
/// ```swift
/// let networks = try await model.networks()
/// let rooms = try await model.rooms(of: networks[0].instances[0], search: nil, since: nil)
/// ```
nonisolated package struct BridgedNetworksModel: Sendable {
    /// The account's directory reader.
    private let directory: DirectoryReader

    /// Bridged networks read through `directory`.
    package init(directory: DirectoryReader) {
        self.directory = directory
    }

    /// The protocols the homeserver bridges, by protocol ID, each with its instances in the server's order.
    package func networks() async throws(NetworkFailure) -> [BridgedNetwork] {
        try await directory.thirdPartyNetworks().map(BridgedNetwork.init)
    }

    /// One page of the public rooms of `instance`, matching `search` when given.
    package func rooms(of instance: BridgedInstance, search: String?, since: String?) async throws(NetworkFailure) -> PublicRoomsPage {
        try await directory.publicRooms(PublicRoomsQuery(search: search, server: nil, limit: 30, since: since, network: .instance(instance.id)))
    }

    /// The rooms of `network` matching `fields`, after checking each field against the protocol's `location_fields`.
    package func locations(in network: BridgedNetwork, matching fields: [String: String]) async -> BridgedLookup<ThirdPartyLocation> {
        if let refusal = network.refusal(of: fields, allowed: network.locationFields) {
            return .refused(refusal)
        }
        do {
            return .found(try await directory.thirdPartyLocations(in: network.id, matching: fields))
        } catch {
            return .failed(error)
        }
    }

    /// The users of `network` matching `fields`, after checking each field against the protocol's `user_fields`.
    package func users(in network: BridgedNetwork, matching fields: [String: String]) async -> BridgedLookup<ThirdPartyUser> {
        if let refusal = network.refusal(of: fields, allowed: network.userFields) {
            return .refused(refusal)
        }
        do {
            return .found(try await directory.thirdPartyUsers(in: network.id, matching: fields))
        } catch {
            return .failed(error)
        }
    }

    /// The bridged rooms behind the Matrix room alias `alias` (the reverse lookup).
    package func locations(forAlias alias: RoomAlias) async -> BridgedLookup<ThirdPartyLocation> {
        do {
            return .found(try await directory.thirdPartyLocations(forAlias: alias.rawValue))
        } catch {
            return .failed(error)
        }
    }

    /// The bridged users behind the Matrix user `user` (the reverse lookup).
    package func users(forUser user: UserId) async -> BridgedLookup<ThirdPartyUser> {
        do {
            return .found(try await directory.thirdPartyUsers(forUserId: user.rawValue))
        } catch {
            return .failed(error)
        }
    }
}

/// One bridged protocol as the directory lists it.
nonisolated package struct BridgedNetwork: Sendable, Equatable {
    /// The protocol ID, such as `irc`.
    package let id: String
    /// The protocol's icon (an `mxc://` URI as the server gave it), when it has one.
    package let icon: String?
    /// The fields a location lookup takes, in the protocol's order.
    package let locationFields: [String]
    /// The fields a user lookup takes, in the protocol's order.
    package let userFields: [String]
    /// The regular expression and placeholder of each field.
    package let fieldTypes: [String: BridgedFieldType]
    /// The protocol's instances (one per bridged network), in the server's order.
    package let instances: [BridgedInstance]

    /// The network `network` describes.
    init(_ network: ThirdPartyNetwork) {
        id = network.id
        icon = network.metadata.icon
        locationFields = network.metadata.locationFields
        userFields = network.metadata.userFields
        fieldTypes = Dictionary(
            uniqueKeysWithValues: network.metadata.fieldTypes.entries.map { key, value in
                (key.rawValue, BridgedFieldType(regexp: value.regexp, placeholder: value.placeholder))
            })
        instances = network.metadata.instances.compactMap { instance in
            instance.instanceId.map { BridgedInstance(id: $0, network: instance.networkId, description: instance.desc, icon: instance.icon) }
        }
    }

    /// Why `fields` may not be sent for a lookup taking `allowed`, or nil: a field outside `allowed`, or a value that
    /// does not match the field's whole regular expression (an expression that does not compile matches nothing).
    func refusal(of fields: [String: String], allowed: [String]) -> BridgedLookupRefusal? {
        for name in fields.keys.sorted() {
            guard allowed.contains(name), let value = fields[name] else {
                return .unknownField(name)
            }
            guard let type = fieldTypes[name], type.matches(value) else {
                return .invalidField(name)
            }
        }
        return nil
    }
}

/// One instance of a bridged protocol: a network public rooms can be scoped to.
nonisolated package struct BridgedInstance: Sendable, Equatable {
    /// The `instance_id`, the `third_party_instance_id` of a scoped room listing.
    package let id: String
    /// The `network_id` the bridge gives it.
    package let network: String
    /// Its human-readable description.
    package let description: String
    /// Its icon, when it has one.
    package let icon: String?

    /// An instance of its parts.
    package init(id: String, network: String, description: String, icon: String?) {
        self.id = id
        self.network = network
        self.description = description
        self.icon = icon
    }
}

/// What a protocol says one lookup field must look like.
nonisolated package struct BridgedFieldType: Sendable, Equatable {
    /// The regular expression a value must match whole.
    package let regexp: String
    /// The placeholder a form shows.
    package let placeholder: String

    /// A field type of its parts.
    package init(regexp: String, placeholder: String) {
        self.regexp = regexp
        self.placeholder = placeholder
    }

    /// Whether `value` matches the whole expression.
    func matches(_ value: String) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: "^(?:" + regexp + ")$") else {
            return false
        }
        return expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}

/// What a bridged lookup found.
nonisolated package enum BridgedLookup<Entry: Sendable & Equatable>: Sendable, Equatable {
    /// The entries; empty when the server knows none.
    case found([Entry])
    /// Nothing was asked, for this reason.
    case refused(BridgedLookupRefusal)
    /// The request failed.
    case failed(NetworkFailure)
}

/// Why a lookup was refused before a request was made.
nonisolated package enum BridgedLookupRefusal: Sendable, Equatable {
    /// The protocol takes no field of this name for the lookup.
    case unknownField(String)
    /// The value of this field does not match the protocol's regular expression.
    case invalidField(String)
}
