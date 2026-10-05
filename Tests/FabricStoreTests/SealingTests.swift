import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The sealed-column codec (DC 2.3, 2.4; C29).
@Suite(.scratchDirectory)
struct SealingTests {
    /// A sealed value copied byte for byte into another row fails authentication there, because the row key is part of
    /// the authenticated data (DC 2.3), while it still opens in the row it was sealed for; a swapped blob can never be
    /// read as another row's data.
    @Test func sealedColumnMovedToAnotherRowFailsAuthentication() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let original: [UInt8] = Array("row A".utf8)
        let moved: [UInt8] = Array("row B".utf8)
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            let blob = try txn.seal(Array("secret of A".utf8), column: ProbeModule.secretColumn, rowKey: original)
            try txn.execute(ProbeSecretWrite.put, Parameters(original, blob), effect: .bookkeeping)
            try txn.execute(ProbeSecretWrite.put, Parameters(moved, blob), effect: .bookkeeping)
        }

        // Act
        let results = try await fixture.readers().read { snapshot throws(StoreFailure) in
            try [original, moved].map { key throws(StoreFailure) -> String in
                let stored = try snapshot.query(ProbeSecretRead.value, key)
                do throws(StoreFailure) {
                    let opened = try snapshot.unseal(SealedBlob(bytes: stored.first ?? []), column: ProbeModule.secretColumn, rowKey: key)
                    return String(decoding: opened, as: UTF8.self)
                } catch {
                    return error.name.caseName
                }
            }
        }

        // Assert
        #expect(results.value == ["secret of A", "corruptRow"])
    }

    /// A blob opened under the wrong row key fails with `corruptRow` naming the sealed column and
    /// `sealedAuthenticationFailed`, so the row is isolated rather than read as absent (DC 2.3).
    @Test func movedValueReportsItsColumnAndAuthenticationFailure() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let committed = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in try txn.seal([1, 2, 3], column: ProbeModule.secretColumn, rowKey: [0xA])
        }

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await fixture.readers().read { snapshot throws(StoreFailure) in
                try snapshot.unseal(committed.value, column: ProbeModule.secretColumn, rowKey: [0xB])
            }
        }

        // Assert
        #expect(failure == .corruptRow(RowLocation(module: ProbeModule.id, column: "probe_secret.value", defect: .sealedAuthenticationFailed)))
    }

    /// A blob too short to be a sealed value is a `sealedFormat` defect, kept apart from an authentication failure.
    @Test func truncatedBlobIsAFormatDefect() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await fixture.readers().read { snapshot throws(StoreFailure) in
                try snapshot.unseal(SealedBlob(bytes: [1, 2, 3]), column: ProbeModule.secretColumn, rowKey: [0xA])
            }
        }

        // Assert
        #expect(failure == .corruptRow(RowLocation(module: ProbeModule.id, column: "probe_secret.value", defect: .sealedFormat)))
    }

    /// A value sealed and opened under the same column and row key comes back unchanged.
    @Test func sealingRoundTripsInTheSameRow() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let plaintext = Array("payload ✓".utf8)

        // Act
        let opened = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            let blob = try txn.seal(plaintext, column: ProbeModule.secretColumn, rowKey: [7, 7])
            return try txn.unseal(blob, column: ProbeModule.secretColumn, rowKey: [7, 7])
        }

        // Assert
        #expect(opened.value == plaintext)
    }

    /// The sealing key is an AES-256 key, so a 16-byte key is refused with its length instead of sealing under a weaker
    /// key.
    @Test func wrongLengthKeyIsRefused() {
        // Arrange
        let bytes = SecretBytes(Array(repeating: 1, count: 16))

        // Act
        let failure = #expect(throws: SealingKeyError.self) {
            _ = try SealingKey(bytes)
        }

        // Assert
        #expect(failure == .wrongLength(16))
    }
}
