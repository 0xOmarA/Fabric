import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// The devices a server lists wrongly (EI 1.14, module version 14): a `/keys/query` answer whose object under one device ID
/// names another device, or carries no self-signature, is kept per user with why, and never stored as a device; the next
/// answer replaces the user's rows, and untracking the user forgets them.
@Suite(.scratchDirectory)
struct WrongListingTests {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")
    /// His real laptop.
    static let laptop = try! DeviceId("LAPTOP")
    /// The ID the server lists the laptop's object under.
    static let odd = try! DeviceId("ODD")
    /// An ID listed with an unsigned object.
    static let bare = try! DeviceId("BARE")

    /// The first answer lists the laptop rightly, its object again under ODD, and BARE's object without its
    /// signatures: ODD is kept as a device mismatch and BARE as unsigned, only the laptop is stored. The second answer
    /// lists the laptop alone: the rows go. A third lists ODD again, and untracking bob forgets it.
    @Test func aRefusedListingIsKeptWithWhyUntilTheListChangesOrTheUserIsUntracked() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let laptopObject = try Self.object(for: Self.laptop)
        let bareObject = try Self.unsigned(Self.object(for: Self.bare))
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([Self.bob], in: &txn) }

        // Act
        let first = try await Self.answer([Self.laptop: laptopObject, Self.odd: laptopObject, Self.bare: bareObject], unit: unit)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.markDirty([Self.bob], in: &txn) }
        let second = try await Self.answer([Self.laptop: laptopObject], unit: unit)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.markDirty([Self.bob], in: &txn) }
        let third = try await Self.answer([Self.laptop: laptopObject, Self.odd: laptopObject], unit: unit)
        let untracked = try await unit.write { txn throws(StoreFailure) -> [WrongListing] in
            try tracker.untrack([Self.bob], in: &txn)
            return try WrongListingStore.listings(of: try txn.intern(Self.bob), in: txn)
        }

        // Assert
        #expect(
            first.listings == [WrongListing(device: "BARE", refusal: .unsigned), WrongListing(device: "ODD", refusal: .deviceMismatch)])
        #expect(first.devices == ["LAPTOP"])
        #expect(second.listings.isEmpty)
        #expect(third.listings == [WrongListing(device: "ODD", refusal: .deviceMismatch)])
        #expect(untracked.isEmpty)
    }

    /// The laptop is stored from a right listing; a later answer lists ODD's object under the laptop's own ID. The laptop
    /// keeps its known keys, as a known device listed with other keys does, and is no wrongly listed device: it still
    /// reads what is sent, so nothing may say it cannot.
    @Test func aKnownDeviceListedWronglyLaterKeepsItsKeysAndIsNotCounted() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let laptopObject = try Self.object(for: Self.laptop)
        let oddObject = try Self.object(for: Self.odd)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([Self.bob], in: &txn) }
        _ = try await Self.answer([Self.laptop: laptopObject], unit: unit)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.markDirty([Self.bob], in: &txn) }

        // Act
        let after = try await Self.answer([Self.laptop: oddObject], unit: unit)

        // Assert
        #expect(after.listings.isEmpty)
        #expect(after.devices == ["LAPTOP"])
    }

    /// A refused listing is named in the log as the unified log keeps it (private values hidden): which user's which
    /// device gets no keys, and which check refused it, so the account's own exported log tells why a person cannot read.
    @Test func aRefusedListingNamesTheUserTheDeviceAndTheCheckInTheLog() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let bareObject = try Self.unsigned(Self.object(for: Self.bare))
        let broken: JSONValue = ["user_id": .string(Self.bob.rawValue), "device_id": "BROKEN"]
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([Self.bob], in: &txn) }

        // Act
        let lines = try await LogTap.listen { tap in
            _ = try await Self.answer([Self.bare: bareObject, try DeviceId("BROKEN"): broken], unit: unit)
            return tap.records.filter { $0.category == .crypto && $0.publicText.contains("of \(Self.bob.rawValue) gets no room keys") }
                .map(\.publicText)
        }

        // Assert
        #expect(
            lines.contains(
                "device BARE of @bob:fabric.test gets no room keys: its keys don't check out (its listing is not signed by its own key; check unsigned)"))
        #expect(
            lines.contains(
                "device BROKEN of @bob:fabric.test gets no room keys: its keys don't check out (its listing does not decode, at /algorithms: missing)"))
    }

    /// Applies an answer listing `listed` for bob to his pending query; bob's wrongly listed and stored devices after it.
    private static func answer(_ listed: [DeviceId: JSONValue], unit: CoreUnitStore) async throws -> (listings: [WrongListing], devices: [String]) {
        var devices: [DeviceId: Decoded<DeviceKeysObject>] = [:]
        for (id, object) in listed {
            devices[id] = Decoded<DeviceKeysObject>.decode(from: try JSONDocument.parse(object.encoded()).root)
        }
        let result = DeviceKeysQueryResult(failedServers: [], devices: [bob: devices], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
        return try await unit.write { txn throws(StoreFailure) in
            let issued = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            _ = try DeviceQueryApplication.apply(result, to: issued, validation: .never, in: &txn)
            let nid = try txn.intern(bob)
            return (try WrongListingStore.listings(of: nid, in: txn), try DeviceStore.devices(of: nid, in: txn).map(\.id.rawValue).sorted())
        }
    }

    /// A self-signed `device_keys` object of bob's device `device`.
    private static func object(for device: DeviceId) throws -> JSONValue {
        let identity = try DeviceIdentity.generate(for: OwnDevice(user: bob, device: device, account: try AccountKey("00000000000000000000000000000000")))
        return try JSONDocument.parse(identity.deviceKeys).root.value()
    }

    /// `object` with its signatures emptied: it still decodes, and fails only its self-signature.
    private static func unsigned(_ object: JSONValue) -> JSONValue {
        guard case .object(let members) = object else {
            return object
        }
        return .object(JSONObject(members: members.members.map { $0.key == "signatures" ? JSONObject.Member(key: "signatures", value: .object(JSONObject())) : $0 }))
    }
}
