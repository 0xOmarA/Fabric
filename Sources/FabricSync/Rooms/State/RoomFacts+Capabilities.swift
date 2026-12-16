package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import Synchronization

/// DC 9.7's read of what the account may do in a room: the room's version, `m.room.create` and `m.room.power_levels`
/// from its current state, the account's own membership and the room's encryption, put through `RoomCapabilities`, with
/// whether the room turned link previews off (`RoomLinkPreviews`).
extension RoomFacts {
    /// The account's capabilities in `room` now.
    ///
    /// The power inputs are unknown while the create event or the power levels have not arrived (a room the store has
    /// not seen, a lazy or partial snapshot that cannot prove the power levels absent), and when a stored event does not
    /// read: an invalid power-levels event (string levels in version 10 or later, a version 12 creator in `users`), a
    /// create event of a version this build does not know. A room whose complete state proves it has no power levels
    /// reads the version's defaults.
    package func capabilities<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> RoomCapabilities {
        try capabilities(of: room, in: txn, memo: RoomPowerMemo())
    }

    /// The account's capabilities in `room` now, reusing what `memo` parsed when the create and power-levels rows are
    /// the ones it saw, byte for byte (DC 9.7: memoised by the state rows' versions). The membership and encryption are
    /// read every time; they are single rows.
    package func capabilities<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T, memo: RoomPowerMemo) throws(StoreFailure)
        -> RoomCapabilities
    {
        let membership = CapabilityMembership(try ownMembership(of: room, in: txn))
        let encryption = CapabilityEncryption(try encryption(of: room, in: txn))
        let previews = RoomLinkPreviews(try state(RoomLinkPreviews.stateType, of: room, in: txn))
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return RoomCapabilities(
                user: account, powerReading: .unknown(.notYetLoaded), membership: membership, encryption: encryption, linkPreviews: previews)
        }
        let rows = PowerRows(
            create: try PowerRowVersion.read(StateTypes.create, of: nid, coverage: meta.stateCoverage, in: txn),
            powerLevels: try PowerRowVersion.read(StateTypes.powerLevels, of: nid, coverage: meta.stateCoverage, in: txn))
        let power = try memo.reading(of: room, rows: rows)
        let upgrade: RoomUpgradeFact = try RoomUpgradeLinks.read(room, account: account, in: txn).successor == nil ? .notUpgraded : .upgraded
        return RoomCapabilities(user: account, powerReading: power, membership: membership, encryption: encryption, upgrade: upgrade, linkPreviews: previews)
    }
}

/// The power inputs DC 9.7 parsed, by room, kept for one account store's reader (a live query, a chooser walking the
/// rooms): the next read of a room whose create and power-levels rows are unchanged takes the parsed value instead of
/// parsing the events again, so a commit that changes other state costs two row reads.
///
/// Rows are compared by their stored bytes and validity, which a redaction or a revalidation changes, so the memo never
/// answers for content it did not parse. One memo serves one store: rows of two stores are never compared.
///
/// ```swift
/// let memo = RoomPowerMemo()
/// let capabilities = try facts.capabilities(of: room, in: snapshot, memo: memo)
/// ```
package final class RoomPowerMemo: Sendable {
    /// The parsed inputs by room.
    private let entries = Mutex<[RoomId: PowerMemoEntry]>([:])
    /// How many readings were computed rather than reused (tests and diagnostics).
    private let computed = Atomic<Int>(0)

    /// An empty memo.
    package init() {}

    /// How many readings were computed rather than reused.
    package var computations: Int {
        computed.load(ordering: .relaxed)
    }

    /// The reading of `room`'s `rows`: the memoised one when the rows are unchanged, else parsed and kept.
    func reading(of room: RoomId, rows: PowerRows) throws(StoreFailure) -> RoomPowerReading {
        if let kept = entries.withLock({ $0[room] }), kept.rows == rows {
            return kept.reading
        }
        let reading = try rows.reading()
        computed.add(1, ordering: .relaxed)
        entries.withLock { $0[room] = PowerMemoEntry(rows: rows, reading: reading) }
        return reading
    }
}

