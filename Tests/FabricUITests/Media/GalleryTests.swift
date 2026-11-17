import FabricCore
import FabricMedia
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The media gallery over a real account store (MEDIA-09; ES 1.5, DC 7.8): a query over the stored timeline that
/// extends the room's history through the room's own gaps and follows redactions.
@MainActor
@Suite(.scratchDirectory)
struct GalleryTests {
    /// The room.
    static let room = GalleryIDs.room("gallery")

    /// Times in UTC with the POSIX locale, so nothing depends on the machine.
    static var formatter: TimeFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A gallery context over `store` with `frames`, `pagination` and `eviction`, formatting in UTC with the POSIX
    /// locale.
    private func context(
        _ store: GalleryStore, frames: GalleryFrames, pagination: any PaginationRequesting, eviction: any MediaEvicting
    ) -> GalleryContext {
        GalleryContext(
            own: GalleryStore.own, reader: store.readers, feed: store.feed, scheduler: frames, pagination: pagination,
            eviction: eviction, formatter: Self.formatter)
    }

    /// A room of 120 text messages and 6 files, of which the newest 30 events arrive in the live sync with a gap
    /// before them and the older 96 are served by the fake server in four pages. The gallery opened from that state
    /// fills the gap page by page until the start of history and lists exactly the 6 files, newest first, without
    /// creating a gap; the bytes of every file are then cached through the opener. When two files are redacted the
    /// gallery lists exactly the other 4 in the same order, evicts exactly the two files' cached bytes once, and keeps
    /// the cached bytes of the 4 that remain. A read that walks more than one window of rows is
    /// `galleryReadWalksStoredWindowsUntilTheFirstGap`'s subject.
    ///
    /// Weaker oracle: the homeserver is a fake that serves its pages through the production timeline merge and
    /// the downloads are scripted, and the files are clear; the redaction cascade, the timeline, the gap
    /// machinery and the media cache are the production ones. The variant against tuwunel with nio sending 100
    /// encrypted files needs the app's composition root and runs with W12.1.
    @Test func galleryShowsExactlyUnredactedFilesAndEvictsRedacted() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        let history = GalleryHistory(total: 126, liveCount: 30, pageSize: 24, fileEvery: 21, redactEvery: 3)
        try await store.syncLimited(history.live, in: Self.room, prevBatch: "t0")
        let pagination = FillingPagination(store: store, room: Self.room, pages: history.olderPages)
        try await GalleryMediaHarness.with { media in
            let frames = GalleryFrames()
            let gallery = GalleryDriver(frames: frames, feed: store.feed) {
                GalleryModel(context: context(store, frames: frames, pagination: pagination, eviction: media.repository), room: Self.room)
            }
            let model = gallery.model
            await gallery.run("every file is listed") { model.content.entries.count == history.files.count }
            let opener = MediaOpener(files: media.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 0) }))
            for entry in model.content.entries {
                try await opener.open(entry).close()
            }
            let digests = try history.files.map { try media.originalDigest(of: GalleryHistory.uri(of: $0)) }
            var cachedBefore = 0
            for digest in digests where try await media.cache.lookup(digest) != nil {
                cachedBefore += 1
            }
            let listedBefore = model.content.entries.map(\.id)
            let redacted = history.redactedFiles
            let redactions = redacted.enumerated().map { index, file in
                GalleryEvent.redaction("redact-\(index)", of: file, at: history.endOfTime + Int64(index))
            }

            // Act
            try await store.sync(redactions, in: Self.room)
            await gallery.run("the redacted files left the list") { model.content.entries.count == history.files.count - redacted.count }
            await gallery.run("the redacted files' eviction ended") { !model.evictions.isEmpty }
            let listedAfter = model.content.entries.map(\.id)
            var cachedRedacted = 0
            var cachedKept = 0
            for file in history.files {
                let present = try await media.cache.lookup(media.originalDigest(of: GalleryHistory.uri(of: file))) != nil
                if present, redacted.contains(file) { cachedRedacted += 1 }
                if present, !redacted.contains(file) { cachedKept += 1 }
            }
            let parameters = GalleryParameters(room: Self.room, filter: .all, depth: .initial, formatter: Self.formatter)
            let scan = try await store.readers.read { snapshot throws(StoreFailure) in
                try GalleryDefinition(own: GalleryStore.own).read(parameters, in: snapshot)
            }
            let gaps = scan.value.pages.flatMap(\.rows).filter { row in if case .gap = row.content { true } else { false } }.count

            // Assert
            #expect(listedBefore == history.files.reversed().map { GalleryIDs.event($0) })
            #expect(cachedBefore == 6)
            #expect(pagination.demands.count == 4)
            #expect(listedAfter == history.files.reversed().filter { !redacted.contains($0) }.map { GalleryIDs.event($0) })
            #expect(redacted.count == 2)
            #expect(listedAfter.count == 4)
            #expect(model.evictions.count == 1)
            #expect(Set(model.evictions.first?.evictedURIs ?? []) == Set(redacted.map(GalleryHistory.uri(of:))))
            #expect(cachedRedacted == 0)
            #expect(cachedKept == 4)
            #expect(gaps == 0)
            if case .loaded(let output, _) = model.content {
                #expect(output.older == .boundary(.roomStart))
            } else {
                Issue.record("the gallery is not loaded: \(model.content)")
            }
        }
        await store.release()
    }

    /// One gallery read walks the room's stored rows from the live end in windows of 400 rows, one window after
    /// another in the same snapshot, until the first gap: with 450 stored events after a gap, a file in the newest
    /// window and one in the window before it are both listed, the walk ends at the gap, and every stored row and the
    /// gap row were scanned.
    @Test func galleryReadWalksStoredWindowsUntilTheFirstGap() async throws {
        // Arrange
        let store = try await GalleryStore.make()
        try await store.join(Self.room)
        let history = GalleryHistory(total: 450, liveCount: 450, pageSize: 450, fileEvery: 225, redactEvery: 1)
        try await store.syncLimited(history.live, in: Self.room, prevBatch: "t0")
        let definition = GalleryDefinition(own: GalleryStore.own)
        let parameters = GalleryParameters(room: Self.room, filter: .all, depth: .initial, formatter: Self.formatter)

        // Act
        let scan = try await store.readers.read { snapshot throws(StoreFailure) in
            try definition.read(parameters, in: snapshot)
        }
        let walked = definition.build(scan.value, parameters: parameters, prior: .nothingShown)
        let walkEndedAtTheGap = if case .gap = walked.older { true } else { false }
        await store.release()

        // Assert
        #expect(history.files == ["file-0", "file-225"])
        #expect(scan.value.pages.count == 2)
        #expect(walked.entries.map(\.id) == ["file-225", "file-0"].map { GalleryIDs.event($0) })
        #expect(walked.scannedRows == 451)
        #expect(walkEndedAtTheGap, "the walk ended at \(walked.older)")
    }
}

