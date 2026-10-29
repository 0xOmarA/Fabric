@testable import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The Keychain gateway (EI 1.6): deadlines, one outstanding read per item, the OSStatus table, and items that
/// another process overwrote (K2, K5; C6).
@Suite(.scratchDirectory)
struct KeyCustodianTests {
    /// Every status EI 1.6's table names lands in its class, `errSecItemNotFound` is the only "no item", and an
    /// unnamed status (here `-25244`, a deletion refused to an unlisted application, and `-34018`) is a transient
    /// unavailability with its code, never absence.
    @Test func statusTableKeepsUnavailableApartFromAbsent() {
        // Arrange
        let statuses: [Int32] = [0, -25300, -25299, -25308, -25293, -128, -25294, -25307, -25291, -25244, -34018]

        // Act
        let outcomes = statuses.map { KeychainStatus($0).outcome }

        // Assert
        #expect(
            outcomes == [
                .success, .itemNotFound, .duplicateItem, .unavailable(.interactionRequired), .unavailable(.denied),
                .unavailable(.denied), .unavailable(.transient(code: -25294)), .unavailable(.transient(code: -25307)),
                .unavailable(.transient(code: -25291)), .unavailable(.transient(code: -25244)),
                .unavailable(.transient(code: -34018)),
            ])
    }

    /// A key created for a new store is stored in EI 1.6's layout (version 1, store ID, key, watermark 0), its
    /// returned key check is CryptoKit's HMAC of the documented label and store ID under the stored key, and a
    /// second creation is refused without touching the first item.
    @Test func createdKeyUsesTheDocumentedLayoutAndIsNeverReplaced() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        fixture.keychain.removeBehindTheBack(fixture.item)
        let creator = SealingKeyCreator(custodian: fixture.custodian)

        // Act
        let created = try await creator.createSealingKey(fixture.account, storeID: fixture.storeID)
        let stored = try #require(fixture.keychain.value(of: fixture.item))
        let second = await captured { () async throws(CustodyFailure) in
            try await creator.createSealingKey(fixture.account, storeID: fixture.storeID)
        }

        // Assert
        #expect(stored.count == 57)
        #expect(stored.first == 1)
        #expect(Array(stored[1..<17]) == fixture.storeID.bytes)
        #expect(Array(stored[49..<57]) == Array(repeating: 0, count: 8))
        #expect(created.keyCheck.bytes == CryptoOracle.keyCheck(key: Array(stored[17..<49]), storeID: fixture.storeID))
        #expect(throws: CustodyFailure.duplicateItem) { try second.get() }
        #expect(fixture.keychain.value(of: fixture.item) == stored)
    }
}

/// Items another process overwrote (K5) and callers cancelled while their Keychain call is outstanding, over a
/// custodian whose deadlines run on the fixture's Keychain clock: no deadline passes unless a test moves it, so every
/// answer is the double's.
@Suite(.scratchDirectory)
struct KeyCustodianItemTests {
    /// An item another process overwrote (K5) is a mismatch, never a new key: a value naming another store or holding
    /// another key keeps the store at `keyMissing(.mismatched)`, creating a key for the account is refused as a
    /// duplicate, the mirror refuses to rewrite it, the foreign bytes stay exactly as written, no update or deletion
    /// reaches the keychain and no key is published.
    @Test func anItemAnotherProcessOverwroteIsAMismatchAndNeverReplacedByANewKey() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let otherStore = try StoreID(bytes: Array(repeating: 0xEE, count: 16))
        let otherKey = Array(repeating: UInt8(0x5A), count: 32)
        let foreignStoreBytes = fixture.itemBytes(watermark: 9, storeID: otherStore)
        let foreignKeyBytes = fixture.itemBytes(watermark: 9, key: otherKey)
        let creator = SealingKeyCreator(custodian: fixture.custodian)
        let store = try fixture.mirroredStore()

        // Act
        fixture.keychain.overwrite(fixture.item, with: foreignStoreBytes)
        let otherStoreVerdict = await fixture.custody.check(fixture.account, deadline: .launch)
        let refusedCreate = await captured { () async throws(CustodyFailure) in
            try await creator.createSealingKey(fixture.account, storeID: fixture.storeID)
        }
        let refusedMirror = await captured { () async throws(MirrorWriteFailure) in
            try await fixture.custodian.maintainer.recordWatermark(CustodyWatermark(12), for: fixture.account, store: store)
        }
        let afterStoreOverwrite = fixture.keychain.value(of: fixture.item)
        fixture.keychain.overwrite(fixture.item, with: foreignKeyBytes)
        let otherKeyVerdict = await fixture.custody.check(fixture.account, deadline: .launch)