/// One room's memoised power inputs.
struct PowerMemoEntry: Sendable {
    /// The rows they were parsed from.
    let rows: PowerRows
    /// What they read as.
    let reading: RoomPowerReading
}

/// The two state rows the power inputs come from.
struct PowerRows: Sendable, Equatable {
    /// `m.room.create`.
    let create: PowerRowVersion
    /// `m.room.power_levels`.
    let powerLevels: PowerRowVersion

    /// What the rows read as under the create event's version.
    func reading() throws(StoreFailure) -> RoomPowerReading {
        let creation: PowerCreation
        switch try PowerCreation.read(create) {
        case .read(let read): creation = read
        case .unknown(let reason): return .unknown(reason)
        }
        switch powerLevels {
        case .absent(.confirmed):
            return .known(RoomPowerFacts(rules: creation.rules, creators: creation.creators, levels: creation.rules.powerLevelsWithoutEvent()))
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        case .stored(.valid, let raw):
            guard let content = try raw.root()["content"], content.kind == .object,
                let levels = try? creation.rules.powerLevels(from: content, creators: creation.creators)
            else {
                return .unknown(.partialData)
            }
            return .known(RoomPowerFacts(rules: creation.rules, creators: creation.creators, levels: levels))
        case .stored:
            return .unknown(.partialData)
        }
    }
}

/// One state key's row as the memo compares it.
enum PowerRowVersion: Sendable, Equatable {
    /// A stored event with its validity and bytes.
    case stored(FabricStore.StateContentValidity, StoredEventBytes)
    /// No row: what the room's coverage says of its absence.
    case absent(StateKeyAbsence)

    /// The row of `type` (state key `""`) in `room`.
    static func read<T: RoomStateQuerying & ~Copyable>(_ type: String, of room: RoomNid, coverage: RoomStateCoverage, in txn: borrowing T)
        throws(StoreFailure) -> PowerRowVersion
    {
        if let row = try txn.query(RoomStateSQL.contentByKey, Parameters(room, type, "")).first {
            return .stored(row.validity, StoredEventBytes(bytes: row.raw))
        }
        guard let eventType = try? EventType(type) else {
            return .absent(.unknown(.partialData))
        }
        return .absent(coverage.absence(of: eventType))
    }
}

/// A stored event's bytes (its redacted form once redacted).
struct StoredEventBytes: Sendable, Equatable {
    /// The bytes.
    let bytes: [UInt8]

    /// The parsed event; bytes the store wrote but that no longer parse are store damage (DC 2.2).
    func root() throws(StoreFailure) -> JSONView {
        do {
            return try RawJSON(bytes: bytes).document().root
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
    }
}

/// The version rules and creators of a room's create event.
struct PowerCreation: Sendable {
    /// The version's rules.
    let rules: RoomVersionRules
    /// The creators.
    let creators: RoomCreators

    /// The creation `row` states, or why it does not read: no create event yet, an invalid one, or a version this
    /// build does not know.
    static func read(_ row: PowerRowVersion) throws(StoreFailure) -> PowerCreationReading {
        switch row {
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        case .absent(.confirmed), .stored(.invalidTreatedAbsent, _):
            return .unknown(.partialData)
        case .stored(.valid, let raw):
            let root = try raw.root()
            guard let content = root["content"], content.kind == .object, case .known(let version)? = StateValidationRules.version(of: content),
                let sender = try? root.decode(UserId.self, at: "sender"), let creators = try? version.rules.creators(createSender: sender, content: content)
            else {
                return .unknown(.partialData)
            }
            return .read(PowerCreation(rules: version.rules, creators: creators))
        }
    }
}

/// A create event's reading.
enum PowerCreationReading: Sendable {
    /// The creation.
    case read(PowerCreation)
    /// Not known, for this reason.
    case unknown(UnknownReason)
}
