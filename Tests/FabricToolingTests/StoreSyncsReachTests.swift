import Foundation
import Testing

/// `StoreSyncs.skippedByTheTestHost` (backbone 2.4) stays the test host's: no source outside FabricStore, which defines
/// it, and FabricHostKit, whose `--store-syncs skipped` is the one place a store is opened with it, names it, so neither
/// the bundled app and agent roles nor any library they link can open a store that skips its syncs.
struct StoreSyncsReachTests {
    /// The source folders that may name the skipping value.
    static let allowed: Set<String> = ["FabricStore", "FabricHostKit"]

    /// Every Swift file under `Sources/` that names `skippedByTheTestHost` lies in an allowed module, and both name it.
    @Test func onlyTheStoreAndTheTestHostKitNameTheSkippingSyncs() throws {
        // Arrange
        let sources = Tooling.repositoryRoot.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }

        // Act
        var naming: Set<String> = []
        for file in files where try String(contentsOf: file, encoding: .utf8).contains("skippedByTheTestHost") {
            let module = file.path(percentEncoded: false).dropFirst(sources.path(percentEncoded: false).count)
                .split(separator: "/").first.map(String.init) ?? ""
            naming.insert(module)
        }

        // Assert
        #expect(naming.subtracting(Self.allowed).isEmpty, "named outside the store and the test host: \(naming.subtracting(Self.allowed).sorted())")
        #expect(naming == Self.allowed)
    }
}
