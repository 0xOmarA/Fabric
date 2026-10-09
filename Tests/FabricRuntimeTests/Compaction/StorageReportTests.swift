import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 16 "Storage use per class is shown in settings".
@Suite(.scratchDirectory)
struct StorageReportTests {
    /// A store with a plain room of 300 messages and an encrypted room of 200: every table of this build's modules
    /// falls into a named class (nothing is `other`), the history, search, rooms and interning classes hold bytes, the
    /// classes add up to the live pages (SQLite's pointer-map pages aside), and the encrypted share is exactly the
    /// encrypted room's event bytes.
    @Test func storageUseIsReportedPerClass() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let plain = try RoomId("!plain:example.org")
        let secret = try RoomId("!secret:example.org")
        try await store.join(plain)
        try await store.join(secret)
        try await store.history(300, prefix: "p", in: plain)
        try await store.history(200, prefix: "s", in: secret)
        try await store.markEncrypted(secret)
        let secretBytes = try await store.count(.eventBytes, in: secret)

        // Act
        let report = try await store.read { snapshot throws(StoreFailure) in try StorageReport.measure(in: snapshot) }

        // Assert
        let total = report.classes.reduce(Int64(0)) { $0 + $1.bytes.value }
        #expect(report.classes.map(\.storageClass) == StorageClass.allCases)
        #expect(report.bytes(of: .other).value == 0)
        #expect(report.bytes(of: .history).value > 0)
        #expect(report.bytes(of: .search).value > 0)
        #expect(report.bytes(of: .rooms).value > 0)
        #expect(report.bytes(of: .interning).value > 0)
        #expect(total <= report.space.live.value)
        #expect(total * 100 >= report.space.live.value * 95)
        #expect(report.encryptedEventBytes.value == secretBytes)
        #expect(report.eventBytes.value > secretBytes)
        #expect(report.record.settings == StorageSettings.defaults)
        await store.release()
    }
}