        // Assert
        #expect(otherStoreVerdict == .keyMissing(.mismatched(.otherStore)))
        #expect(otherKeyVerdict == .keyMissing(.mismatched(.keyCheckFailed)))
        #expect(throws: CustodyFailure.duplicateItem) { try refusedCreate.get() }
        #expect(throws: MirrorWriteFailure.itemLost(.mismatched(.otherStore))) { try refusedMirror.get() }
        #expect(afterStoreOverwrite == foreignStoreBytes)
        #expect(fixture.keychain.value(of: fixture.item) == foreignKeyBytes)
        #expect(fixture.keychain.counts.updates == 0)
        #expect(fixture.keychain.counts.deletes == 0)
        #expect(fixture.custodian.sealingKey(for: fixture.account).isUnavailable)
    }

    /// An item that names this store but holds another key (K5) fails the store's key check, so the watermark mirror
    /// refuses it as `keyCheckFailed` and leaves the foreign bytes exactly as written without an update, while the
    /// same write over the store's own item goes through and records the new watermark (EI 1.6: a mismatched item is
    /// never overwritten). Only the Keychain is involved, so the fixture has no store at all.
    @Test func theMirrorRefusesAnItemNamingThisStoreUnderAnotherKeyAndWritesItsOwn() async throws {
        // Arrange
        let fixture = try KeychainFixture.make()
        let store = try fixture.mirroredStore()
        let foreignKeyBytes = fixture.itemBytes(watermark: 3, key: Array(repeating: UInt8(0x5A), count: 32))
        fixture.keychain.overwrite(fixture.item, with: foreignKeyBytes)

        // Act
        let refused = await captured { () async throws(MirrorWriteFailure) in
            try await fixture.custodian.maintainer.recordWatermark(CustodyWatermark(12), for: fixture.account, store: store)
        }
        let afterRefusal = fixture.keychain.value(of: fixture.item)
        let updatesAfterRefusal = fixture.keychain.counts.updates
        fixture.keychain.overwrite(fixture.item, with: fixture.itemBytes(watermark: 3))
        let accepted = try await fixture.custodian.maintainer.recordWatermark(
            CustodyWatermark(12), for: fixture.account, store: store)

        // Assert
        #expect(throws: MirrorWriteFailure.itemLost(.mismatched(.keyCheckFailed))) { try refused.get() }
        #expect(afterRefusal == foreignKeyBytes)
        #expect(updatesAfterRefusal == 0)
        #expect(accepted == .written(CustodyWatermark(12)))
        #expect(fixture.keychain.value(of: fixture.item) == fixture.itemBytes(watermark: 12))
        #expect(fixture.keychain.counts.updates == 1)
    }

    /// Callers cancelled while their Keychain call is outstanding learn that they were cancelled, never a stand-in
    /// `interactionRequired`: a read, a custody check, a mirror write and a key creation all wait behind one read
    /// blocked on a dialog; once the custodian has settled with all four parked (and the deadline clock never moved),
    /// cancelling them answers `cancelled`, `undecided(.cancelled)`, `MirrorWriteFailure.cancelled` and
    /// `CustodyFailure.cancelled`, with exactly one read having reached the keychain.
    @Test func callersCancelledWhileTheirKeychainCallIsOutstandingLearnCancellation() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let store = try fixture.mirroredStore()
        let creator = SealingKeyCreator(custodian: fixture.custodian)
        let activity = fixture.keychainClock.activity
        let readsBefore = fixture.keychain.counts.reads
        let release = DispatchSemaphore(value: 0)
        fixture.keychain.blockReads(until: release)
        let read = activity.root("test.read") { await fixture.custodian.readSealingItem(fixture.account, deadline: .userInitiated) }
        await fixture.keychain.waitForReads(atLeast: readsBefore + 1)
        let check = activity.root("test.check") { await fixture.custody.check(fixture.account, deadline: .userInitiated) }
        let write = activity.root("test.write") {
            await captured { () async throws(MirrorWriteFailure) in
                try await fixture.custodian.maintainer.recordWatermark(CustodyWatermark(12), for: fixture.account, store: store)
            }
        }
        let create = activity.root("test.create") {
            await captured { () async throws(CustodyFailure) in
                try await creator.createSealingKey(fixture.account, storeID: fixture.storeID)
            }
        }
        await fixture.keychainClock.settle()
        let readsWhileOutstanding = fixture.keychain.counts.reads - readsBefore

        // Act
        [read.cancel, check.cancel, write.cancel, create.cancel].forEach { $0() }
        let readAnswer = await read.value
        let verdict = await check.value
        let writeAnswer = await write.value
        let createAnswer = await create.value
        release.signal()

        // Assert
        #expect(readsWhileOutstanding == 1)
        #expect(fixture.keychainClock.continuous.now.offset == .zero)
        guard case .cancelled = readAnswer else {
            Issue.record("expected the cancelled read to answer cancelled, got \(readAnswer)")
            return
        }
        #expect(verdict == .undecided(.cancelled))
        #expect(throws: MirrorWriteFailure.cancelled) { try writeAnswer.get() }
        #expect(throws: CustodyFailure.cancelled) { try createAnswer.get() }
    }
}

extension AccountSealingKey {
    /// Whether the slot holds no usable key.
    var isUnavailable: Bool {
        switch currentSealingKey() {
        case .available: false
        case .unavailable: true
        }
    }
}

/// The outcome of an async body with a typed error, as a value the assertions inspect.
func captured<Success, Failure: Error>(_ body: () async throws(Failure) -> Success) async -> Result<Success, Failure> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}
