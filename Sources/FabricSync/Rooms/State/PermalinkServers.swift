package import FabricCore
package import FabricProtocol
package import FabricStore

/// The `via` servers of a link to a room or an event (spec appendices, "Routing"): up to three unique servers with a
/// high chance of staying in the room, so a link to a room ID, which names no server a version 12 room could be found
/// through, can be joined or previewed by someone whose server is not in the room yet.
///
/// The spec's recommendation, applied as written:
/// - the first server is that of the joined user with the highest power, provided the power is at least 50 (a version
///   12 creator is above every level, so a creator's server comes first); without such a user, the most populous one;
/// - the next ones are the most populous of the rest, by joined members;
/// - a server the room's ACL denies, and a server that is an IP literal (IPv4, bracketed IPv6, with or without a
///   port), is never chosen; a room without an ACL allows every server;
/// - servers are compared exactly as the user IDs carry them, port included.
///
/// Ties are broken by the server name, so the same room always gives the same link. While the member list is partial
/// the chooser ranks what is known and never invents a server.
///
/// ```swift
/// let via = PermalinkServers.chosen(joined: members, power: { facts.power(of: $0) }, acl: acl)
/// let link = Permalink.event(event, in: room, via: via)
/// ```
package enum PermalinkServers {
    /// How many servers a link names at most.
    package static let maximum = 3
    /// The lowest power that makes a user's server the first one.
    package static let anchorLevel: Int64 = 50

    /// The servers of a link to a room whose joined members are `joined`, ranked by the spec's recommendation: `power`
    /// gives a member's effective power, or `nil` when the room's power levels are not known (population alone then
    /// ranks), and `acl` is the room's server ACL, `nil` for a room without one.
    package static func chosen(joined: [UserId], power: (UserId) -> EffectivePower?, acl: ServerACLDisplay?) -> [ServerName] {
        let eligible = joined.filter { isEligible($0.server, acl: acl) }
        var population: [ServerName: Int] = [:]
        for user in eligible {
            population[user.server, default: 0] &+= 1
        }
        let byPopulation = population.keys.sorted { lhs, rhs in
            let left = population[lhs] ?? 0
            let right = population[rhs] ?? 0
            return left != right ? left > right : lhs.rawValue < rhs.rawValue
        }
        var chosen: [ServerName] = []
        if let anchor = anchor(among: eligible, power: power) {
            chosen.append(anchor)
        }
        for server in byPopulation where chosen.count < maximum && !chosen.contains(server) {
            chosen.append(server)
        }
        return chosen
    }

    /// The servers of a link to `room` from the store: its joined members (the account itself counted while the store
    /// shows it joined, so a partial member list still names the account's own server), their effective power under the
    /// room version's rules when the create event and power levels are known, and the room's ACL when it is known (an
    /// ACL the store cannot read yet excludes nothing).
    package static func read<Store: RelationsReading & ~Copyable>(of room: RoomId, facts: RoomFacts, in snapshot: borrowing Store) throws(StoreFailure)
        -> [ServerName]
    {
        var joined = try facts.members(of: room, in: snapshot).members.filter { $0.membership == .join }.map(\.user)
        if !joined.contains(facts.account), case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) {
            joined.append(facts.account)
        }
        let acl: ServerACLDisplay? =
            switch try ServerACLDisplay.read(of: room, in: snapshot) {
            case .known(let known): known
            case .confirmedAbsent, .unknown, .unavailable: nil
            }
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return chosen(joined: joined, power: { _ in nil }, acl: acl)
        }
        let own: UserNid? =
            switch try snapshot.lookup(facts.account) {
            case .interned(let user): user
            case .notInterned: nil
            }
        let context = try UnreadPushContext.read(
            room: nid, account: facts.account, own: own, presence: try RoomMetaStore.presence(of: nid, in: snapshot), in: snapshot)
        guard case .known(let levels) = context.levels, case .known(let creators) = context.creators else {
            return chosen(joined: joined, power: { _ in nil }, acl: acl)
        }
        return chosen(joined: joined, power: { levels.effectivePower(of: $0, creators: creators) }, acl: acl)
    }

    /// The server of the most powerful member at or above `anchorLevel`; of several with that power, the one whose
    /// server name sorts first.
    private static func anchor(among members: [UserId], power: (UserId) -> EffectivePower?) -> ServerName? {
        var best: UserId?
        var bestPower = EffectivePower.level(anchorLevel)
        for member in members {
            guard let memberPower = power(member), memberPower.satisfies(anchorLevel) else {
                continue
            }
            let better = best.map { current in
                memberPower > bestPower || (memberPower == bestPower && member.server.rawValue < current.server.rawValue)
            } ?? true
            if better {
                best = member
                bestPower = memberPower
            }
        }
        return best?.server
    }

    /// Whether a link may name `server`: not an IP literal, and allowed by the room's ACL when it has one.
    static func isEligible(_ server: ServerName, acl: ServerACLDisplay?) -> Bool {
        guard !ServerACLDisplay.isIPLiteral(ServerACLDisplay.host(of: server.rawValue)) else {
            return false
        }
        return acl?.permits(server) ?? true
    }
}
