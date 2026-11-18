import AppKit
import FabricAppRole
import FabricCore
import FabricMedia
import FabricTestScratchTesting
import FabricUI
import Testing

/// The window's kept pictures (R15) follow the purges of the account's own media repository, through the production
/// composition: the session's store is the one its repository's decoded-image cache tells.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeptPicturesCompositionTests {
    /// Twenty panel-sized pictures (20 MiB) are kept; the account's repository hears that the app was hidden and halves
    /// its decoded pictures, and the window's kept pictures are halved with them.
    @Test func theWindowsKeptPicturesPurgeWithTheAccountsRepository() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let kept = open.session.keptPictures
        // A nil data pointer: the context allocates and owns its pixels.
        let made = unsafe CGContext(
            data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 512 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        let context = try #require(made)
        let panel = try #require(context.makeImage())
        for index in 0..<20 {
            kept.keep(panel, for: try MxcUri("mxc://fabric.test/person-\(index)"))
        }
        let before = kept.bytes

        // Act
        await open.session.surface.media.repository.applicationHidden()
        let after = kept.bytes
        await open.close()

        // Assert
        #expect(before == 20 << 20)
        #expect(after <= KeptPictures.byteCap / 2)
    }
}
