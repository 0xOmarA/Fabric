import CryptoKit
import FabricAgentAccess
import FabricMCP
import Foundation
import Testing

/// The icon agent access sends in `server/discover` and the 2025-11-25 `initialize` result (agent access 3.6): a
/// generated constant (BB G7) whose stamp is the app icon's digest, holding a 64 × 64 PNG.
struct ServerIconDataTests {
    /// The constant was generated from the app icon checked in (`scripts/gen-server-icon.rb` stamps its SHA-256), and
    /// its `data:` URI holds a PNG of 64 × 64 pixels, as `sizes` says.
    @Test func iconIsTheAppIconAtSixtyFourPixels() throws {
        // Arrange
        let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appIcon = try Data(contentsOf: repository.appending(path: "Packaging/AppIcon-1024.png"))
        let prefix = "data:image/png;base64,"

        // Act
        let digest = SHA256.hash(data: appIcon).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        let uri = ServerIconData.icon.dataURI
        let png = uri.hasPrefix(prefix) ? Data(base64Encoded: String(uri.dropFirst(prefix.count))) : nil
        let header = png.map { Array($0.prefix(24)) } ?? []

        // Assert
        #expect(digest == ServerIconData.inputDigest)
        #expect(header.count == 24)
        #expect(Array(header.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(Array(header.dropFirst(12).prefix(4)) == Array("IHDR".utf8))
        #expect(Array(header.dropFirst(16).prefix(8)) == [0, 0, 0, 64, 0, 0, 0, 64])
        #expect(ServerIconData.icon.sizes == "64x64")
    }
}
