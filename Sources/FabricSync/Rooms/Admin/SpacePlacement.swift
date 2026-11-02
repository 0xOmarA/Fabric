package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Placing a room in a space and taking it out (W4.2, W12.2; R058, R139; `spaces.md` "Managing rooms/spaces included in
/// a space"): the one headless entry point every surface that adds or removes a space's room calls. It decides, from
/// one snapshot of the account store, the shared-document edits to queue and what it could not do, and refuses before
/// anything is queued what the room's rules or the spec forbid.
///
/// Placing room R in space S writes S's `m.space.child` for R. It also writes R's `m.space.parent` for S when the
/// account may send that state in R ("In most cases, both the child and parent relationship should be defined"),
/// canonical only when the store knows no other canonical parent of R ("Only one canonical parent should exist"); when
/// it may not, the outcome says the parent half was not written. Each `via` lists servers likely to stay in the room it
/// leads to: the account's own server first, then the servers of the room's joined members by how many members each
/// has, at most three, never empty. An existing child's `order` and `suggested` are kept.
///
/// Removing writes `{}` to S's `m.space.child` for R ("omitting the `via` key"), and to R's `m.space.parent` for S when
/// the store holds one and the account may change it.
///
/// ```swift
/// let decision = try SpacePlacement(user: me).placing(room, in: space, in: snapshot)
/// if case .plan(let plan) = decision { for edit in plan.edits { try await submit(EditSharedDocumentCommand(try KeyedDocumentEdit(edit))) } }
/// ```
package struct SpacePlacement: Sendable {
    /// The most servers one `via` lists.
    package static let maximumVia = 3

    /// The account's user.
    package let user: UserId

    /// A placement acting as `user`.
    package init(user: UserId) {
        self.user = user
    }

    /// The edits that place `room` in `space`, or why it is refused.
    package func placing(_ room: RoomId, in space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpacePlacementDecision {
        if let refusal = try refusal(placing: room, in: space, in: snapshot) {
            return .refused(refusal)
        }
        let current = try childContent(of: room, in: space, in: snapshot)
        let fields: SpaceChildFields
        do {
            fields = try SpaceChildFields(
                via: try via(into: room, in: snapshot), order: current?.order.flatMap(SpaceOrderString.init),
                suggestion: current?.suggested == true ? .suggested : .notSuggested)
        } catch {
            return .refused(.noServer)
        }
        var edits: [SharedDocumentEdit] = [.spaceChild(space: space, child: room, .set(fields))]
        let parent: ParentHalf
        switch try verdict(sending: SpacePlacement.parentType, stateKey: space.rawValue, in: room, in: snapshot) {
        case .allowed:
            let rank: SpaceParentRank = try otherCanonicalParent(of: room, than: space, in: snapshot) ? .secondary : .canonical
            do {
                edits.append(.spaceParent(child: room, parent: space, .set(try SpaceParentFields(via: try via(into: space, in: snapshot), canonical: rank))))
            } catch {
                return .refused(.noServer)
            }
            parent = .written(rank)
        case .denied(let denial):
            parent = .notWritten(.denied(denial))
        case .unknown(let missing):
            parent = .notWritten(.unknown(missing))
        }
        return .plan(SpacePlacementPlan(edits: edits, parent: parent))
    }

    /// The edits that take `room` out of `space`, or why it is refused.
    package func removing(_ room: RoomId, from space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpacePlacementDecision {
        if case .denied(let denial) = try verdict(sending: SpacePlacement.childType, stateKey: room.rawValue, in: space, in: snapshot) {
            return .refused(.belowChildLevel(denial))
        }
        var edits: [SharedDocumentEdit] = [.spaceChild(space: space, child: room, .remove)]
        let parent: ParentHalf
        guard try parentClaim(of: room, naming: space, in: snapshot) != nil else {
            return .plan(SpacePlacementPlan(edits: edits, parent: .notWritten(.noneStored)))
        }
        switch try verdict(sending: SpacePlacement.parentType, stateKey: space.rawValue, in: room, in: snapshot) {
        case .allowed:
            edits.append(.spaceParent(child: room, parent: space, .remove))
            parent = .removed
        case .denied(let denial):
            parent = .notWritten(.denied(denial))
        case .unknown(let missing):
            parent = .notWritten(.unknown(missing))
        }
        return .plan(SpacePlacementPlan(edits: edits, parent: parent))
    }

    /// Why a room not created yet could not be placed in `space`, or nil: a target that is not a space, or an account
    /// below the space's `m.space.child` level. New Room asks before it creates a room inside a space.
    package func refusalOfNewChild(in space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpacePlacementRefusal? {
        guard try isSpace(space, in: snapshot) else {
            return .notASpace
        }
        if case .denied(let denial) = try verdict(sending: SpacePlacement.childType, stateKey: "", in: space, in: snapshot) {
            return .belowChildLevel(denial)
        }
        return nil
    }

    /// Why placing `room` in `space` is refused, or nil: a space in itself, a target that is not a space, a loop
    /// (`spaces.md`: "loops are disallowed"), or an account below the space's `m.space.child` level.
    private func refusal(placing room: RoomId, in space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpacePlacementRefusal? {
        guard room != space else {
            return .spaceInItself
        }
        guard try isSpace(space, in: snapshot) else {
            return .notASpace
        }
        if try SpaceChildren.descendants(of: room, in: snapshot).contains(space) {
            return .wouldLoop
        }
        if case .denied(let denial) = try verdict(sending: SpacePlacement.childType, stateKey: room.rawValue, in: space, in: snapshot) {
            return .belowChildLevel(denial)
        }
        return nil
    }

    /// The servers to reach `room` through: the own server, then the joined members' servers by member count (ties by
    /// name), at most `maximumVia`.
    package func via(into room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [ServerName] {
        var counts: [ServerName: Int] = [:]
        for member in try RoomFacts(account: user).members(of: room, in: snapshot).members where member.membership == .join {
            counts[member.user.server, default: 0] += 1
        }
        counts[user.server] = nil
        let ranked = counts.sorted { left, right in
            left.value != right.value ? left.value > right.value : left.key.rawValue < right.key.rawValue
        }
        return Array(([user.server] + ranked.map(\.key)).prefix(Self.maximumVia))
    }

    /// What the account's capabilities in `room` answer for sending `type` under `stateKey`.
    private func verdict(sending type: String, stateKey: String, in room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> CapabilityVerdict
    {
        guard let eventType = try? EventType(type) else {
            return .unknown(.power(.partialData))
        }
        return try RoomFacts(account: user).capabilities(of: room, in: snapshot).sendState(eventType, stateKey: stateKey)
    }

    /// Whether `room`'s create event names the space type.
    private func isSpace(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .content(let view) = try RoomFacts(account: user).state(StateTypes.create, of: room, in: snapshot) else {
            return false
        }
        return (try? view.decode(String.self, at: JSONKey("type"))) == "m.space"
    }

    /// The current `m.space.child` content of `room` in `space`, nil when absent or unreadable.
    private func childContent(of room: RoomId, in space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpaceChildContent? {
        guard case .content(let view) = try RoomFacts(account: user).state(SpacePlacement.childType, stateKey: room.rawValue, of: space, in: snapshot)
        else {
            return nil
        }
        return try? SpaceChildContent(json: view)
    }

    /// `room`'s `m.space.parent` content naming `space` with a non-empty `via`, nil when there is none.
    private func parentClaim(of room: RoomId, naming space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SpaceParentContent? {
        guard case .content(let view) = try RoomFacts(account: user).state(SpacePlacement.parentType, stateKey: space.rawValue, of: room, in: snapshot),
            let content = try? SpaceParentContent(json: view), content.via?.isEmpty == false
        else {
            return nil
        }
        return content
    }

    /// Whether the store holds a canonical `m.space.parent` of `room` naming a space other than `space`.
    private func otherCanonicalParent(of room: RoomId, than space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return false
        }
        for key in try RoomSettingsReading.stateKeys(room: nid, type: SpacePlacement.parentType, in: snapshot) where key != space.rawValue {
            if let other = try? RoomId(key), try parentClaim(of: room, naming: other, in: snapshot)?.canonical == true {
                return true
            }
        }
        return false
    }

    /// `m.space.child`.
    static let childType = "m.space.child"
    /// `m.space.parent`.
    static let parentType = "m.space.parent"
}

/// What a placement or removal decided.
package enum SpacePlacementDecision: Sendable, Equatable {
    /// Queue these edits.
    case plan(SpacePlacementPlan)
    /// Nothing is queued, for this reason.
    case refused(SpacePlacementRefusal)
}

/// The edits of one placement or removal, and what became of its parent half.
package struct SpacePlacementPlan: Sendable, Equatable {
    /// The edits, the space's child event first.
    package let edits: [SharedDocumentEdit]
    /// What happens to the room's `m.space.parent` event.
    package let parent: ParentHalf

    /// A plan of its parts.
    package init(edits: [SharedDocumentEdit], parent: ParentHalf) {
        self.edits = edits
        self.parent = parent
    }
}

/// What a placement does to the room's own `m.space.parent` event.
package enum ParentHalf: Sendable, Equatable {
    /// It is written, with this rank.
    case written(SpaceParentRank)
    /// It is cleared.
    case removed
    /// It is left as it is, for this reason.
    case notWritten(ParentHalfReason)
}

/// Why the parent half of a placement is left alone.
package enum ParentHalfReason: Sendable, Equatable {
    /// The room's rules refuse the account the `m.space.parent` state (or it is not joined to the room).
    case denied(CapabilityDenial)
    /// The room's power levels or the account's membership are not known.
    case unknown(CapabilityUnknown)
    /// The room holds no `m.space.parent` naming the space, so there is nothing to clear.
    case noneStored
}

/// Why a placement was refused before anything was queued.
package enum SpacePlacementRefusal: Error, Sendable, Equatable {
    /// A space cannot contain itself.
    case spaceInItself
    /// The room is already a known ancestor of the space: adding it would make a loop.
    case wouldLoop
    /// The target is not a space (its create event names no `m.space` type, or is not stored).
    case notASpace
    /// The account may not send `m.space.child` in the space.
    case belowChildLevel(CapabilityDenial)
    /// No server could be named for `via` (never the case: the own server is always first).
    case noServer
}
