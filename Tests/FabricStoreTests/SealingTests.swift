import FabricCore
import FabricStore
import Foundation
import Testing

/// The sealed-column codec (DC 2.3, 2.4; C29).
struct SealingTests {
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
                    return error.caseName
                }
            }
        }

        // Assert
        #expect(results.value == ["secret of A", "corruptRow"])
    }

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
