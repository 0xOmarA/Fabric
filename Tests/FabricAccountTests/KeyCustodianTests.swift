@testable import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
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
