import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricMedia
import FabricProtocol
import FabricRuntime
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import QuickLookUI
import Testing

@testable import FabricPresentation

/// The document series changes its title and handed file together through loading, refusal and retry.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct QuickLookSeriesRenders {
    /// Stepping through two different files never exposes a file under the other one's title.
    @Test func previewAndTitleStayTogetherWhenTheNextDocumentFails() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "quick-look-series")
        let files = try TestScratch.newFolder(named: "quick-look-series-files")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.files)]) { scene, corpus in
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: corpus.session)
            let shell = try #require(scene.composition.window)
            try await scene.settle("the timeline fixture is present") {
                shell.timeline.displayed.filter { if case .media = $0.content { true } else { false } }.count >= 2
            }
            let corpusFiles = shell.timeline.displayed.compactMap { item -> MediaItem? in
                if case .media(let media) = item.content { return media }
                return nil
            }
            let oldItem = try #require(corpusFiles.first)
            let nextItem = try #require(corpusFiles.dropFirst().first)
            let initialEntry = Self.entry("Initial.txt", from: oldItem)
            let nextEntry = Self.entry("Replacement.txt", from: nextItem)
            let entries = [initialEntry, nextEntry]
            let first = try Self.file(initialEntry, in: files, text: "Initial document.")
            let next = try Self.file(nextEntry, in: files, text: "Replacement document.")
            let series = try #require(QuickLookSeries(entries: entries, index: 0))
            let source = Documents()
            let controller = try #require(QuickLookSeriesWindowController(
                series: series, clock: TimeSourceInstantClock(scene.time.timeSource),
                open: source.open, onFailure: source.failed, onClose: { _ in }))
            let window = try #require(controller.window)
            defer {
                window.close()
                source.answer(.failure(.interrupted))
            }
            let contentSize = controller.pane.frame.size
            try await scene.settle("initial document requested") { source.isWaiting }
            source.answer(.success(first))
            try await scene.settle("initial document delivered") { controller.pane.phase == .ready }
            let initial = try await Self.capture("document-ready", controller: controller, in: scene, into: folder)
            await scene.operate("scene.quickLookNext") { controller.step(.next) }
            await scene.advance(by: .milliseconds(150))
            try await scene.settle("next document waits with progress") { controller.pane.phase == .loading(showProgress: true) }
            let loading = try await Self.capture("document-loading", controller: controller, in: scene, into: folder)
            source.answer(.failure(.unavailable(.network(.serverUnavailable(status: 503)))))
            try await scene.settle("next document failed") { controller.pane.phase == .unavailable }
            let failed = try await Self.capture("document-unavailable", controller: controller, in: scene, into: folder)
            let retry = try #require(source.retry)
            await scene.operate("scene.retryQuickLook") { retry() }
            try await scene.settle("next document retried") { source.isWaiting }
            source.answer(.success(next))
            try await scene.settle("next document delivered") { controller.pane.phase == .ready }
            let final = try await Self.capture("document-retried", controller: controller, in: scene, into: folder)
            await scene.operate("scene.removeOtherDocument") { controller.remove([initialEntry.id]) }
            let remaining = controller.series.entries.map(\.shownName)
            let keptNativeItem = controller.preview.previewItem?.previewItemURL ?? nil
            return (contentSize, initial, loading, failed, final, source.requests, remaining, keptNativeItem)
        }

        // Assert
        let (size, first, loading, failed, last, requests, remaining, keptNativeItem) = run.value
        #expect(size == CGSize(width: 720, height: 540))
        #expect(first.windowTitle == "Initial.txt")
        #expect(first.itemTitle == first.windowTitle)
        #expect(first.itemURL?.lastPathComponent == first.windowTitle)
        #expect(loading.windowTitle == "Replacement.txt")
        #expect(loading.itemURL == nil)
        #expect(failed.windowTitle == loading.windowTitle)
        #expect(failed.itemURL == nil)
        #expect(last.windowTitle == loading.windowTitle)
        #expect(last.itemTitle == last.windowTitle)
        #expect(last.itemURL?.lastPathComponent == last.windowTitle)
        #expect(requests == ["Initial.txt", "Replacement.txt", "Replacement.txt"])
        #expect(remaining == ["Replacement.txt"])
        #expect(keptNativeItem == last.itemURL)
    }

    /// A document sharing the fixture sender, with its own name and file kind.
    private static func entry(_ name: String, from example: MediaItem) -> GalleryEntry {
        GalleryEntry(MediaItem(
            header: example.header, kind: .file, media: MediaMessage(filename: name), body: UserText(name),
            caption: nil, reply: .none, mentionsOfYou: example.mentionsOfYou))
    }

    /// A local plain-text fixture with the displayed name.
    private static func file(_ entry: GalleryEntry, in directory: URL, text: String) throws -> OpenedFile {
        let url = directory.appending(path: entry.shownName)
        try Data(text.utf8).write(to: url)
        return OpenedFile(kind: .file, title: entry.shownName, plaintext: .cacheFile(url))
    }

    /// The names bound to a captured frame and its native preview item.
    private struct Capture {
        /// The title bar's name.
        let windowTitle: String
        /// The native renderer's name.
        let itemTitle: String?
        /// The data passed to the native renderer.
        let itemURL: URL?
    }

    /// Captures the native window in both appearances before reading the document assignment.
    private static func capture(
        _ state: String, controller: QuickLookSeriesWindowController, in scene: DesignScene, into folder: RenderRunFolder
    ) async throws -> Capture {
        let window = try #require(controller.window)
        let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "s26", state: state, appearance: appearance, size: size)
            _ = try await scene.render(RenderRequest(key: key), of: window, into: folder)
        }
        let item = controller.preview.previewItem
        return Capture(windowTitle: window.title, itemTitle: item?.previewItemTitle ?? nil, itemURL: item?.previewItemURL ?? nil)
    }

    /// External file deliveries held independently of the preview window's tasks.
    private final class Documents {
        /// The waiting download.
        private var waiting: TrackedResumer<Result<OpenedFile, MediaOpenFailure>, Never>?
        /// The alert's retry action.
        private(set) var retry: (() -> Void)?
        /// The display names requested.
        private(set) var requests: [String] = []
        /// Whether the newest requested file can be delivered.
        var isWaiting: Bool { waiting != nil }

        /// Park a request until the render delivers or fails it.
        func open(_ entry: GalleryEntry) async -> Result<OpenedFile, MediaOpenFailure> {
            requests.append(entry.shownName)
            return await ExternalWait.wait(on: DesignWire.parkedExchange) { (resume: TrackedResumer<Result<OpenedFile, MediaOpenFailure>, Never>) in
                waiting = resume
            }
        }

        /// Records the retry route while Quick Look shows its unavailable state.
        func failed(_ failure: MediaOpenFailure, retry: @escaping () -> Void) {
            self.retry = failure.mayHelpToRetry ? retry : nil
        }

        /// Resolves the current fetch.
        func answer(_ result: Result<OpenedFile, MediaOpenFailure>) {
            let reply = waiting
            waiting = nil
            _ = reply?.resume(returning: result)
        }
    }
}
