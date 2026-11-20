import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// What the gallery lists and requests for each kind of file: filters, thumbnails, sources and eviction of every
/// content URI of a message (ES 1.5, MEDIA-09).
@MainActor
@Suite(.scratchDirectory)
struct GalleryContentTests {
    /// The room.
    static let room = GalleryIDs.room("content")

    /// A gallery model over `store`, driven on `frames`.
    private func makeGallery(
        _ store: GalleryStore, frames: GalleryFrames, pagination: any PaginationRequesting = UnavailablePagination(),
        eviction: any MediaEvicting = RecordingEviction(), filter: GalleryFilter = .all
    ) -> GalleryDriver {
        GalleryDriver(frames: frames, feed: store.feed) {
            GalleryModel(
                context: GalleryContext(
                    own: GalleryStore.own, reader: store.readers, feed: store.feed, scheduler: frames, pagination: pagination,
                    eviction: eviction, formatter: GalleryTests.formatter),
                room: Self.room, filter: filter)
        }
    }

    /// One image, video, audio clip, file and sticker, in that order: `all` lists the four files newest first
    /// and never the sticker, and each other filter lists exactly its own kind, switching in one read.
    @Test func filtersListOnlyTheirOwnKindAndStickersNever() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync(GalleryEvent.oneOfEachKind(), in: Self.room)
        let frames = GalleryFrames()
        let gallery = makeGallery(store, frames: frames)
        let model = gallery.model
        await gallery.run("the four files are listed") { model.content.entries.count == 4 }

        // Act
        var listed: [GalleryFilter: [String]] = [.all: model.content.entries.map(\.id.rawValue)]
        for (filter, kind) in [(GalleryFilter.images, MediaKind.image), (.videos, .video), (.audio, .audio), (.files, .file)] {
            model.setFilter(filter)
            await gallery.run("only \(filter) is listed") { model.content.entries.map(\.kind) == [kind] }
            listed[filter] = model.content.entries.map(\.id.rawValue)
        }

