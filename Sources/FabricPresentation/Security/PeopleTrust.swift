package import FabricCore
internal import FabricE2EE
package import FabricStore
internal import FabricSync

/// How far the account trusts another person, as the window shows it (DESIGN.md 3.14.2, 3.14.5): EI's trust graph
/// decides at read time (`TrustGraph.userIdentity`), and nothing here keeps a copy between reads.
///
/// ```swift
/// let bob = try PeopleTrust.person(bobID, in: snapshot)
/// if bob.standing == .verified { showSeal() }
/// ```
nonisolated package struct PersonTrust: Sendable, Equatable {
    /// The person's identity as this account stands to it.
    package let standing: PersonStanding
    /// How many of their devices their server listed wrongly (EI 1.14): devices that never get keys, under any choice.
    package let wronglyListed: Int

    /// A person of this standing, with `wronglyListed` devices their server listed wrongly.
    package init(standing: PersonStanding, wronglyListed: Int = 0) {
        self.standing = standing
        self.wronglyListed = wronglyListed
    }

    /// A person the account has not verified and whose identity is settled: nothing shows for them.
    package static let unverified = PersonTrust(standing: .unverified)

    /// Whether the seal shows after their name: the account verified their current identity.
    package var isVerified: Bool {
        standing == .verified
    }
}

/// A person's identity as this account stands to it (EI 1.23's `UserIdentityState` in the window's words).
nonisolated package enum PersonStanding: Sendable, Hashable {
    /// The account's user-signing key signed the person's current master key.
    case verified
    /// Pinned on first sight, or no identity published: nothing shows.
    case unverified
    /// The pinned identity changed and the change is not acknowledged.
    case changed
    /// An identity the account verified changed: the verification no longer holds.
    case verificationBroken
}

/// Reads people's trust from EI's trust graph in one reader snapshot.
nonisolated package enum PeopleTrust {
    /// The trust of `user`.
    package static func person(_ user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PersonTrust {
        let standing: PersonStanding =
            switch try TrustGraph.userIdentity(of: user, in: snapshot) {
            case .verified: .verified
            case .pinned, .noIdentity: .unverified
            case .changedUnacknowledged: .changed
            case .verifiedThenChanged: .verificationBroken
            }
        guard case .interned(let nid) = try snapshot.lookup(user) else {
            return PersonTrust(standing: standing)
        }
        return PersonTrust(standing: standing, wronglyListed: try WrongListingStore.refusedDevices(of: nid, in: snapshot).count)
    }

    /// The people of `room` whose trust the window shows: its joined and invited members other than `account`, in the
    /// member index's order; empty while the room is not stored.
    package static func people(of room: RoomId, besides account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId] {
        try RoomFacts(account: account).members(of: room, in: snapshot).members
            .filter { ($0.membership == .join || $0.membership == .invite) && $0.user != account }.map(\.user)
    }
}
