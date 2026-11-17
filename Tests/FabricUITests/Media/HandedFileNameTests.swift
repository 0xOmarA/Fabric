import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import FabricUI

/// What reaches the system under a picture's name (the owner's report of 2026-11-16, row C8 of 2026-11-17): a picture
/// sent as "IMG_<id>" with `image/png` is shown under the name it was sent with, in its row and in the viewer, and every
/// path that hands it to the system (Save, the viewer's Share, a drag out of the Files tab, the opened file's title) names
/// it "IMG_<id>.png" with the PNG type.
@MainActor
@Suite
struct HandedFileNameTests {
    /// A picture sent without an extension is shown under its sent name and handed to the system named with its type.
    @Test func aPictureSentWithoutAnExtensionReachesTheSystemNamedWithItsType() throws {
        // Arrange
        let media = MediaMessage(
            url: try ImageLoadingRig.uri("photo"),
            info: MediaInfo(byteCount: .valid(try ByteCount(3_000)), mimeType: .hint(try MIMEType("image/png"))))
        let entry = GalleryEntry(try ImageLoadingRig.item(media, name: "IMG_31be47"))

        // Act
        let promise = FilesFilePromise(entry: entry) { _, _, finished in finished(.failed) }

        // Assert
        #expect(entry.fileName.value == "IMG_31be47")
        #expect(entry.saveName == "IMG_31be47.png")
        #expect(entry.suggestedSaveName == "IMG_31be47.png")
        #expect(promise.fileName == "IMG_31be47.png")
        #expect(promise.fileType == UTType.png.identifier)
    }
}
