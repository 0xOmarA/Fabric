import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The bootstrap job's spill file at the threshold its parts name (backbone 2.1, DC 6.5, CR-W13-111): a chunk body
/// larger than the threshold is written whole to `staging/spill/bootstrap.json` and streamed from there, a body of
/// exactly the threshold stays in memory, and deleting the spill leaves no file behind.
@Suite(.scratchDirectory)
struct BootstrapSpillThresholdTests {
    /// With a 64-byte threshold, a 65-byte body spills to `bootstrap.json` with its bytes and a 64-byte body does not.
    @Test func chunkBodyLargerThanTheThresholdSpillsAndOneOfExactlyTheThresholdStaysInMemory() throws {
        // Arrange
        let paths = try Self.accountPaths()
        let spill = BootstrapSpill(paths: paths, threshold: try SpillThreshold(bytes: 64))
        let large = [UInt8](repeating: UInt8(ascii: "l"), count: 65)
        let exact = [UInt8](repeating: UInt8(ascii: "e"), count: 64)

        // Act
        let spilled = try spill.body(for: .memory(large))
        let written = try Data(contentsOf: paths.spillFile(.bootstrap))
        let kept = try spill.body(for: .memory(exact))
        spill.delete()
        let leftover = FileManager.default.fileExists(atPath: paths.spillFile(.bootstrap).path(percentEncoded: false))

        // Assert
        guard case .source = spilled else {
            Issue.record("the 65-byte body stayed in memory: \(spilled)")
            return
        }
        #expect(written == Data(large))
        guard case .memory(let bytes) = kept else {
            Issue.record("the 64-byte body spilled: \(kept)")
            return
        }
        #expect(bytes == exact)
        #expect(!leftover)
    }

    /// The standard threshold keeps a body of 4 MiB in memory: only a test lowers it.
    @Test func standardThresholdKeepsABodyOfFourMebibytesInMemory() throws {
        // Arrange
        let paths = try Self.accountPaths()
        let spill = BootstrapSpill(paths: paths, threshold: .standard)
        let body = [UInt8](repeating: UInt8(ascii: " "), count: SpillThreshold.standard.bytes)

        // Act
        let kept = try spill.body(for: .memory(body))
        let written = FileManager.default.fileExists(atPath: paths.spillFile(.bootstrap).path(percentEncoded: false))

        // Assert
        guard case .memory(let bytes) = kept else {
            Issue.record("the 4 MiB body spilled")
            return
        }
        #expect(bytes.count == SpillThreshold.standard.bytes)
        #expect(!written)
    }

    /// An account directory as the store's creation leaves it, holding only the store file.
    private static func accountPaths() throws -> AccountPaths {
        let root = FabricPaths(root: try TestScratch.newFolder(named: "bootstrap-spill"))
        let paths = root.account(try AccountKey("0123456789abcdef0123456789abcdef"))
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try Data().write(to: paths.store)
        return paths
    }
}
