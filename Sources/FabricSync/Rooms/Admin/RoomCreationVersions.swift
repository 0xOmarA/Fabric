package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricProtocol

/// The room versions a server creates rooms in (`_index.md` "`m.room_versions` capability"), as New Room needs them
/// (W12.1, R052, owner decision 3): which version a room needing some features is created in, and whether those features
/// can be offered at all. A server that lists no capability creates in version 1 only ("clients should use "1" as the
/// default and only stable available room version"); a server whose capabilities have not been read offers nothing
/// beyond its default, so a choice that needs a feature is never offered on a guess (owner decision 15).
///
/// ```swift
/// let versions = RoomCreationVersions(capabilities: facts.capabilities)
/// if case .version(let choice) = versions.choice(needing: [.restrictedJoinRule]) { request.roomVersion = choice.wireValue }
/// ```
package struct RoomCreationVersions: Sendable, Equatable {
    /// What the server said, or that it is not known.
    private let reading: Reading

    /// The versions of a server whose capabilities are `capabilities`.
    package init(capabilities: Knowledge<ServerCapabilities>) {
        switch capabilities {
        case .known(let known):
            guard let versions = known.roomVersions else {
                reading = .listed(defaultVersion: .known(.v1), stable: [.v1])
                return
            }
            let stable = versions.available.entries.compactMap { key, stability -> KnownRoomVersion? in
                guard case .stable = stability, case .known(let known)? = (try? RoomVersionId(key.rawValue)).map(RoomVersion.init) else {
                    return nil
                }
                return known
            }
            reading = .listed(defaultVersion: RoomVersion(versions.defaultVersion), stable: Set(stable))
        case .confirmedAbsent:
            reading = .listed(defaultVersion: .known(.v1), stable: [.v1])
        case .unknown, .unavailable:
            reading = .notRead
        }
    }

    /// The version a new room that needs `features` is created in: the server's default when it has them all (no
    /// `room_version` is sent), otherwise the newest stable version the server lists that has them, or none.
    package func choice(needing features: Set<RoomVersionFeature>) -> CreationVersionChoice {
        guard !features.isEmpty else {
            return .serverDefault
        }
        guard case .listed(let defaultVersion, let stable) = reading else {
            return .notOffered
        }
        if case .known(let known) = defaultVersion, features.isSubset(of: known.rules.features) {
            return .serverDefault
        }
        guard let newest = stable.filter({ features.isSubset(of: $0.rules.features) }).max() else {
            return .notOffered
        }
        return .explicit(newest)
    }

    /// Whether a new room can be created with every feature of `features`.
    package func offers(_ features: Set<RoomVersionFeature>) -> Bool {
        switch choice(needing: features) {
        case .serverDefault, .explicit: true
        case .notOffered: false
        }
    }

    /// What the server's capabilities said.
    private enum Reading: Sendable, Equatable {
        /// Its default version and the known versions it lists as stable.
        case listed(defaultVersion: RoomVersion, stable: Set<KnownRoomVersion>)
        /// The capabilities have not been read.
        case notRead
    }
}

/// The version a new room is created in.
package enum CreationVersionChoice: Sendable, Equatable {
    /// The server's default: the request names no `room_version`.
    case serverDefault
    /// This version, named in the request.
    case explicit(KnownRoomVersion)
    /// The server lists no version with what the room needs.
    case notOffered
}
