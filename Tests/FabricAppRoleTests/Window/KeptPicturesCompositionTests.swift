import AppKit
import FabricAppRole
import FabricCore
import FabricMedia
import FabricTestScratchTesting
import FabricUI
import Foundation
import ImageIO
import Testing

/// The window's kept pictures (R15) follow the purges of the account's own media repository, through the production
/// composition: the session's store is the one its repository's decoded-image cache tells.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeptPicturesCompositionTests {
    @Test func sentPreviewsShareTheAccountPictureBudgetAndPurge() throws {
        // Arrange
        let image = try Self.image(side: 100)
        let cost = image.bytesPerRow * image.height
        let kept = KeptPictures(cap: cost)
        let address = try MxcUri("mxc://fabric.test/cover")
        let transaction = try TransactionId("cover")

        // Act
        kept.keep(image, for: address)
        kept.keepUpload(image, for: transaction)
        let stored = kept.uploadPreview(for: transaction)
        let replaced = kept.picture(of: address)
        kept.dropUpload(for: transaction)
        kept.dropUpload(for: transaction)
        let afterRelease = kept.bytes
        kept.keepUpload(image, for: transaction)
        kept.decodedImagesPurged(.warning)

        // Assert
        #expect(stored === image)
        #expect(replaced == nil)
        #expect(afterRelease == 0)
        #expect(kept.uploadPreview(for: transaction) == nil)
        #expect(kept.bytes == 0)
    }

    /// Twenty panel-sized pictures (20 MiB) are kept; the account's repository hears that the app was hidden and halves
    /// its decoded pictures, and the window's kept pictures are halved with them.
    @Test func theWindowsKeptPicturesPurgeWithTheAccountsRepository() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let kept = open.session.keptPictures
        let panel = try Self.image(side: 512)
        for index in 0..<20 {
            kept.keep(panel, for: try MxcUri("mxc://fabric.test/person-\(index)"))
        }
        let before = kept.bytes
        let cost = panel.bytesPerRow * panel.height

        // Act
        await open.session.surface.media.repository.applicationHidden()
        let after = kept.bytes
        await open.close()

        // Assert
        #expect(before == 20 * cost)
        #expect(before > KeptPictures.byteCap / 2)
        #expect(after <= KeptPictures.byteCap / 2)
    }

    /// An opaque square picture of `side` pixels a side, decoded from a 32-bit BMP as a picture the window was handed.
    static func image(side: Int) throws -> CGImage {
        let pixels = side * side * 4
        let fields = [(54 + pixels, 4), (0, 4), (54, 4), (40, 4), (side, 4), (side, 4), (1, 2), (32, 2), (0, 4), (pixels, 4), (2_835, 4), (2_835, 4), (0, 4), (0, 4)]
        let header = fields.flatMap { value, bytes in (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let bmp = Data(Array("BM".utf8) + header + [UInt8](repeating: 0x80, count: pixels))
        let source = try #require(CGImageSourceCreateWithData(bmp as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}
