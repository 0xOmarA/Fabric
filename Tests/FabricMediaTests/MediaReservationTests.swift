import FabricAPI
import FabricCore
import FabricJSON
import FabricMedia
import FabricProtocol
import Foundation
import Testing

/// Untrusted media metadata (ES 1.5.5, C93): declared sizes only reserve clamped space, requests use integer
/// buckets, and a decode corrects a reservation at most once.
struct MediaReservationTests {
    /// The `info` objects of the malformed corpus, each inside an otherwise valid `m.image` content.
    static let corpus: [String] = [
        #"{"w": "640", "h": "480"}"#,
        #"{"w": 640.5, "h": 480}"#,
        #"{"w": 0, "h": 480}"#,
        #"{"w": -640, "h": -480}"#,
        #"{"w": 1e308, "h": 1e308}"#,
        #"{"w": 9007199254740993, "h": 2}"#,
        #"{"w": 640}"#,
        #"{"h": 480}"#,
        #"{"w": null, "h": null}"#,
        #"{"w": true, "h": [1]}"#,
        #"{"w": {"x": 1}, "h": "tall"}"#,
        #"{"w": 32769, "h": 10}"#,
        #"{"w": 32768, "h": 1}"#,
        #"{"w": 1, "h": 32768}"#,
        #"{"w": 1, "h": 1}"#,
        #"{"w": 4000, "h": 3000, "size": "123", "mimetype": "image/"}"#,
        #"{"w": 300, "h": 200, "duration": -5, "thumbnail_info": {"w": "x", "h": 1e9}}"#,
        #"{"w": 640, "h": 480, "thumbnail_url": "https://evil.example/x.png"}"#,
        #"{"w": 640, "h": 480, "thumbnail_file": {"url": 5}}"#,
        #"{"mimetype": "../../etc/passwd", "size": -1}"#,
        #""not an object""#,
        #"[640, 480]"#,
        #"{}"#,
    ]

    /// Model part of C93: every malformed `info` decodes without failing the message, reserves a box within
    /// 48...400 × 48...320 pt with the picture fitted inside (the 320 × 240 fallback when the declaration
    /// is unusable), asks only for integer thumbnail buckets, and a decode corrects the box at most once, so
    /// the anchored timeline never moves twice for one image.
    @Test func malformedMediaInfoCorpusRendersWithoutCrashAndKeepsAnchor() throws {
        // Arrange
        let contents = try Self.corpus.map(Self.imageContent(info:))
        let decodedSizes = try [PixelSize(width: 640, height: 480), PixelSize(width: 10, height: 4_000), PixelSize(width: 1, height: 1)]
        let bucketSizes = Set(ThumbnailBucket.allCases.map { "\($0.width)x\($0.height)" })
        let uri = try MxcUri("mxc://example.org/a")

        // Act
        let declared = contents.map { content -> DeclaredSize in
            guard case .image(let message) = content.kind else {
                return .absent
            }
            return message.info?.size ?? .absent
        }
        let boxes = declared.map(MediaReservation.box(for:))
        let requests = try boxes.map { box in
            MediaLocator(generation: .authenticated).thumbnail(
                uri, ThumbnailBucket.fitting(try TargetPixels(box.width * 2), role: .content), .still)
        }
        let corrections = boxes.flatMap { box in decodedSizes.map { MediaReservation.correction(of: box, decoded: $0) } }
        let settled = boxes.flatMap { box in
            decodedSizes.map { decoded -> ReservationCorrection in
                guard case .resize(let corrected) = MediaReservation.correction(of: box, decoded: decoded) else {
                    return .keep
                }
                return MediaReservation.correction(of: corrected, decoded: decoded)
            }
        }

        // Assert
        #expect(contents.allSatisfy { if case .image = $0.kind { true } else { false } })
        #expect(boxes.allSatisfy { (48...400).contains($0.width) && (48...320).contains($0.height) })
        #expect(boxes.allSatisfy { $0.pictureWidth <= $0.width && $0.pictureHeight <= $0.height })
        #expect(zip(declared, boxes).allSatisfy { declared, box in
            if case .valid = declared { true } else { box == MediaReservation.fallback }
        })
        #expect(declared.filter { if case .valid = $0 { true } else { false } }.count == 7)
        #expect(requests.allSatisfy { request in
            let values = Dictionary(uniqueKeysWithValues: request.query.map { ($0.name, $0.value) })
            return bucketSizes.contains("\(values["width"] ?? "")x\(values["height"] ?? "")")
        })
        #expect(corrections.contains { if case .resize = $0 { true } else { false } })
        #expect(settled.allSatisfy { $0 == .keep })
    }

    /// An `m.image` content with `info` as its info member.
    static func imageContent(info: String) throws -> RoomMessageContent {
        let text = "{\"msgtype\": \"m.image\", \"body\": \"x.png\", \"url\": \"mxc://example.org/a\", \"info\": " + info + "}"
        return try RoomMessageContent(json: try JSONDocument.parse(Array(text.utf8)).root)
    }

    /// A picture smaller than the box's floor keeps its own size inside a 48 × 48 box (DESIGN C42: never enlarged), and a
    /// picture larger than the floor fills its box.
    @Test func aSmallPictureKeepsItsOwnSizeInsideTheSmallestBox() throws {
        // Arrange
        let tiny = try PixelSize(width: 20, height: 16)
        let thin = try PixelSize(width: 100, height: 30)
        let photo = try PixelSize(width: 4_000, height: 3_000)

        // Act
        let tinyBox = MediaReservation.box(for: .valid(tiny))
        let thinBox = MediaReservation.box(for: .valid(thin))
        let photoBox = MediaReservation.box(for: .valid(photo))

        // Assert
        #expect(tinyBox == DisplayBox(width: 48, height: 48, pictureWidth: 20, pictureHeight: 16))
        #expect(thinBox == DisplayBox(width: 100, height: 48, pictureWidth: 100, pictureHeight: 30))
        #expect(photoBox == DisplayBox(width: 400, height: 300, pictureWidth: 400, pictureHeight: 300))
    }

    /// A declaration that matches the decoded image keeps the reservation; a panorama reserves only its fitted height and the minimum target.
    @Test func matchingDeclarationKeepsBoxAndPanoramaReservesItsFittedHeight() throws {
        // Arrange
        let photo = try PixelSize(width: 4_000, height: 3_000)
        let panorama = try PixelSize(width: 12_000, height: 1_000)

        // Act
        let photoBox = MediaReservation.box(for: .valid(photo))
        let panoramaBox = MediaReservation.box(for: .valid(panorama))
        let photoCorrection = MediaReservation.correction(of: photoBox, decoded: try PixelSize(width: 400, height: 300))

        // Assert
        #expect(photoBox.width == 400)
        #expect(photoBox.height == 300)
        #expect(panoramaBox.width == 400)
        #expect(panoramaBox.height == 48 && panoramaBox.pictureHeight == 33)
        #expect(photoCorrection == .keep)
    }
}