/// The history of the acceptance scenario: events 0 to `total - 1` oldest first, a file at every `fileEvery`th index.
struct GalleryHistory: Sendable {
    /// The first timestamp in milliseconds.
    static let start: Int64 = 1_700_000_100_000

    /// All events, oldest first.
    let events: [GalleryEvent]
    /// The newest events, which arrive in the live sync.
    let live: [GalleryEvent]
    /// The older events in pages of the server, newest page first.
    let olderPages: [OlderPage]
    /// The file event IDs (without `$`), oldest first.
    let files: [String]
    /// Every how many files one is redacted.
    let redactEvery: Int

    /// A history of `total` events whose newest `liveCount` arrive in the sync and whose older ones come in pages of
    /// `pageSize`, with a file at every `fileEvery`th event and every `redactEvery`th file redacted.
    init(total: Int, liveCount: Int, pageSize: Int, fileEvery: Int, redactEvery: Int) {
        self.redactEvery = redactEvery
        var events: [GalleryEvent] = []
        var files: [String] = []
        for index in 0..<total {
            let timestamp = Self.start + Int64(index) * 1_000
            if index % fileEvery == 0 {
                let id = "file-\(index)"
                files.append(id)
                events.append(.file(id, at: timestamp))
            } else {
                events.append(.text("text-\(index)", at: timestamp))
            }
        }
        self.events = events
        self.files = files
        live = Array(events[(total - liveCount)...])
        var pages: [OlderPage] = []
        var upper = total - liveCount
        var token = 1
        while upper > 0 {
            let lower = max(upper - pageSize, 0)
            pages.append(OlderPage(events: Array(events[lower..<upper]), end: lower > 0 ? "t\(token)" : nil))
            upper = lower
            token += 1
        }
        olderPages = pages
    }

    /// The timestamp after the last event.
    var endOfTime: Int64 {
        Self.start + Int64(events.count) * 1_000
    }

    /// The files that get redacted: every `redactEvery`th file, oldest first.
    var redactedFiles: [String] {
        files.enumerated().filter { $0.offset % redactEvery == 0 }.map(\.element)
    }

    /// The content URI of file `id`.
    static func uri(of id: String) -> MxcUri {
        do {
            return try MxcUri("mxc://example.org/\(id)")
        } catch {
            preconditionFailure("test media IDs are valid: \(id)")
        }
    }
}

/// The URIs an eviction outcome evicted.
extension EvictionOutcome {
    /// The evicted URIs, none for a failed eviction.
    var evictedURIs: [MxcUri] {
        switch self {
        case .evicted(let uris): uris
        case .failed: []
        }
    }
}
