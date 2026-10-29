import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The stored sharing-policy setting (EI 1.5, 1.18; the W6.2 repair A44): every policy round-trips as the account's
/// choice and as a room's override, clearing an override returns the room to the account, and a stored code this
/// build does not know is refused as a corrupt row instead of being read as some looser policy.
@Suite(.scratchDirectory)
struct SharingPolicyStoreTests {
    /// The room of the overrides.
    static let room = try! RoomId("!policy:fabric.test")

    /// Each policy reads back as the account's choice and as the room's override, the effective policy follows the
    /// override, and a cleared override leaves the room inheriting the account's choice.
    @Test func storedPolicyRoundTripsEveryCase() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let before = try await unit.read { txn throws(StoreFailure) in try SharingPolicyStore.settings(of: Self.room, in: txn) }

        // Act
        var read: [SharingPolicySettings] = []
        for policy in SharingPolicy.allCases {
            read.append(
                try await unit.write { txn throws(StoreFailure) in
                    try SharingPolicyStore.setAccount(policy, in: &txn)
                    try SharingPolicyStore.setOverride(policy, room: Self.room, in: &txn)
                    return try SharingPolicyStore.settings(of: Self.room, in: txn)
                })
        }
        let cleared = try await unit.write { txn throws(StoreFailure) in
            try SharingPolicyStore.clearOverride(room: Self.room, in: &txn)
            return try SharingPolicyStore.settings(of: Self.room, in: txn)
        }

        // Assert
        #expect(before == SharingPolicySettings(account: .notChosen, room: .inheritsAccount))
        #expect(read == SharingPolicy.allCases.map { SharingPolicySettings(account: .chosen($0), room: .overrides($0)) })
        #expect(cleared == SharingPolicySettings(account: .chosen(.verifiedUsersOnly), room: .inheritsAccount))
    }

    /// A stored code no build defines makes the account's choice, and a room's override, a store fault.
    @Test func anUnknownStoredPolicyIsRefused() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let other = try RoomId("!other:fabric.test")
        try await unit.write { txn throws(StoreFailure) in
            try txn.execute(UnknownAccountPolicyWrite.insert, NoBindings(), effect: .bookkeeping)
            try txn.execute(UnknownRoomPolicyWrite.insert, try txn.intern(other), effect: .bookkeeping)
        }

        // Act
        let account = await Self.failure { () async throws -> AccountSharingPolicy in
            try await unit.read { txn throws(StoreFailure) in try SharingPolicyStore.account(in: txn) }
        }
        let override = await Self.failure { () async throws -> SharingPolicySettings in
            try await unit.read { txn throws(StoreFailure) in try SharingPolicyStore.settings(of: other, in: txn) }
        }

        // Assert
        #expect(account == .corruptRow)
        #expect(override == .corruptRow)
    }

    /// The kind of store failure `body` threw, if any.
    private static func failure<Value>(_ body: () async throws -> Value) async -> ReadOutcome {
        do {
            _ = try await body()
            return .read
        } catch let failure as StoreFailure {
            guard case .corruptRow = failure else {
                return .otherFailure
            }
            return .corruptRow
        } catch {
            return .otherFailure
        }
    }
}

/// How a read of the setting ended.
private enum ReadOutcome: Sendable, Equatable {
    /// It returned a value.
    case read
    /// It threw `corruptRow`.
    case corruptRow
    /// It threw anything else.
    case otherFailure
}

/// Writes a policy code no build defines as the account's choice.
private enum UnknownAccountPolicyWrite: StoreStatement {
    /// The insert.
    case insert

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "INSERT INTO sharing_policy_account (id, policy) VALUES (1, 9)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes a policy code no build defines as one room's override.
private enum UnknownRoomPolicyWrite: StoreStatement {
    /// The insert.
    case insert

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "INSERT INTO sharing_policy_room (room_nid, policy) VALUES (?, 9)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
