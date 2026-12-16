import AppKit
import FabricComponents
import CoreImage
import AVFoundation
import FabricAPI
import FabricAppRole
import FabricCore
import FabricMedia
import FabricStrings
import FabricProtocol
import FabricTestScratch
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// The media viewer (DESIGN.md C71) inside the production main window over the design corpus: Ben's image in Design
/// Review opened from its row, fitted once its original arrives and zoomed in one step; then, over a source the render
/// scripts, loading (the row's picture with the bar), failed (the reason and Try Again) and a video; each in light and
/// dark, each sidecar reading the viewer's header, its glass regions and, in the failure, its words.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaViewerRenders {
    /// Every state of the viewer renders in the assembled window in light and dark.
    @Test func mediaViewerRendersInTheWindowInLightAndDark() async throws {
        let folder = try DesignRenders.folder(named: "media-viewer")
        let fixtures = try TestScratch.newFolder(named: "media-viewer-originals")
        let unreadableMovie = fixtures.appending(path: "unreadable.mp4")
        try Data("A deliberately unreadable movie".utf8).write(to: unreadableMovie)

        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            let image = try #require(corpus.manifest.mediaEvents[.benImage])
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            let nsWindow = try #require(scene.window)
            try await scene.settle("Ben's image drawn") {
                guard let row = window.timeline.displayed.first(where: { Self.event(of: $0) == image }) else {
                    return false
                }
                return window.timeline.environment.media?.image(for: row.id) != nil
            }
            let row = try #require(window.timeline.displayed.first { Self.event(of: $0) == image })
            let key = try #require(window.timeline.model?.key)
            var outputs: [RenderOutput] = []

            await scene.operate("scene.openViewer") { window.pane.openRow(row, in: key) }
            try await scene.settle("the original shown") { MediaViewer.showing(in: nsWindow)?.view.showsOriginal == true }
            outputs += try await Self.render("fitted", in: scene, into: folder)

            let picture = try #require(MediaViewer.showing(in: nsWindow)?.view.picture)
            let fitted = picture.magnification
            // This still needs the final scale. AppKit animations run outside the scene's manual clock.
            picture.zoomDuration = 0
            await scene.operate("scene.zoomIn") { MediaViewer.showing(in: nsWindow)?.perform(.zoomIn) }
            #expect(picture.magnification > fitted)
            #expect(picture.magnification == picture.zoom?.scale)
            outputs += try await Self.render("zoomed", in: scene, into: folder)
            await scene.operate("scene.closeViewer") { MediaViewer.showing(in: nsWindow)?.close() }

            let preview = window.timeline.environment.media?.image(for: row.id)
            let source = RenderViewerSource(preview: preview)
            let sequence = try #require(MediaViewerSequence.conversation(window.timeline.displayed, opening: image))
            await scene.operate("scene.openLoading") {
                MediaViewer.show(sequence, in: nsWindow, source: source)
                source.progress(.downloading(0.4))
            }
            outputs += try await Self.render("loading", in: scene, into: folder)
            await scene.operate("scene.fail") {
                source.answer(.failure(.unavailable(.network(.serverUnavailable(status: 503)))))
            }
            try await scene.settle("the failure shown") { MediaViewer.showing(in: nsWindow)?.view.phase.isFailure == true }
            outputs += try await Self.render("failed", in: scene, into: folder)
            await scene.operate("scene.closeFailed") { MediaViewer.showing(in: nsWindow)?.close() }

            let previewBounds = CGRect(origin: .zero, size: CGSize(width: 720, height: 480))
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: previewBounds)
            let brightPreview = try #require(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(white, from: previewBounds))
            let bright = RenderViewerSource(preview: brightPreview)
            await scene.operate("scene.openBrightFailure") {
                MediaViewer.show(sequence, in: nsWindow, source: bright)
            }
            try await scene.settle("the bright preview shown") {
                MediaViewer.showing(in: nsWindow)?.view.showsPicture == true
            }
            let brightViewer = try #require(MediaViewer.showing(in: nsWindow))
            await scene.operate("scene.failBrightPreview") {
                brightViewer.view.update(.failed(reason: Self.permanentReason, canRetry: false))
            }
            for contrast in [DesignContrast.standard, .high] {
                for appearance in SnapshotAppearance.allCases {
                    brightViewer.view.increasesContrast = contrast == .high
                    let key = try RenderKey(surface: "c71", state: "failed-bright-permanent", appearance: appearance, contrast: contrast, size: .small)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            await scene.operate("scene.closeBrightFailure") {
                brightViewer.close()
                bright.answer(.failure(.interrupted))
            }

            let video = try #require(Self.video(of: sequence.current))
            let videoSequence = try #require(MediaViewerSequence(items: [video], index: 0))
            let videoSource = RenderViewerSource(preview: preview)
            await scene.operate("scene.openVideo") {
                MediaViewer.show(videoSequence, in: nsWindow, source: videoSource)
            }
            try await scene.settle("the video original requested") { videoSource.isWaiting }
            outputs += try await Self.render("video-loading", in: scene, into: folder)
            let sample = DesignRepository.root.appending(path: "Tests/FabricDesignTests/Fixtures/Media/viewer-still.mp4")
            videoSource.answer(.success(OpenedFile(kind: .video, title: video.fileName, plaintext: .cacheFile(sample))))
            try #require(await videoSource.videoReadiness() == true)
            #expect(MediaViewer.showing(in: nsWindow)?.videoPlays == false)
            outputs += try await Self.render("video", in: scene, into: folder)
            await scene.operate("scene.closeVideo") {
                MediaViewer.showing(in: nsWindow)?.close()
            }

            let failedVideo = RenderViewerSource(preview: preview)
            await scene.operate("scene.openUnreadableVideo") {
                MediaViewer.show(videoSequence, in: nsWindow, source: failedVideo)
            }
            try await scene.settle("the unreadable video requested") { failedVideo.isWaiting }
            failedVideo.answer(.success(OpenedFile(kind: .video, title: video.fileName, plaintext: .cacheFile(unreadableMovie))))
            try #require(await failedVideo.videoReadiness() == false)
            #expect(MediaViewer.showing(in: nsWindow)?.view.phase.isFailure == true)
            outputs += try await Self.render("video-failed", in: scene, into: folder)
            await scene.operate("scene.closeUnreadableVideo") {
                MediaViewer.showing(in: nsWindow)?.close()
            }
            return outputs
        }

        let outputs = run.value
        #expect(outputs.count == 9 * SnapshotAppearance.allCases.count)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            let views = output.sidecar.views
            let words = views.flatMap(\.textRuns).map(\.text).joined(separator: " ")
            #expect(words.contains("Ben"), "\(output.sidecar.render): the header names the sender")
            let regions = Set(views.compactMap(\.identifier))
            #expect(regions.contains("fabric.design.media-viewer-controls"), "\(output.sidecar.render)")
            let showsRetry = views.contains { $0.identifier == "fabric.design.media-viewer-retry" && $0.visibility == .shown }
            if output.sidecar.render.state == "failed" {
                #expect(words.contains(MediaOpenFailure.unavailable(.network(.serverUnavailable(status: 503))).explanation), "\(output.sidecar.render)")
                #expect(showsRetry)
            }
            if output.sidecar.render.state == "failed" {
                let fitted = try #require(outputs.first {
                    $0.sidecar.render.state == "fitted" && $0.sidecar.render.appearance == output.sidecar.render.appearance
                })
                let scale = output.pixels.scale
                let backdrop = try #require(output.pixels.colour(x: 49 * scale, y: 310 * scale))
                let fittedBackdrop = try #require(fitted.pixels.colour(x: 49 * scale, y: 310 * scale))
                #expect(abs(backdrop.red - fittedBackdrop.red) < 0.005)
                #expect(abs(backdrop.green - fittedBackdrop.green) < 0.005)
                #expect(abs(backdrop.blue - fittedBackdrop.blue) < 0.005)
            }
            if output.sidecar.render.state == "failed-bright-permanent" {
                let visibleWords = views.filter { $0.visibility == .shown }.flatMap(\.textRuns).map(\.text).joined(separator: " ")
                #expect(visibleWords.contains("original size."))
                #expect(!showsRetry)
                #expect(output.sidecar.render.size == .small)
            }
            if output.sidecar.render.state.hasPrefix("video") {
                #expect(words.contains("sample-video.mp4"))
                let shownPlayer = views.contains { $0.identifier == "fabric.design.media-viewer-player" && $0.visibility == .shown }
                #expect(shownPlayer == (output.sidecar.render.state == "video"))
                if output.sidecar.render.state == "video-failed" {
                    #expect(words.contains(L10n.mediaViewerFailedVideo()))
                }
            }
            if output.sidecar.render.state == "fitted" {
                #expect(words.contains("header-capsules.png"), "\(output.sidecar.render)")
            }
        }
    }

    /// The permanent explanation wraps at the narrow window's 420 pt measure.
    private static let permanentReason = "This picture is too large to show here. Save it to open it in another app, where you can see it at its original size."

    /// Renders the window in each appearance of set A as `c71`'s `state`.
    static func render(_ state: String, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in SnapshotAppearance.allCases {
            try await ShellRenders.appear(appearance, in: scene)
            outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "c71", state: state, appearance: appearance)), into: folder))
        }
        return outputs
    }

    /// The event of a media row.
    static func event(of row: TimelineItem) -> EventId? {
        if case .media(let media) = row.content {
            return media.header.event
        }
        return nil
    }

    /// `item` as a video, for the video render: the corpus holds no video.
    static func video(of item: MediaViewerItem) -> MediaViewerItem? {
        let image = item.media
        var media = image.media
        media.filename = "sample-video.mp4"
        return MediaViewerItem(
            MediaItem(
                header: image.header, kind: .video, media: media, body: image.body, caption: image.caption, reply: image.reply,
                mentionsOfYou: image.mentionsOfYou))
    }
}

