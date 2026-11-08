import FabricAccount
import FabricCore
import FabricStore
import FabricTestTime

/// An account's sealing-key item in a `KeychainDouble` and a custodian over it, with no file at all: the starting
/// point of the tests that only talk to the Keychain (the mirror's refusals, the pending-logout item), and the part of
/// `CustodyFixture` below its store.
///
/// The custodian measures its Keychain deadlines on `keychainClock`, a manual time source of its own that nothing
/// advances but a test about a deadline. Every call therefore ends with the double's answer however busy the machine
/// is, and a deadline test moves exactly the production bound (50 ms at launch, 2 s in the background). The clock is
/// kept apart from any clock the code under test sleeps on (a backoff, a refresh), so a wait for that clock's sleepers
/// never counts a Keychain deadline.
///
/// The item bytes and the key check are built here from EI 1.6's layout with CryptoKit, independently of FabricAccount's
/// own codec, so the tests check the codec against the documented layout.
struct KeychainFixture {
    /// The account.
    let account: AccountKey
    /// The store the item names; no store file exists unless a fixture on top creates it.
    let storeID: StoreID
    /// The sealing key's bytes.
    let keyBytes: [UInt8]
    /// The Keychain.
    let keychain: KeychainDouble
    /// The clocks of the custodian's Keychain deadlines.
    let keychainClock: ManualTimeSource
    /// The custodian over the double.
    let custodian: KeyCustodian
    /// The namespace of the test run's items.
    let namespace: KeychainNamespace
    /// The sealing-key item's name.
    let item: KeychainItemName

    /// The account's item at watermark 0 for a new store ID, under a custodian whose deadlines run on `keychainClock`.
    static func make(keychainClock: ManualTimeSource = ManualTimeSource()) throws -> KeychainFixture {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let keychain = KeychainDouble()
        let namespace = KeychainNamespace.testRun("unit")
        let fixture = KeychainFixture(
            account: account, storeID: StoreID.random(), keyBytes: (0..<32).map { UInt8(($0 * 7 + 3) % 256) },
            keychain: keychain, keychainClock: keychainClock,
            custodian: KeyCustodian(backend: keychain, namespace: namespace, time: keychainClock.timeSource),
            namespace: namespace, item: namespace.sealingKeyItem(account))
        keychain.overwrite(fixture.item, with: fixture.itemBytes(watermark: 0))
        return fixture
    }

    /// The custodian of another process on the same Mac: its own slots and lanes over the same keychain, its deadlines
    /// on the same Keychain clock.
    func anotherCustodian() -> KeyCustodian {
        KeyCustodian(backend: keychain, namespace: namespace, time: keychainClock.timeSource)
    }

    /// The pending-logout item's name.
    var pendingLogoutItem: KeychainItemName {
        namespace.pendingLogoutItem(account)
    }

    /// HMAC-SHA-256(key, "fabric.sealing.check" ‖ store ID), computed with CryptoKit.
    var expectedKeyCheck: [UInt8] {
        CryptoOracle.keyCheck(key: keyBytes, storeID: storeID)
    }

    /// The store as the watermark mirror names it: its ID and the CryptoKit key check of the fixture's key.
    func mirroredStore() throws -> MirroredStore {
        MirroredStore(storeID: storeID, keyCheck: try KeyCheck(bytes: expectedKeyCheck))
    }

    /// EI 1.6's item layout: version 1, store ID, key, big-endian watermark.
    func itemBytes(watermark: UInt64, storeID other: StoreID? = nil, key: [UInt8]? = nil) -> [UInt8] {
        let counter = (0..<8).reversed().map { UInt8(truncatingIfNeeded: watermark >> (UInt64($0) * 8)) }
        return [1] + (other ?? storeID).bytes + (key ?? keyBytes) + counter
    }

    /// The watermark the item records now, read from its bytes.
    var keychainWatermark: UInt64? {
        keychain.value(of: item).map { $0.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
    }
}
