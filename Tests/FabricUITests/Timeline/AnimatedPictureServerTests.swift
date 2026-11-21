import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// Where a picture that may move plays from, by the kind of server (DESIGN C42; the lead's decision of 2026-11-17: "a
/// play circle that shows one frame is a control the server cannot honour"). A server of v1.11 or later is asked for an
/// animated thumbnail. One before v1.11 cannot give one: the picture plays from its original when that is within the
/// automatic download limit or already on this Mac; otherwise the tile is an ordinary still picture from the still
/// thumbnail, with no play circle, and the original is never fetched. The account's real media repository on a manual
/// clock, its downloads scripted.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AnimatedPictureServerTests {
    /// A GIF message of 64 × 48 declaring `size` bytes.
    static func gifMessage(declaring size: Int64) throws -> MediaItem {
        try ImageLoadingRig.item(
            MediaMessage(
                url: try ImageLoadingRig.uri("dance"),
                info: MediaInfo(
                    size: ImageLoadingRig.size(64, 48), byteCount: .valid(try ByteCount(size)), mimeType: .hint(try MIMEType("image/gif")))),
            name: "dance.gif")
    }

    /// The legacy download path of the rig's `mediaID`.
    static func legacyDownloadPath(_ mediaID: String) -> String {
        "/_matrix/media/v3/download/\(ImageLoadingRig.server)/\(mediaID)"
    }

    /// The legacy thumbnail path of the rig's `mediaID`, query left out.
    static func legacyThumbnailPath(_ mediaID: String) -> String {
        "/_matrix/media/v3/thumbnail/\(ImageLoadingRig.server)/\(mediaID)"
    }

    /// On a server before v1.11, a GIF within the automatic limit plays from its original, fetched once.
    @Test func beforeV111APictureThatMayMovePlaysFromItsOriginal() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "legacy-gif")
        await rig.repository.useEndpointGeneration(.legacy)
        let gif = AnimatedPictureTests.gif(frames: 3)
        rig.transfers.answer(Self.legacyDownloadPath("dance"), .bytes(gif))
        rig.transfers.answer(Self.legacyThumbnailPath("dance"), .bytes(ImageLoadingRig.png(width: 64, height: 48)))
        let media = try Self.gifMessage(declaring: Int64(gif.count))
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        guard case .animation(let animation)? = shown.last else {
            Issue.record("the tile ends as \(String(describing: shown.last))")
            try await rig.end()
            return
        }
        #expect(animation.frameCount == 3)
        #expect(rig.transfers.requests.filter { $0 == Self.legacyDownloadPath("dance") }.count == 1)
        try await rig.end()
    }

    /// On a server before v1.11, a GIF above the automatic limit and not on this Mac is an ordinary still picture from the
    /// still thumbnail, with no play circle; its original is never fetched.
    @Test func beforeV111AnOriginalAboveTheLimitLeavesAStillPicture() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "legacy-gif-large")
        await rig.repository.useEndpointGeneration(.legacy)
        rig.transfers.answer(Self.legacyDownloadPath("dance"), .bytes(AnimatedPictureTests.gif(frames: 3)))
        rig.transfers.answer(Self.legacyThumbnailPath("dance"), .bytes(ImageLoadingRig.png(width: 64, height: 48)))
        let media = try Self.gifMessage(declaring: 8 << 20)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let box = MediaBoxView(frame: NSRect(x: 0, y: 0, width: 64, height: 48))
        box.show(box: nil, shown: MediaTileShown(shown.last ?? .waiting, preview: nil), name: "dance.gif")

        // Assert
        guard case .picture? = shown.last else {
            Issue.record("the tile ends as \(String(describing: shown.last))")
            try await rig.end()
            return
        }
        #expect(!box.offersPlay)
        #expect(box.player == nil)
        #expect(!rig.transfers.requests.contains(Self.legacyDownloadPath("dance")), "the original above the limit was fetched")
        try await rig.end()
    }

    /// On a server before v1.11, a GIF above the limit whose original the person already opened plays from the copy on this
    /// Mac, with no second download.
    @Test func beforeV111AnOriginalAlreadyOnThisMacPlays() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "legacy-gif-kept")
        await rig.repository.useEndpointGeneration(.legacy)
        rig.transfers.answer(Self.legacyDownloadPath("dance"), .bytes(AnimatedPictureTests.gif(frames: 3)))
        rig.transfers.answer(Self.legacyThumbnailPath("dance"), .bytes(ImageLoadingRig.png(width: 64, height: 48)))
        let media = try Self.gifMessage(declaring: 8 << 20)
        let opener = MediaOpener(files: rig.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 1_700_000_000) }))
        let entry = GalleryEntry(media)
        let opening = rig.time.activity.root("test.open") { await Self.opens(entry, with: opener) }
        await rig.time.settle()
        let opened = await opening.value
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(opened)
        guard case .animation? = shown.last else {
            Issue.record("the tile ends as \(String(describing: shown.last))")
            try await rig.end()
            return
        }
        #expect(rig.transfers.requests.filter { $0 == Self.legacyDownloadPath("dance") }.count == 1)
        try await rig.end()
    }

    /// Opens `entry`'s original through `opener` as the viewer does and closes it; whether it opened.
    static func opens(_ entry: GalleryEntry, with opener: MediaOpener) async -> Bool {
        do throws(MediaOpenFailure) {
            let file = try await opener.open(entry)
            file.close()
            return true
        } catch {
            return false
        }
    }

    /// On a server of v1.11 or later, a GIF moves from its animated thumbnail; its original is never fetched.
    @Test func fromV111APictureThatMayMovePlaysFromItsAnimatedThumbnail() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "modern-gif")
        await rig.repository.useEndpointGeneration(.authenticated)
        rig.transfers.answer(ImageLoadingRig.thumbnailPath("dance"), .bytes(AnimatedPictureTests.gif(frames: 3)))
        rig.transfers.answer(ImageLoadingRig.downloadPath("dance"), .bytes(AnimatedPictureTests.gif(frames: 3)))
        let media = try Self.gifMessage(declaring: 3_000)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        guard case .animation? = shown.last else {
            Issue.record("the tile ends as \(String(describing: shown.last))")
            try await rig.end()
            return
        }
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("dance")), "the original was fetched")
        try await rig.end()
    }

    /// A still encrypted thumbnail is a poster while the independently encrypted GIF arrives and is verified.
    @Test func encryptedGIFUpgradesItsStillThumbnail() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "encrypted-gif")
        let gif = AnimatedPictureTests.gif(frames: 3)
        let original = try ImageLoadingRig.encrypted(gif, at: ImageLoadingRig.uri("dance"))
        let thumbnail = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 64, height: 48), at: ImageLoadingRig.uri("poster"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("poster"), .bytes(thumbnail.ciphertext))
        rig.transfers.answer(ImageLoadingRig.downloadPath("dance"), .bytes(original.ciphertext))
        let info = MediaInfo(
            size: try ImageLoadingRig.size(64, 48), byteCount: .valid(try ByteCount(Int64(gif.count))),
            mimeType: .hint(try MIMEType("image/gif")), thumbnailFile: thumbnail.file)
        let media = try ImageLoadingRig.item(MediaMessage(file: original.file, info: info), name: "dance.gif")
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let last = shown.last
        let requests = rig.transfers.requests
        try await rig.end()

        // Assert
        #expect(requests == [ImageLoadingRig.downloadPath("poster"), ImageLoadingRig.downloadPath("dance")])
        guard case .animation(let animation)? = last else {
            Issue.record("the GIF did not replace its thumbnail")
            return
        }
        #expect(animation.frameCount == 3)
    }

    /// The order of a picture's sources by the server: before v1.11 a picture that may move asks its original first, its
    /// still thumbnail next and its original again last; a still kind keeps the thumbnail first; from v1.11 the animated
    /// thumbnail comes first.
    @Test func theSourcesFollowTheServer() throws {
        // Arrange
        let gif = try Self.gifMessage(declaring: 3_000)
        let jpeg = try ImageLoadingRig.item(
            MediaMessage(
                url: try ImageLoadingRig.uri("dance"),
                info: MediaInfo(size: ImageLoadingRig.size(64, 48), byteCount: .valid(try ByteCount(3_000)), mimeType: .hint(try MIMEType("image/jpeg")))))
        let pixels = try TargetPixels(64)
        func variants(_ media: MediaItem, animated: Bool) -> [String] {
            TimelineImageSources.sources(of: media, pixels: pixels, automaticLimit: 5 << 20, animatedThumbnails: animated).map { request in
                let variant = request.key.variant
                if case .original = variant {
                    return "original"
                } else if case .serverThumbnail(_, .animatedIfAvailable) = variant {
                    return "animated thumbnail"
                } else if case .serverThumbnail(_, .still) = variant {
                    return "still thumbnail"
                }
                return "other"
            }
        }

        // Act
        let legacyGIF = variants(gif, animated: false)
        let legacyJPEG = variants(jpeg, animated: false)
        let modernGIF = variants(gif, animated: true)

        // Assert
        #expect(legacyGIF == ["original", "still thumbnail", "original"])
        #expect(legacyJPEG == ["still thumbnail", "original"])
        #expect(modernGIF == ["animated thumbnail", "original"])
    }
}
