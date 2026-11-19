import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// What the media viewer (C71) asked of picture loading (the lead's message of 2026-11-17): (a) the byte progress of an
/// original's download, as a fraction of its size; (b) the row's picture kept while the viewer shows it, and a viewer-size
/// thumbnail asked at the person's priority for a picture whose row is not drawn; (c) the original asked as
/// `GalleryMediaRequests.original` builds it, at the person's priority, on the person's action.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ViewerLoadingTests {
    /// (a) While an original arrives, the opener hands the viewer the bytes received as a fraction of the size, read from the
    /// transfer the repository names for that original; the follower ends with the opening.
    @Test func anOriginalsDownloadReportsItsBytesAsAFraction() async throws {
        // Arrange
        let rig = try ImageLoadingRig(named: "viewer-progress")
        let bytes = ImageLoadingRig.png(width: 32, height: 24)
        rig.transfers.answer(ImageLoadingRig.downloadPath("photo"), .after(.seconds(1), bytes))
        let media = MediaMessage(url: try ImageLoadingRig.uri("photo"), info: MediaInfo(byteCount: .valid(try ByteCount(Int64(bytes.count)))))
        let entry = GalleryEntry(try ImageLoadingRig.item(media, name: "harbour.png"))
        let downloads = ScriptedDownloadProgress(time: rig.time.timeSource, counts: [(250, 1_000)])
        let opener = MediaOpener(files: rig.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 1_700_000_000) }), downloads: downloads)
        let recorder = ProgressRecorder()
        guard case .request(let original) = GalleryMediaRequests.original(of: entry) else {
            Issue.record("no request for the original")
            return
        }

        // Act
        let opening = rig.time.activity.root("test.viewer.open") { await Self.opens(entry, with: opener, telling: recorder) }
        await rig.time.settle()
        let whileArriving = recorder.seen
        await rig.time.advance(by: .seconds(1))
        let opened = await opening.value

        // Assert
        #expect(opened)
        #expect(downloads.followed == [TransferID(owner: original.key.digest.hex, part: .original)])
        #expect(whileArriving.contains(.downloading(nil)))
        #expect(whileArriving.last == .downloading(0.25), "the viewer heard \(whileArriving)")
        #expect(downloads.ended == 1, "the follower outlived the opening")
        try await rig.end()
    }

    /// Opens `entry`'s original through `opener` as the viewer does, telling `recorder` each progress, and closes it;
    /// whether it opened.
    static func opens(_ entry: GalleryEntry, with opener: MediaOpener, telling recorder: ProgressRecorder) async -> Bool {
        do throws(MediaOpenFailure) {
            let file = try await opener.open(entry) { recorder.seen.append($0) }
            file.close()
            return true
        } catch {
            return false
        }
    }

    /// (b) A row the viewer keeps holds its interest and its picture however far the conversation scrolls, where a row it
    /// does not keep gives them back; let go, a row out of range gives them back at once, and one in range keeps them.
    @Test func aRowTheViewerKeepsHoldsItsPictureWhileItShowsIt() async throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let frames = try await Self.photoRows(count: 30)
        let screen: CGFloat = 600
        let top = NSRect(x: 0, y: 0, width: 600, height: screen)
        interest.viewportChanged(frames: frames, viewport: top)
        let kept = frames[0].item.id
        let other = frames[1].item.id
        let nearby = frames[2].item.id
        let picture = try #require(ImageLoadingRig.bitmap(width: 8, height: 6, seed: 3))
        for row in [kept, other, nearby] {
            media.deliveries[row]?(.picture(picture))
        }
        let keptToken = try #require(media.tokens[kept])

        // Act
        interest.keep(kept)
        interest.keep(nearby)
        interest.letGo(nearby)
        let nearbyHeld = interest.heldRows.contains(nearby)
        let far = NSRect(x: 0, y: 5_000, width: 600, height: screen)
        let releaseRange = far.insetBy(dx: 0, dy: -screen * TimelineMediaInterest.releaseScreens)
        interest.viewportChanged(frames: frames.filter { $0.rect.intersects(releaseRange) }, viewport: far)
        let keptPicture = interest.image(for: kept)
        let otherPicture = interest.image(for: other)
        let keptHeldFar = media.held[keptToken] != nil
        interest.letGo(kept)

        // Assert
        #expect(nearbyHeld, "a row let go in range gave its picture back")
        #expect(keptPicture === picture)
        #expect(keptHeldFar)
        #expect(otherPicture == nil)
        #expect(media.held[keptToken] == nil, "the row let go far away kept its interest")
        #expect(interest.image(for: kept) == nil)
    }

    /// (b, c) The viewer's picture of a row it does not draw is a 1440-pixel thumbnail asked at the person's priority, the
    /// gallery's cells keep `.visible`, and the original is asked at the person's priority on their action.
    @Test func theViewersThumbnailAndOriginalAreAskedAtThePersonsPriority() throws {
        // Arrange
        let plain = GalleryEntry(
            try ImageLoadingRig.item(MediaMessage(url: try ImageLoadingRig.uri("photo"), info: MediaInfo(byteCount: .valid(try ByteCount(300_000))))))
        let withThumbnail = GalleryEntry(
            try ImageLoadingRig.item(
                MediaMessage(
                    url: try ImageLoadingRig.uri("photo"),
                    info: MediaInfo(byteCount: .valid(try ByteCount(9_000_000)), thumbnailUrl: try ImageLoadingRig.uri("photo-thumb")))))
        let viewerSize = try TargetPixels(1_440)

        // Act
        let viewer = GalleryMediaRequests.thumbnail(of: plain, pixels: viewerSize, automaticLimit: 5 << 20, priority: .userInitiated)
        let viewerFromThumbnail = GalleryMediaRequests.thumbnail(
            of: withThumbnail, pixels: viewerSize, automaticLimit: 5 << 20, priority: .userInitiated)
        let cell = GalleryMediaRequests.thumbnail(of: plain, pixels: try TargetPixels(200), automaticLimit: 5 << 20)
        let original = GalleryMediaRequests.original(of: plain)

        // Assert
        guard case .request(let viewerRequest) = viewer, case .request(let thumbnailRequest) = viewerFromThumbnail,
            case .request(let cellRequest) = cell, case .request(let originalRequest) = original
        else {
            Issue.record("a plan asked nothing: \(viewer), \(viewerFromThumbnail), \(cell), \(original)")
            return
        }
        #expect(viewerRequest.priority == .userInitiated)
        #expect(viewerRequest.target == .image(viewerSize))
        #expect(thumbnailRequest.priority == .userInitiated)
        #expect(thumbnailRequest.key.variant == .senderThumbnail)
        #expect(cellRequest.priority == .visible)
        #expect(originalRequest.priority == .userInitiated)
        #expect(originalRequest.target == .file)
        #expect(originalRequest.demand == .userAction(declared: .valid(try ByteCount(300_000))))
    }

    /// `count` photo messages from Alice read from a real store, each given a 200 pt frame in order.
    static func photoRows(count: Int) async throws -> [RowFrame] {
        let store = try await ListsStore.make(named: "viewer-keep")
        try await store.join(TimelineMediaInterestTests.room, name: "Media", members: [ListsStore.alice])
        try await store.sync((0..<count).map(TimelineMediaInterestTests.photo))
        let window = TimelineWindow(store: store)
        _ = await window.show(TimelineMediaInterestTests.room)
        let media = window.timeline.displayed.filter { if case .media = $0.content { true } else { false } }
        window.close()
        await store.release()
        return media.enumerated().map { index, item in RowFrame(item: item, rect: NSRect(x: 0, y: CGFloat(index) * 200, width: 600, height: 200)) }
    }
}