/// A render's source: the row's picture and originals the render answers, with playback paused.
@MainActor
final class RenderViewerSource: MediaViewerSource {
    /// The row's picture.
    let preview: CGImage?
    /// The waiting request: parked as a server holds an exchange (`DesignWire.parkedExchange`), so the scene rests while
    /// it waits, as it does for a held download.
    private var waiting: (progress: @MainActor (MediaViewerProgress) -> Void, answer: TrackedResumer<Result<OpenedFile, MediaOpenFailure>, Never>)?
    /// The real player's readiness event, observed separately from the scene's injected clock.
    private let playerEvents = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// Whether the original request can be answered.
    var isWaiting: Bool { waiting != nil }

    /// A source drawing `preview`.
    init(preview: CGImage?) {
        self.preview = preview
    }

    /// The row's picture.
    func preview(of item: MediaViewerItem) -> CGImage? {
        preview
    }

    /// Waits for the render's answer.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure> {
        await ExternalWait.wait(on: DesignWire.parkedExchange) { (resumer: TrackedResumer<Result<OpenedFile, MediaOpenFailure>, Never>) in
            _ = waiting?.answer.resume(returning: .failure(.interrupted))
            waiting = (progress, resumer)
        }
    }

    /// Tells the waiting request how far it came.
    func progress(_ value: MediaViewerProgress) {
        waiting?.progress(value)
    }

    /// Answers the waiting request.
    func answer(_ result: Result<OpenedFile, MediaOpenFailure>) {
        _ = waiting?.answer.resume(returning: result)
        waiting = nil
    }

    /// Uses the native player and reports its result after the viewer handled the readiness callback.
    func player(for url: URL) -> any MediaViewerPlayer {
        ObservedPlayer(url: url, readiness: playerEvents.continuation)
    }

    /// Waits for AVFoundation rather than advancing the scene's manual clock.
    func videoReadiness() async -> Bool? {
        var events = playerEvents.stream.makeAsyncIterator()
        return await events.next()
    }

    /// Nothing is done.
    func perform(_ action: MediaViewerAction, on item: MediaViewerItem, from control: NSView) {}

    /// Save…, Copy and Show in Conversation, as the window offers them now.
    func offers(_ action: MediaViewerAction) -> Bool {
        action != .share && action != .openInApp
    }

    /// No call.
    var callConnected: Bool {
        false
    }

    /// No speakers in a render.
    var speakersAllowed: Bool {
        false
    }
}

