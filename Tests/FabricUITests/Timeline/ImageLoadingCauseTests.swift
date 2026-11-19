import AppKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
@testable import FabricPresentation
import FabricProtocol
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Where a picture row's pixels come from and what its tile says (the owner's report of 2026-11-16, the lead's decisions
/// of 2026-11-17): the smallest source enough first (the sender's encrypted thumbnail, the server's thumbnail), the
/// original only without one, a source that cannot give the picture handing over at once, Load for an original above
/// the automatic limit, and why not with Try Again. Each test follows one picture from the row's interest through the
/// account's real media repository over scripted downloads, on the manual clock with the requests counted.
///
/// Each failed on `develop` e26b50d1f: the row asked for the original and ignored the thumbnail, a 404 ended in
/// nothing, an original above 1 MiB was never asked and never offered, and a failure reached no tile.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ImageLoadingCauseTests {
    /// A plain picture whose server answers its thumbnail with 404 shows from its original at once: the original is
    /// asked in the same settle, with no time passing.
    @Test func aThumbnailTheServerDoesNotHaveFallsBackToTheOriginalAtOnce() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "thumbnail-404")
        let picture = ImageLoadingRig.png(width: 64, height: 48)
        rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(picture))
        let media = try ImageLoadingRig.item(
            MediaMessage(url: ImageLoadingRig.uri("photo"), info: MediaInfo(size: ImageLoadingRig.size(64, 48), byteCount: .valid(ByteCount(Int64(picture.count))))))
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(rig.transfers.requests == [ImageLoadingRig.thumbnailPath("photo"), ImageLoadingRig.downloadPath("photo")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[64, 48]], "the row was handed no picture after its thumbnail's 404")
        try await rig.end()
    }

    /// An encrypted picture whose sender attached its own encrypted thumbnail (`info.thumbnail_file`) shows that
    /// thumbnail without its original, whatever the original's size: a small one, and a 5 MB photo above the 1 MiB
    /// automatic limit, both show at once from a few kilobytes.
    @Test(arguments: [Int64(200_000), 5 << 20])
    func anEncryptedPictureShowsItsSendersThumbnailWithoutItsOriginal(declared: Int64) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "sender-thumbnail")
        let thumbnail = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 80, height: 60), at: ImageLoadingRig.uri("thumb"))
        let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("thumb"), .bytes(thumbnail.ciphertext))
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
        let media = try Self.encryptedPhoto(original, declared: declared, thumbnail: thumbnail)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(rig.transfers.requests == [ImageLoadingRig.downloadPath("thumb")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[80, 60]], "the row was not handed the sender's thumbnail")
        try await rig.end()
    }

    /// An encrypted thumbnail whose ciphertext does not match the hash its event names is never decrypted or drawn: the
    /// row falls back to the original at once, and the thumbnail's pixels never reach it.
    @Test func anEncryptedThumbnailWithAWrongHashIsNeverDrawn() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "thumbnail-wrong-hash")
        let thumbnail = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 80, height: 60), at: ImageLoadingRig.uri("thumb"))
        let other = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 81, height: 61), at: ImageLoadingRig.uri("thumb"))
        var forged = thumbnail.file
        forged.hashes = other.file.hashes
        let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("thumb"), .bytes(thumbnail.ciphertext))
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
        let media = try Self.encryptedPhoto(original, declared: Int64(original.ciphertext.count), thumbnailFile: forged)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(rig.transfers.requests == [ImageLoadingRig.downloadPath("thumb"), ImageLoadingRig.downloadPath("original")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]], "a thumbnail whose hash differs was drawn")
        try await rig.end()
    }

    /// An encrypted thumbnail the server no longer has falls back to the original at once.
    @Test func anEncryptedThumbnailAnswered404FallsBackToTheOriginalAtOnce() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "encrypted-thumbnail-404")
        let thumbnail = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 80, height: 60), at: ImageLoadingRig.uri("thumb"))
        let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
        let media = try Self.encryptedPhoto(original, declared: Int64(original.ciphertext.count), thumbnail: thumbnail)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(rig.transfers.requests == [ImageLoadingRig.downloadPath("thumb"), ImageLoadingRig.downloadPath("original")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]])
        try await rig.end()
    }

    /// An encrypted picture above the automatic download limit (6 MB, over the 5 MB default) whose message carries no
    /// thumbnail is not fetched by itself, and its tile offers Load with its size; Load fetches it and the picture is drawn.
    @Test func aLargeEncryptedPictureWithoutAThumbnailOffersLoadAndLoadsOnPress() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "needs-load")
        let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
        let declared = try ByteCount(6 << 20)
        let media = try Self.encryptedPhoto(original, declared: declared.value)
        let source = await rig.timelineSource()
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let requestsBeforeLoad = rig.transfers.requests

        // Act
        source.retry(try #require(shown.token))
        await rig.time.settle()

        // Assert
        #expect(requestsBeforeLoad.isEmpty)
        #expect(shown.tiles.contains(.needsLoad(.valid(declared))), "the tile never offered Load: \(shown.tiles)")
        #expect(rig.transfers.requests == [ImageLoadingRig.downloadPath("original")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]])
        try await rig.end()
    }

    /// A picture none of whose sources can be had says why in its tile, with Try Again; Try Again asks again, and the
    /// picture is drawn once the server has it.
    @Test func aPictureThatCannotBeHadSaysWhyAndTryAgainAsksAgain() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "unavailable")
        let picture = ImageLoadingRig.png(width: 64, height: 48)
        let media = try ImageLoadingRig.item(
            MediaMessage(url: ImageLoadingRig.uri("photo"), info: MediaInfo(size: ImageLoadingRig.size(64, 48), byteCount: .valid(ByteCount(Int64(picture.count))))))
        let source = await rig.timelineSource()
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let failed = shown.last

        // Act
        rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(picture))
        source.retry(try #require(shown.token))
        await rig.time.settle()

        // Assert
        #expect(failed == .failed(.unavailable), "the tile ended as \(String(describing: failed))")
        #expect(MediaTileFailure.unavailable.canRetry)
        #expect(rig.transfers.requests.filter { $0 == ImageLoadingRig.downloadPath("photo") }.count == 2)
        #expect(shown.images.map { [$0.width, $0.height] } == [[64, 48]])
        try await rig.end()
    }

    /// A picture whose bytes do not match what was sent says so, without Try Again: asking again cannot help.
    @Test func aDamagedPictureSaysSoWithoutTryAgain() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "damaged")
        let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
        var damaged = original.ciphertext
        damaged[damaged.startIndex] ^= 0xFF
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(damaged))
        let media = try Self.encryptedPhoto(original, declared: Int64(original.ciphertext.count))
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(shown.last == .failed(.damaged), "the tile ended as \(String(describing: shown.last))")
        #expect(!MediaTileFailure.damaged.canRetry)
        #expect(shown.images.isEmpty)
        try await rig.end()
    }

    /// An encrypted picture whose message declares 1,000 bytes while its server serves 200,000 says in its tile that it is
    /// larger than its message said, without Try Again (hostile-input audit B4): the download is cut, nothing is drawn.
    @Test func aPictureFarOverItsDeclaredSizeSaysSoWithoutTryAgain() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "larger-than-declared")
        let original = try ImageLoadingRig.encrypted(Data(count: 200_000), at: ImageLoadingRig.uri("original"))
        rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
        let media = try Self.encryptedPhoto(original, declared: 1_000)
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(shown.last == .failed(.largerThanDeclared), "the tile ended as \(String(describing: shown.last))")
        #expect(!MediaTileFailure.largerThanDeclared.canRetry)
        #expect(MediaTileFailure.largerThanDeclared.words == "This picture is larger than its message said, so Fabric stopped downloading it.")
        #expect(shown.images.isEmpty)
        try await rig.end()
    }

    /// A plain picture whose server answers its thumbnail with 9 MiB (no message declares a thumbnail's size, so 8 MiB is
    /// all Fabric fetches of it without asking) hands over to its original at once and is drawn from it (hostile-input
    /// audit B4). A cut thumbnail is never the last source of a picture, so the tile's sentence for it,
    /// `largerThanFetchedAutomatically`, is checked by itself: no Try Again, and its words.
    @Test func aThumbnailFarOverEightMebibytesHandsOverToTheOriginal() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "thumbnail-over-bound")
        let picture = ImageLoadingRig.png(width: 64, height: 48)
        rig.transfers.answer(ImageLoadingRig.thumbnailPath("photo"), .bytes(Data(count: 9 << 20)))
        rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(picture))
        let media = try ImageLoadingRig.item(
            MediaMessage(url: ImageLoadingRig.uri("photo"), info: MediaInfo(size: ImageLoadingRig.size(64, 48), byteCount: .valid(ByteCount(Int64(picture.count))))))
        let source = await rig.timelineSource()

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let failure = MediaTileFailure(.largerThanAllowed(.undeclared(allowed: 8 << 20)))

        // Assert
        #expect(rig.transfers.requests == [ImageLoadingRig.thumbnailPath("photo"), ImageLoadingRig.downloadPath("photo")])
        #expect(shown.images.map { [$0.width, $0.height] } == [[64, 48]], "the row was handed no picture after its thumbnail's cut")
        #expect(failure == .largerThanFetchedAutomatically && !failure.canRetry)
        #expect(failure.words == "This picture is larger than Fabric downloads on its own. Open it to view it.")
        try await rig.end()
    }

    /// A file handed to the system (the viewer, Quick Look, Open With, a save, a share) is the whole decrypted file under
    /// the message's name with the extension of the type its bytes are: a picture sent as "IMG_0042" opens as
    /// "IMG_0042.png", one named "harbour.png" keeps its name, and a text file keeps "notes.txt". Closing it deletes it and
    /// its folder. Before, the file was the cache's or a temporary one named by a digest or at random with no extension,
    /// which the system takes for unknown data: the question-mark document the owner saw.
    @Test(arguments: RoomKind.allCases, OpenedName.allCases)
    func anOpenedFileIsTheWholeFileNamedWithItsType(room: RoomKind, name: OpenedName) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "opened-\(room)-\(name)")
        let bytes: Data =
            switch name {
            case .notAPicture: Data("notes of the meeting".utf8)
            case .documentWithAMeaninglessExtension: Data("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << >>\n%%EOF\n".utf8)
            case .untyped, .typed: ImageLoadingRig.png(width: 32, height: 24)
            }
        let media: MediaMessage
        switch room {
        case .unencrypted:
            rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(bytes))
            media = MediaMessage(url: try ImageLoadingRig.uri("photo"), info: MediaInfo(byteCount: .valid(try ByteCount(Int64(bytes.count)))))
        case .encrypted:
            let sealed = try ImageLoadingRig.encrypted(bytes, at: ImageLoadingRig.uri("photo"))
            rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .bytes(sealed.ciphertext))
            media = MediaMessage(file: sealed.file, info: MediaInfo(byteCount: .valid(try ByteCount(Int64(sealed.ciphertext.count)))))
        }
        let entry = GalleryEntry(try ImageLoadingRig.item(media, name: name.sent))
        let opener = MediaOpener(files: rig.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 1_700_000_000) }))

        // Act
        let opening = Task { try await opener.open(entry) }
        await rig.time.settle()
        let file = try await opening.value
        let url = try #require(file.url)
        let contents = try Data(contentsOf: url)
        let title = file.title
        file.close()

        // Assert
        #expect(url.lastPathComponent == name.opened, "handed a file named \(url.lastPathComponent)")
        #expect(title == name.opened, "the window showing it is titled \(title)")
        #expect(contents == bytes)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path(percentEncoded: false)))
        try await rig.end()
    }

    /// A message's file name and the name the opened file gets.
    enum OpenedName: String, CaseIterable, Sendable, CustomStringConvertible {
        /// A picture sent with no extension.
        case untyped
        /// A picture sent with its own extension.
        case typed
        /// A text file.
        case notAPicture
        /// A PDF sent as "report.dat".
        case documentWithAMeaninglessExtension

        /// The name sent.
        var sent: String {
            switch self {
            case .untyped: "IMG_0042"
            case .typed: "harbour.png"
            case .notAPicture: "notes.txt"
            case .documentWithAMeaninglessExtension: "report.dat"
            }
        }

        /// The name the opened file has.
        var opened: String {
            switch self {
            case .untyped: "IMG_0042.png"
            case .typed: "harbour.png"
            case .notAPicture: "notes.txt"
            case .documentWithAMeaninglessExtension: "report.pdf"
            }
        }

        /// The name in results.
        var description: String { rawValue }
    }

    /// The kind of room a picture was sent in.
    enum RoomKind: String, CaseIterable, Sendable, CustomStringConvertible {
        /// The picture's `url` is plain.
        case unencrypted
        /// The picture's `file` is encrypted.
        case encrypted

        /// The name in results.
        var description: String { rawValue }
    }

    /// One setting governs every original fetched without the person asking, in either kind of room: a 3 MB original
    /// with no thumbnail to show is fetched under "Up to 5 MB" and "Up to 20 MB", and under "Never" and "Up to 1 MB" it
    /// is not asked for and its tile offers Load with its size.
    @Test(arguments: [Int64(0), 1 << 20, 5 << 20, 20 << 20], RoomKind.allCases)
    func theAutomaticLimitGovernsOriginalsInEveryRoom(limit: Int64, room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "limit-\(limit)-\(room)")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: room, declared: declared, rig: rig)
        let source = await rig.timelineSource(limit: AutomaticDownloadLimit(bytes: limit))

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        let fetched = rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original"))
        #expect(fetched == (limit >= declared.value), "under \(limit) bytes the original was \(fetched ? "" : "not ")fetched")
        if limit >= declared.value {
            #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]])
        } else {
            #expect(shown.last == .needsLoad(.valid(declared)), "the tile ended as \(String(describing: shown.last))")
        }
        try await rig.end()
    }

    /// A thumbnail is not an original: under "Never" the sender's encrypted thumbnail, and the server's thumbnail in an
    /// unencrypted room, still show.
    @Test(arguments: RoomKind.allCases)
    func aThumbnailShowsUnderNever(room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "never-\(room)")
        let thumbnailBytes = ImageLoadingRig.png(width: 80, height: 60)
        let media: MediaItem
        switch room {
        case .unencrypted:
            rig.transfers.answer(ImageLoadingRig.thumbnailPath("original"), .bytes(thumbnailBytes))
            media = try ImageLoadingRig.item(
                MediaMessage(url: ImageLoadingRig.uri("original"), info: MediaInfo(size: ImageLoadingRig.size(800, 600), byteCount: .valid(ByteCount(3 << 20)))))
        case .encrypted:
            let thumbnail = try ImageLoadingRig.encrypted(thumbnailBytes, at: ImageLoadingRig.uri("thumb"))
            let original = try ImageLoadingRig.encrypted(ImageLoadingRig.png(width: 8, height: 6), at: ImageLoadingRig.uri("original"))
            rig.transfers.answer(ImageLoadingRig.downloadPath("thumb"), .bytes(thumbnail.ciphertext))
            media = try Self.encryptedPhoto(original, declared: 3 << 20, thumbnail: thumbnail)
        }
        let source = await rig.timelineSource(limit: AutomaticDownloadLimit(bytes: 0))

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(shown.images.map { [$0.width, $0.height] } == [[80, 60]])
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original")))
        try await rig.end()
    }

    /// The setting's default is "Up to 5 MB", in the setting and in Settings' own values.
    @Test func theAutomaticLimitIsFiveMegabytesByDefault() {
        // Arrange
        let limit = AutomaticDownloadLimit()

        // Act
        let shown = SettingsPreferenceValues.standard.downloadLimit

        // Assert
        #expect(limit.bytes == 5 << 20)
        #expect(shown == 5 << 20)
    }

    /// A fetch the repository recorded as waiting for the person (here a subscription that may not fetch by itself came
    /// first, as the viewer's or a gallery's of a large file would) starts as soon as a row that may fetch it arrives: a
    /// 3 MB original under the 5 MB limit is fetched once and drawn, never left on Load.
    @Test(arguments: RoomKind.allCases)
    func aWaitingOriginalStartsWhenARowThatMayFetchItArrives(room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "waiting-then-allowed-\(room)")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: room, declared: declared, rig: rig)
        let original = try #require(TimelineImageSources.sources(of: media, pixels: try TargetPixels(800), automaticLimit: 5 << 20).last)
        let strict = MediaRequest(key: original.key, role: .content, target: .file, priority: .visible, demand: .userAction(declared: .valid(declared)))
        let first = await rig.repository.subscribe(strict, for: MediaConsumer())
        await rig.time.settle()
        let requestsWhileWaiting = rig.transfers.requests.filter { $0 == ImageLoadingRig.downloadPath("original") }.count
        let source = await rig.timelineSource(limit: AutomaticDownloadLimit(bytes: 5 << 20))

        // Act
        let shown = rig.show(media, in: source)
        await rig.time.settle()

        // Assert
        #expect(requestsWhileWaiting == 0)
        #expect(rig.transfers.requests.filter { $0 == ImageLoadingRig.downloadPath("original") }.count == 1)
        #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]], "the row ended as \(String(describing: shown.last))")
        await rig.repository.release(first)
        try await rig.end()
    }

    /// A picture showing Load because it is above the limit loads by itself when the limit is raised above its size.
    @Test(arguments: RoomKind.allCases)
    func raisingTheLimitLoadsAPictureWaitingForLoad(room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "limit-raised-\(room)")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: room, declared: declared, rig: rig)
        let limit = AutomaticDownloadLimit(bytes: 1 << 20)
        let source = await rig.timelineSource(limit: limit)
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let before = shown.last

        // Act
        limit.bytes = 20 << 20
        await rig.time.settle()

        // Assert
        #expect(before == .needsLoad(.valid(declared)))
        #expect(rig.transfers.requests.filter { $0 == ImageLoadingRig.downloadPath("original") }.count == 1)
        #expect(shown.images.map { [$0.width, $0.height] } == [[8, 6]], "the row ended as \(String(describing: shown.last))")
        try await rig.end()
    }

    /// The limit lowered below a picture's size, or set to Never, before its fetch started fetches nothing: the row
    /// offers Load instead.
    @Test(arguments: [Int64(0), 1 << 20], RoomKind.allCases)
    func loweringTheLimitBeforeTheFetchStartsFetchesNothing(lowered: Int64, room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "limit-lowered-\(lowered)-\(room)")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: room, declared: declared, rig: rig)
        let limit = AutomaticDownloadLimit(bytes: 20 << 20)
        let source = await rig.timelineSource(limit: limit)
        let shown = rig.show(media, in: source)

        // Act
        limit.bytes = lowered
        await rig.time.settle()

        // Assert
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original")))
        #expect(shown.last == .needsLoad(.valid(declared)), "the row ended as \(String(describing: shown.last))")
        try await rig.end()
    }

    /// A follow the limit replaced is turned away when its subscription comes back: here the row's first follow (under
    /// "Up to 20 MB") is still waiting for the repository when the limit is set to Never; the new follow subscribes
    /// first, then the old one's subscription comes back while the new one waits, and the old one must give it back at
    /// once. Nothing is fetched and the row offers Load. This is the only guard that turns a stale follow away in an
    /// unencrypted room, where the stale follow's first source is the server's thumbnail.
    @Test(arguments: RoomKind.allCases)
    func aFollowTheLimitReplacedIsTurnedAwayWhenItsSubscriptionComesBack(room: RoomKind) async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "stale-follow-\(room)")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: room, declared: declared, rig: rig)
        let gate = GatedMediaFiles(repository: rig.repository)
        let limit = AutomaticDownloadLimit(bytes: 20 << 20)
        let source = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { RepositoryMediaInterest(repository: gate, scale: 1, limit: limit) })
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        limit.bytes = 0
        await rig.time.settle()
        let heldBeforeLetThrough = gate.calls

        // Act
        gate.letThrough(1)
        await rig.time.settle()
        for number in 2...10 {
            gate.letThrough(number)
            await rig.time.settle()
        }

        // Assert
        #expect(heldBeforeLetThrough == 2, "the old and the new follow each asked once before either came back")
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original")))
        #expect(shown.last == .needsLoad(.valid(declared)), "the row ended as \(String(describing: shown.last))")
        try await rig.end()
    }

    /// The forced order of the same race, with no luck in it: the old follow's subscription reaches the repository after
    /// the person set the limit to Never, and its release is held, so the repository's fetch reaches its last look before
    /// the request while the old follow still holds the original under "Up to 20 MB". The repository reads the limit as
    /// it is then, and nothing is fetched; the row offers Load. An encrypted room, where the original is the follow's
    /// first source.
    @Test func aStaleFollowsFetchReadsTheLimitAsItIsWhenTheRequestWouldGo() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "stale-follow-forced")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: .encrypted, declared: declared, rig: rig)
        let gate = GatedMediaFiles(repository: rig.repository, holdingReleases: true)
        let limit = AutomaticDownloadLimit(bytes: 20 << 20)
        let source = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { RepositoryMediaInterest(repository: gate, scale: 1, limit: limit) })
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        limit.bytes = 0
        await rig.time.settle()

        // Act
        gate.letThrough(1)
        await rig.time.settle()
        let releasesHeldWhileTheFetchRan = gate.releasesWaiting
        let requestsBeforeTheRelease = rig.transfers.requests
        gate.letReleasesGo()
        gate.letThrough(2)
        await rig.time.settle()
        gate.letReleasesGo()
        await rig.time.settle()

        // Assert
        #expect(releasesHeldWhileTheFetchRan == 1, "the old follow's release was not held while the fetch ran")
        #expect(!requestsBeforeTheRelease.contains(ImageLoadingRig.downloadPath("original")), "the original was fetched under the old limit")
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original")))
        #expect(shown.last == .needsLoad(.valid(declared)), "the row ended as \(String(describing: shown.last))")
        try await rig.end()
    }

    /// The order the limit does not decide: the row goes (scrolled out of range, its conversation closed) while its
    /// follow's subscription is on its way, under a limit that allows the original, and the follow's release is held,
    /// so the repository's fetch reaches its last look before the request while the gone row still holds the original.
    /// Nothing is fetched: a subscription whose row went before it arrived counts for nothing (`SubscriptionStanding`).
    @Test func aRowGoneBeforeItsSubscriptionArrivesFetchesNothing() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "gone-row-forced")
        let declared = try ByteCount(3 << 20)
        let media = try Self.photoWithoutThumbnail(in: .encrypted, declared: declared, rig: rig)
        let gate = GatedMediaFiles(repository: rig.repository, holdingReleases: true)
        let limit = AutomaticDownloadLimit(bytes: 20 << 20)
        let source = try #require(await MediaSourceBuilding.built(in: rig.time.activity) { RepositoryMediaInterest(repository: gate, scale: 1, limit: limit) })
        let shown = rig.show(media, in: source)
        await rig.time.settle()
        let token = try #require(shown.token)

        // Act
        source.release(token)
        gate.letThrough(1)
        await rig.time.settle()
        let requestsWhileTheReleaseWasHeld = rig.transfers.requests
        gate.letReleasesGo()
        await rig.time.settle()

        // Assert
        #expect(gate.calls == 1)
        #expect(!requestsWhileTheReleaseWasHeld.contains(ImageLoadingRig.downloadPath("original")), "a row that went fetched its original")
        #expect(!rig.transfers.requests.contains(ImageLoadingRig.downloadPath("original")))
        try await rig.end()
    }

    /// A photo message from Alice in `room` with no thumbnail, its original 8 × 6 pixels declared as `declared`; in an
    /// unencrypted room the server has no thumbnail of it.
    static func photoWithoutThumbnail(in room: RoomKind, declared: ByteCount, rig: ImageLoadingRig) throws -> MediaItem {
        let picture = ImageLoadingRig.png(width: 8, height: 6)
        switch room {
        case .unencrypted:
            rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(picture))
            return try ImageLoadingRig.item(
                MediaMessage(url: ImageLoadingRig.uri("original"), info: MediaInfo(size: ImageLoadingRig.size(800, 600), byteCount: .valid(declared))))
        case .encrypted:
            let original = try ImageLoadingRig.encrypted(picture, at: ImageLoadingRig.uri("original"))
            rig.transfers.answer(ImageLoadingRig.downloadPath("original"), .bytes(original.ciphertext))
            return try Self.encryptedPhoto(original, declared: declared.value)
        }
    }

    /// An encrypted photo message from Alice: `original` declared as `declared` bytes, with `thumbnail` as its encrypted
    /// thumbnail when given (or `thumbnailFile` as it is).
    static func encryptedPhoto(
        _ original: EncryptedImage, declared: Int64, thumbnail: EncryptedImage? = nil, thumbnailFile: EncryptedFile? = nil
    ) throws -> MediaItem {
        let file = thumbnailFile ?? thumbnail?.file
        let info = MediaInfo(
            size: try ImageLoadingRig.size(4000, 3000), byteCount: .valid(try ByteCount(declared)), thumbnailFile: file,
            thumbnailInfo: file.map { _ in ThumbnailInfo(size: .absent) })
        return try ImageLoadingRig.item(MediaMessage(file: original.file, info: info))
    }
}