/// The progress the viewer heard, in order.
@MainActor
final class ProgressRecorder {
    /// What arrived.
    var seen: [MediaViewerProgress] = []
}

/// A download progress source that hands scripted counts for each transfer it is asked to follow, then waits, on the rig's
/// clock, until cancelled.
final class ScriptedDownloadProgress: DownloadProgressSource, Sendable {
    /// The transfers followed and the followers that ended.
    private let state = Mutex(ScriptedDownloadState())
    /// The counts handed to each follower: received, and the size.
    private let counts: [(Int64, Int64?)]
    /// The clock a follower waits on.
    private let clock: OpenedClock

    /// A source handing `counts`, waiting on `time`.
    init(time: TimeSource, counts: [(Int64, Int64?)]) {
        self.counts = counts
        clock = OpenedClock.continuous(of: time)
    }

    /// The transfers followed, in order.
    var followed: [TransferID] {
        state.withLock { $0.followed }
    }

    /// The followers that ended.
    var ended: Int {
        state.withLock { $0.ended }
    }

    /// Hands the counts, then waits until cancelled.
    func forwardReceivedBytes(of transfer: TransferID, to receive: @MainActor (Int64, Int64?) -> Void) async {
        state.withLock { $0.followed.append(transfer) }
        for (received, expected) in counts {
            await receive(received, expected)
        }
        try? await clock.sleep(for: .seconds(3_600))
        state.withLock { $0.ended += 1 }
    }
}

/// What `ScriptedDownloadProgress` recorded.
private struct ScriptedDownloadState {
    /// The transfers followed.
    var followed: [TransferID] = []
    /// The followers that ended.
    var ended = 0
}
