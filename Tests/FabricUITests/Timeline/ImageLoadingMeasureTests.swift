import AppKit
import FabricAPI
import FabricCore
import FabricMedia
@testable import FabricPresentation
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// What the timeline fetches for a picture message, measured (the owner's report of 2026-11-16: pictures load slowly,
/// sometimes never, sometimes show as nothing for a minute): generated photos, the account's real media repository and
/// the timeline's own image source (`RepositoryMediaInterest`, at a 2x screen's scale, as the app builds it), scripted
/// downloads that count every request and its bytes, on the manual clock. Each case prints one `MEASURE` line: what was
/// requested in order, the bytes each answer carried, what the row was handed, and what its tile showed last.
///
/// The row's box is the event's declared size fitted to the tile (`MediaReservation`, then 360 pt); until a picture is
/// handed to it, the row draws that box in the `skeleton` colour.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ImageLoadingMeasureTests {
    /// The cases measured.
    enum Case: String, CaseIterable, CustomStringConvertible {
        /// An unencrypted 2000 × 1500 photo whose server makes thumbnails.
        case plainWithServerThumbnail
        /// An unencrypted photo whose server answers its thumbnail with 404.
        case plainThumbnail404
        /// An encrypted photo under 1 MiB whose sender attached an encrypted 800 × 600 thumbnail, as Fabric and other
        /// clients send.
        case encryptedSmallWithThumbnail
        /// An encrypted photo over 1 MiB with the same thumbnail.
        case encryptedLargeWithThumbnail
        /// An encrypted photo under 1 MiB without a thumbnail.
        case encryptedSmallWithoutThumbnail

        /// The name in results.
        var description: String { rawValue }
    }

    /// Follows one picture message from the row's interest to the picture handed to the row and prints the measure.
    @Test(arguments: Case.allCases)
    func measureWhatARowFetches(_ measured: Case) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "measure-\(measured)")
        let large = measured == .encryptedLargeWithThumbnail
        let original = ImageLoadingRig.photo(width: large ? 2_400 : 1_000, height: large ? 1_800 : 750)
        let thumbnail = ImageLoadingRig.photo(width: 800, height: 600, seed: 7)
        let serverThumbnail = ImageLoadingRig.photo(width: 800, height: 600, seed: 9)
        let size = try ImageLoadingRig.size(large ? 2_400 : 1_000, large ? 1_800 : 750)
        let media: MediaMessage
        switch measured {
        case .plainWithServerThumbnail, .plainThumbnail404:
            rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(original))
            if measured == .plainWithServerThumbnail {
                rig.transfers.answer(ImageLoadingRig.thumbnailPath("photo"), .bytes(serverThumbnail))
            }
            media = MediaMessage(
                url: try ImageLoadingRig.uri("photo"), info: MediaInfo(size: size, byteCount: .valid(try ByteCount(Int64(original.count)))))
        case .encryptedSmallWithThumbnail, .encryptedLargeWithThumbnail, .encryptedSmallWithoutThumbnail:
            let sealed = try ImageLoadingRig.encrypted(original, at: ImageLoadingRig.uri("photo"))
            let sealedThumbnail = try ImageLoadingRig.encrypted(thumbnail, at: ImageLoadingRig.uri("thumb"))
            rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(sealed.ciphertext))
            rig.transfers.answer(ImageLoadingRig.downloadPath("thumb"), .bytes(sealedThumbnail.ciphertext))
            let withThumbnail = measured != .encryptedSmallWithoutThumbnail
            media = MediaMessage(
                file: sealed.file,
                info: MediaInfo(
                    size: size, byteCount: .valid(try ByteCount(Int64(sealed.ciphertext.count))),
                    thumbnailFile: withThumbnail ? sealedThumbnail.file : nil,
                    thumbnailInfo: withThumbnail ? ThumbnailInfo(size: try ImageLoadingRig.size(800, 600)) : nil))
        }
        let item = try ImageLoadingRig.item(media, name: "photo.jpg")
        let source = await rig.timelineSource(scale: 2)
        let box = MediaReservation.box(for: size)

        // Act
        let shown = rig.show(item, in: source)
        await rig.time.settle()

        // Assert
        let requests = zip(rig.transfers.requests, rig.transfers.delivered).map { path, bytes in
            "\(path.contains("/thumbnail/") ? "server thumbnail" : path.hasSuffix("/thumb") ? "sender's thumbnail" : "original") \(bytes) B"
        }
        let handed = shown.images.map { "\($0.width)x\($0.height) px" }
        print(
            "MEASURE \(measured): original \(original.count) B; box \(box.width)x\(box.height) pt; requests \(requests); "
                + "row handed \(handed.isEmpty ? "nothing" : handed.joined(separator: ", ")); tile ended \(shown.last.map { String(describing: $0) } ?? "never told")")
        #expect(rig.transfers.requests.count == rig.transfers.delivered.count)
        try await rig.end()
    }
}
