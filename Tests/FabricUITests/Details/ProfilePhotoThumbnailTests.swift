import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// A person's photo on the profile card and the profile panel comes from the server's thumbnail at the size it is drawn,
/// never from the person's original (the owner's report R15 of 2026-11-17: a person's picture took about two seconds to
/// appear on their profile card each time, because the card downloaded the full original the conversation never
/// fetched). The account's real media repository over a scripted server that counts each request and the bytes it gave.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfilePhotoThumbnailTests {
    /// The person's avatar.
    static let avatar = "bob-avatar"

    /// Opening the card twice: the first opening asks the server for the thumbnail once, the second asks nothing, and the
    /// original is never asked for; both draw the photo.
    @Test func aCardOpenedTwiceAsksForTheThumbnailOnceAndNeverTheOriginal() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "card-thumbnail")
        let thumbnail = ImageLoadingRig.png(width: 240, height: 240)
        rig.transfers.answer(ImageLoadingRig.thumbnailPath(Self.avatar), .bytes(thumbnail))
        rig.transfers.answer(ImageLoadingRig.downloadPath(Self.avatar), .bytes(ImageLoadingRig.photo(width: 1_600, height: 1_600)))
        let photos = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { ProfilePhotoImages(repository: rig.repository) })
        let uri = try ImageLoadingRig.uri(Self.avatar)

        // Act
        let first = try await Self.open(uri, pixels: 144, on: photos, rig: rig)
        let afterFirst = rig.transfers.requests
        let second = try await Self.open(uri, pixels: 144, on: photos, rig: rig)

        // Assert
        #expect(first, "the first opening drew no photo")
        #expect(second, "the second opening drew no photo")
        #expect(afterFirst == [ImageLoadingRig.thumbnailPath(Self.avatar)], "the first opening asked \(afterFirst)")
        #expect(rig.transfers.requests == afterFirst, "the second opening asked the server again: \(rig.transfers.requests)")
        #expect(rig.transfers.delivered == [thumbnail.count])
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath(Self.avatar)), "the original was asked for")
        try await rig.end()
    }

    /// A server with no thumbnail of the avatar (404) gives the original instead, asked once; the second opening asks
    /// nothing.
    @Test func withoutAThumbnailTheOriginalIsAskedOnce() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "card-original")
        let original = ImageLoadingRig.png(width: 300, height: 300)
        rig.transfers.answer(ImageLoadingRig.downloadPath(Self.avatar), .bytes(original))
        let photos = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { ProfilePhotoImages(repository: rig.repository) })
        let uri = try ImageLoadingRig.uri(Self.avatar)

        // Act
        let first = try await Self.open(uri, pixels: 144, on: photos, rig: rig)
        let second = try await Self.open(uri, pixels: 144, on: photos, rig: rig)

        // Assert
        #expect(first && second)
        #expect(rig.transfers.requests.filter { $0 == ImageLoadingRig.downloadPath(Self.avatar) }.count == 1)
        #expect(rig.transfers.requests.filter { $0 == ImageLoadingRig.thumbnailPath(Self.avatar) }.count == 1)
        try await rig.end()
    }

    /// The card's 144 pixels ask the 320 × 240 bucket and the panel's 512 the 800 × 600 one, the thumbnail first and the
    /// original only after it.
    @Test func theCardAndThePanelAskTheBucketThatHoldsTheirSize() throws {
        // Arrange
        let uri = try ImageLoadingRig.uri(Self.avatar)

        // Act
        let card = ProfilePhotoImages.sources(of: uri, target: try TargetPixels(144)).map(\.key.variant)
        let panel = ProfilePhotoImages.sources(of: uri, target: try TargetPixels(512)).map(\.key.variant)
        let wideDirectoryCard = ProfilePhotoImages.sources(of: uri, target: try TargetPixels(960)).map(\.key.variant)

        // Assert
        #expect(card == [.serverThumbnail(.scale320x240, .still), .original])
        #expect(panel == [.serverThumbnail(.scale800x600, .still), .original])
        #expect(wideDirectoryCard == [.original])
    }

    /// An already decoded portrait large enough for a directory card draws immediately and requires no transfer.
    @Test func theDirectoryUsesAnAlreadyDecodedPortrait() async throws {
        let rig = try ImageLoadingRig(named: "directory-kept-portrait")
        let kept = KeptPictures()
        let photos = try #require(await MediaSourceBuilding.built(in: rig.time.activity) {
            ProfilePhotoImages(repository: rig.repository, kept: kept)
        })
        let uri = try ImageLoadingRig.uri(Self.avatar)
        let cached = try #require(NSBitmapImageRep(data: ImageLoadingRig.png(width: 600, height: 600))?.cgImage)
        kept.keep(cached, for: uri)

        var drawn: CGImage?
        let token = photos.subscribe(uri, pixels: 480) { drawn = $0 }

        #expect(drawn === cached)
        await rig.time.settle()
        #expect(rig.transfers.requests.isEmpty)
        photos.release(token)
        try await rig.end()
    }

    /// Subscribes to `uri` at `pixels` as the card does, waits for every fetch and decode, releases as the card's close
    /// does, and answers whether a photo was drawn.
    static func open(_ uri: MxcUri, pixels: Int, on photos: ProfilePhotoImages, rig: ImageLoadingRig) async throws -> Bool {
        let drawn = DrawnPhotos()
        let token = photos.subscribe(uri, pixels: pixels) { image in drawn.images.append(image) }
        await rig.time.settle()
        photos.release(token)
        await rig.time.settle()
        return !drawn.images.isEmpty
    }
}

/// The photos a card drew, in order.
@MainActor
final class DrawnPhotos {
    /// The images.
    var images: [CGImage] = []
}
