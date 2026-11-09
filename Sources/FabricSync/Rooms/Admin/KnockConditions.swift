package import FabricAPI
package import FabricCore
internal import FabricProtocol

/// [C60]'s knock conditions, read from the store: whether the account may ask to join a room again, as Ask Again on a
/// refused request offers it (DESIGN 3.16.2, the bar's "Your request to join wasn't accepted").
///
/// A `knock` rule holds in a room version with knocking on a server that advertises v1.1 or later, a
/// `knock_restricted` rule in a version with it on v1.3 or later (`rooms/_index.md` feature matrix); every other rule
/// does not. A rule the store does not know (a room the account only knocked on keeps no state of its own beyond the
/// refusing leave) is trusted, as Go to New Room's gate trusts what it cannot read: a knock the server refuses takes the
/// failure path.
///
/// ```swift
/// let askAgain = KnockConditions.hold(try facts.joinAccess(of: room, in: snapshot), versions: capabilities.versions)
/// ```
package enum KnockConditions {
    /// Whether the knock conditions hold for a room whose join access the store reads as `access`, on a server that
    /// advertises `versions`.
    package static func hold(_ access: Knowledge<RoomJoinAccess>, versions: Knowledge<SupportedVersions>) -> Bool {
        guard case .known(let known) = access else {
            return true
        }
        switch known.rule {
        case .knock:
            return versions.advertisesOrUnknown(atLeast: MatrixVersion(major: 1, minor: 1)) && supports(.knocking, in: known.version)
        case .knockRestricted:
            return versions.advertisesOrUnknown(atLeast: MatrixVersion(major: 1, minor: 3)) && supports(.knockRestrictedJoinRule, in: known.version)
        case .invite, .publicRoom, .restricted, .unrecognised:
            return false
        }
    }

    /// Whether a room of `version` applies `feature`; a version this build does not know applies none of the join
    /// features (DESIGN 3.15's version-features rule).
    private static func supports(_ feature: RoomVersionFeature, in version: RoomVersion) -> Bool {
        guard case .known(let known) = version else {
            return false
        }
        return known.rules.features.contains(feature)
    }
}