/// Reports the native player's readiness to the render while preserving its real loading and failure paths.
@MainActor
private final class ObservedPlayer: MediaViewerPlayer {
    /// AVFoundation reads the actual fixture.
    private let system: SystemVideoPlayer
    /// The render's one readiness event.
    private let readiness: AsyncStream<Bool>.Continuation

    /// A real player, with one observer for the render.
    init(url: URL, readiness: AsyncStream<Bool>.Continuation) {
        system = SystemVideoPlayer(url: url)
        self.readiness = readiness
    }

    /// Native controls display AVFoundation's player.
    var avPlayer: AVPlayer? { system.avPlayer }
    /// Reports whether the native asset plays.
    var isPlaying: Bool { system.isPlaying }
    /// Reports whether its volume is up.
    var soundOn: Bool { system.soundOn }

    /// Delivers the real result to the production viewer, then wakes the render.
    func watchReadiness(_ answer: @escaping @MainActor @Sendable (Bool) -> Void) {
        system.watchReadiness { [readiness] ready in
            answer(ready)
            readiness.yield(ready)
            readiness.finish()
        }
    }

    /// Discards the native observer when closing or paging away.
    func stopWatchingReadiness() { system.stopWatchingReadiness() }
    /// Forwards Play.
    func play() { system.play() }
    /// Forwards Pause.
    func pause() { system.pause() }
}

extension MediaViewerPhase {
    /// Whether the original failed.
    var isFailure: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}