        // Assert
        #expect(listed[.all] == ["$file", "$audio", "$video", "$image"])
        #expect(listed[.images] == ["$image"])
        #expect(listed[.videos] == ["$video"])
        #expect(listed[.audio] == ["$audio"])
        #expect(listed[.files] == ["$file"])
        await store.release()
    }

    /// A file's thumbnail is the sender's when the message carries one, an image's and a document's alike (a document
    /// row draws it); an image without one is drawn from its original only under the automatic limit's rules, and
    /// audio, files and videos without a thumbnail show their kind's symbol, so no cell downloads an original behind the
    /// user's back.
    @Test func thumbnailsUseTheSendersThumbnailOrTheSymbolNeverALargeOriginal() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync(GalleryEvent.thumbnailCases(), in: Self.room)
        let frames = GalleryFrames()
        let gallery = makeGallery(store, frames: frames)
        let model = gallery.model
        await gallery.run("the six files are listed") { model.content.entries.count == 6 }
        let pixels = try TargetPixels(200)

        // Act
        let plans = Dictionary(
            uniqueKeysWithValues: model.content.entries.map { ($0.id.rawValue, GalleryMediaRequests.thumbnail(of: $0, pixels: pixels)) })
        let thumbnailed = plans["$thumbnailed"]
        let plain = plans["$plain"]

        // Assert
        guard case .request(let senderThumbnail)? = thumbnailed, case .request(let original)? = plain else {
            Issue.record("expected requests for the two images, got \(String(describing: plans))")
            return
        }
        #expect(senderThumbnail.key.variant == .senderThumbnail)
        #expect(senderThumbnail.key.uri == GalleryHistory.uri(of: "small"))
        #expect(senderThumbnail.demand == .automatic)
        #expect(original.key.variant == .original)
        #expect(original.key.uri == GalleryHistory.uri(of: "plain"))
        #expect(original.demand == .automaticUpTo(try ByteCount(5 << 20), declared: .valid(try ByteCount(64))))
        #expect(plans["$clip"] == .symbolOnly)
        #expect(plans["$song"] == .symbolOnly)
        #expect(plans["$paper"] == .symbolOnly)
        guard case .request(let leaflet)? = plans["$leaflet"] else {
            Issue.record("expected the document's own thumbnail, got \(String(describing: plans["$leaflet"]))")
            return
        }
        #expect(leaflet.key.variant == .senderThumbnail)
        #expect(leaflet.key.uri == GalleryHistory.uri(of: "leaflet-small"))
        #expect(leaflet.demand == .automatic)
        await store.release()
    }

    /// Both grids keep the play mark after the picture arrives and omit it when the tile cannot play a video.
    @Test(arguments: [DesignAppearance.light, .dark])
    func playableVideoKeepsItsMarkOverTheThumbnail(appearance: DesignAppearance) async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync(
            [
                .file("clip", kind: "m.video", at: 1_700_000_101_000),
                .file("picture", kind: "m.image", at: 1_700_000_102_000),
            ], in: Self.room)
        let gallery = makeGallery(store, frames: GalleryFrames())
        await gallery.run("media entries are listed") { gallery.model.content.entries.count == 2 }
        let entries = gallery.model.content.entries
        let playable = try #require(entries.first { $0.id.rawValue == "$clip" })
        let picture = try #require(entries.first { $0.id.rawValue == "$picture" })
        let thumbnail = try PictureKeepingTests.image(side: 16)
        let files = try CountingMediaFiles.overRepository(named: "video-marks")
        let appearanceName: NSAppearance.Name = appearance == .dark ? .darkAqua : .aqua
        let result = SearchFileResult(
            event: playable.id, room: Self.room, name: playable.shownName, kind: .visual, sender: SearchSender(user: nil, name: ""),
            roomName: "", date: "", media: playable.item)
        let unavailable = SearchFileResult(
            event: try EventId("$unavailable"), room: Self.room, name: "Unavailable", kind: .visual, sender: SearchSender(user: nil, name: ""),
            roomName: "", date: "")

        // Act
        let tile = FilesTileItem()
        tile.configure(playable, files: files, limit: 0) {}
        tile.view.appearance = NSAppearance(named: appearanceName)
        tile.view.setFrameSize(NSSize(width: 120, height: 120))
        tile.viewDidLayout()
        let filesMark = try #require(tile.view.subviews.flatMap(\.subviews).compactMap { $0 as? VideoPlayMark }.first)
        let beforeFiles = !filesMark.isHidden
        tile.draw(thumbnail)
        let afterFiles = !filesMark.isHidden
        let filesFrame = filesMark.frame
        filesMark.updateLayer()
        let filesTint = filesMark.layer?.backgroundColor
        tile.configure(picture, files: files, limit: 0) {}
        tile.stopThumbnail()
        let photoHasMark = !filesMark.isHidden

        let search = SearchVisualsRowView(files: [result, unavailable], pictures: [:])
        search.appearance = NSAppearance(named: appearanceName)
        search.setFrameSize(NSSize(width: 400, height: 120))
        search.layout()
        let searchMark = try #require(search.tile(at: 0)?.subviews.compactMap { $0 as? VideoPlayMark }.first)
        let beforeSearch = !searchMark.isHidden
        search.show(thumbnail, for: playable.id)
        let unavailableMark = search.tile(at: 1)?.subviews.compactMap { $0 as? VideoPlayMark }.first
        searchMark.updateLayer()
        await store.release()

        // Assert
        #expect(beforeFiles && afterFiles && !photoHasMark)
        #expect(beforeSearch && !searchMark.isHidden && unavailableMark?.isHidden == true)
        #expect(filesMark.image != nil && searchMark.image != nil)
        #expect(filesFrame == NSRect(x: 38, y: 38, width: 44, height: 44))
        #expect(searchMark.frame == NSRect(x: 26, y: 26, width: 44, height: 44))
        #expect(filesTint == FabricColor.resolved(.mediaDim, in: appearance).color.cgColor)
        #expect(searchMark.layer?.backgroundColor == filesTint)
    }

    /// The automatic download limit Settings › Media chose is the limit an image without a sender thumbnail is drawn
    /// under.
    @Test func imageWithoutAThumbnailIsDrawnUnderTheChosenAutomaticLimit() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync(GalleryEvent.thumbnailCases(), in: Self.room)
        let frames = GalleryFrames()
        let gallery = makeGallery(store, frames: frames)
        let model = gallery.model
        await gallery.run("the six files are listed") { model.content.entries.count == 6 }
        let plain = try #require(model.content.entries.first { $0.id.rawValue == "$plain" })

        // Act
        let plan = GalleryMediaRequests.thumbnail(of: plain, pixels: try TargetPixels(200), automaticLimit: 5_242_880)

        // Assert
        guard case .request(let original) = plan else {
            Issue.record("expected a request, got \(plan)")
            return
        }
        #expect(original.demand == .automaticUpTo(try ByteCount(5_242_880), declared: .valid(try ByteCount(64))))
        await store.release()
    }

    /// A message with a thumbnail has two content URIs, and redacting it evicts both exactly once: a later,
    /// unrelated commit evicts nothing again.
    @Test func redactedFileEvictsItsThumbnailToo() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync([GalleryEvent.withThumbnail("doomed", at: 1_700_000_101_000), .file("kept", at: 1_700_000_102_000)], in: Self.room)
        let frames = GalleryFrames()
        let eviction = RecordingEviction()
        let gallery = makeGallery(store, frames: frames, eviction: eviction)
        let model = gallery.model
        await gallery.run("both files are listed") { model.content.entries.count == 2 }

        // Act
        try await store.sync([.redaction("redact", of: "doomed", at: 1_700_000_103_000)], in: Self.room)
        await gallery.run("the redacted file left the list") { model.content.entries.count == 1 }
        await gallery.run("the redacted file's eviction ended") { !model.evictions.isEmpty }
        let reads = model.statistics.applications
        try await store.sync([.text("later", at: 1_700_000_104_000)], in: Self.room)
        await gallery.run("the later commit was read") { model.statistics.applications > reads }

        // Assert
        #expect(model.content.entries.map(\.id.rawValue) == ["$kept"])
        #expect(eviction.requests == [[GalleryHistory.uri(of: "doomed"), GalleryHistory.uri(of: "doomed-thumb")]])
        #expect(model.evictions == [.evicted([GalleryHistory.uri(of: "doomed"), GalleryHistory.uri(of: "doomed-thumb")])])
        await store.release()
    }

    /// A gap the server cannot fill ends the search: the gallery asks once, shows the files it has with the gap
    /// still before them, and reports the history as unavailable instead of asking again.
    @Test func unfillableGapStopsTheSearchWithoutRepeatingItself() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.syncLimited(
            [.file("recent", at: 1_700_000_101_000), .text("chatter", at: 1_700_000_102_000)], in: Self.room, prevBatch: "t0")
        let frames = GalleryFrames()
        let pagination = UnavailablePagination()
        let gallery = makeGallery(store, frames: frames, pagination: pagination)
        let model = gallery.model

        // Act
        await gallery.run("the recent file is listed") { model.content.entries.count == 1 }
        await gallery.run("the history is reported unavailable") { model.backward.isUnavailable }

        // Assert
        guard case .loaded(let output, _) = model.content, case .gap(let gap) = output.older else {
            Issue.record("expected a gallery that still ends at a gap, got \(model.content)")
            return
        }
        #expect(model.content.entries.map(\.id.rawValue) == ["$recent"])
        #expect(model.backward == .unavailable(gap))
        #expect(pagination.demands.count == 1)
        await store.release()
    }

    /// A file message that names no source cannot be opened, and one whose attachment uses an algorithm Fabric
    /// does not support fails as undecryptable, both before any request is made.
    @Test func entriesWithoutAUsableSourceFailToOpenBeforeAnyRequest() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        try await store.sync(GalleryEvent.unusableSources(), in: Self.room)
        let frames = GalleryFrames()
        let gallery = makeGallery(store, frames: frames)
        let model = gallery.model
        await gallery.run("both files are listed") { model.content.entries.count == 2 }
        let byID = Dictionary(uniqueKeysWithValues: model.content.entries.map { ($0.id.rawValue, $0) })

        // Act
        let outcomes = try await GalleryMediaHarness.with { media in
            let opener = MediaOpener(files: media.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 0) }))
            var failures: [String: MediaOpenFailure] = [:]
            for (id, entry) in byID {
                do throws(MediaOpenFailure) {
                    try await opener.open(entry).close()
                } catch {
                    failures[id] = error
                }
            }
            return OpenOutcomes(failures: failures, requests: media.transfers.requests)
        }

        // Assert
        #expect(outcomes.failures["$sourceless"] == .noSource)
        #expect(outcomes.failures["$exotic"] == .undecryptable(.decryption(.unsupportedAlgorithm("A128CTR"))))
        #expect(outcomes.requests.isEmpty)
        await store.release()
    }
}

/// What opening entries produced: the failures by event and the downloads the repository was asked for.
struct OpenOutcomes: Sendable {
    /// The failure of each entry that failed.
    let failures: [String: MediaOpenFailure]
    /// The request paths of the downloads.
    let requests: [String]
}

/// Whether the server reported a gap unavailable.
extension PaginationActivity {
    /// `true` once a request ended with "history unavailable here".
    var isUnavailable: Bool {
        if case .unavailable = self { true } else { false }
    }
}
