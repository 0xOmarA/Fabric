import AppKit
import FabricComponents
import AVKit
import CoreImage
import FabricCore
import FabricMedia
import FabricProtocol
import FabricStrings
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricUI
import FabricAPI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import FabricPresentation

/// Fabric's own media viewer inside a window (DESIGN.md C71), over a source the test scripts: it opens at once with the
/// row's picture and sharpens when the original arrives, says why when the original cannot be had and asks again on Try
/// Again, pages through the pictures, zooms within its limits, plays a video with its sound but never over a call, and
/// closes back onto the view that had the keyboard.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InWindowMediaViewerTests {
    @Test func onlyReadyImageTargetsAcceptTheClickRaisingTheWindow() throws {
        let tile = MediaBoxView(frame: CGRect(x: 0, y: 0, width: 128, height: 128))
        let size = DisplayBox(width: 128, height: 128, pictureWidth: 128, pictureHeight: 128)
        let image = try #require(Self.image(side: 128))

        tile.show(box: size, shown: .picture(image), name: "Proof")

        #expect(!tile.acceptsFirstMouse(for: nil))
        tile.onOpen = {}
        #expect(tile.acceptsFirstMouse(for: nil))
        tile.setVideo(true, info: nil)
        #expect(!tile.acceptsFirstMouse(for: nil))
        tile.setVideo(false, info: nil)
        tile.show(box: size, shown: .placeholder, name: "Loading")
        #expect(!tile.acceptsFirstMouse(for: nil))
    }

    // MARK: Opening and the original

    /// The viewer opens at once with the picture the row draws, loading, before any original arrives; when the original
    /// arrives it replaces the preview and the bar goes.
    @Test func opensWithThePreviewBeforeTheOriginal() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        let opened = (viewer.view.showsPicture, viewer.view.showsOriginal, viewer.view.phase, viewer.view.progressBar.isHidden)
        source.progress(.downloading(0.5))
        let half = viewer.view.progressBar.progress
        source.answer(.success(try Self.file(png: 400)))
        await arrivals.wait(atLeast: 1)
        let arrived = (viewer.view.phase, viewer.view.progressBar.isHidden)
        viewer.close()

        #expect(opened.0 && !opened.1)
        #expect(opened.2 == .loading(.waiting) && !opened.3)
        #expect(half == 0.5)
        #expect(arrived.0 == .shown && arrived.1)
    }

    /// With no picture drawn yet the viewer shows the spinning indicator, not an empty bar.
    @Test func withoutAPreviewTheIndicatorSpins() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let shown = (viewer.view.showsPicture, viewer.view.spinner.isHidden, viewer.view.progressBar.isHidden)
        viewer.close()

        #expect(shown == (false, false, true))
    }

    /// An original the server says is gone (404 `M_NOT_FOUND`) says so and offers no Try Again, which could never succeed;
    /// it is not told as a connection problem (N28L-7).
    /// Mistake: a gone file read as a network failure, with the connection sentence and a Try Again.
    @Test func aGoneOriginalSaysItIsGoneWithoutTryAgain() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let failure = MediaOpenFailure.unavailable(.network(.rejected(.notFound, status: 404)))

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.failure(failure))
        await arrivals.wait(atLeast: 1)
        let shown = (viewer.view.phase, viewer.view.failureReason.stringValue, viewer.view.retry.isHidden)
        viewer.close()

        #expect(shown.0 == .failed(reason: failure.explanation, canRetry: false))
        #expect(shown.1 == failure.explanation && shown.1 != L10n.mediaOpenNetwork())
        #expect(shown.2)
    }

    /// An original that cannot be had says why in plain words with Try Again, which asks again and shows the original once
    /// it comes; Save…, Copy and Share wait for the original.
    @Test func aFailedOriginalSaysWhyAndTriesAgain() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let failure = MediaOpenFailure.unavailable(.network(.serverUnavailable(status: 503)))

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        let savableWhileLoading = viewer.view.saveButton.isEnabled
        source.answer(.failure(failure))
        await arrivals.wait(atLeast: 1)
        let failed = (viewer.view.phase, viewer.view.failureReason.stringValue, viewer.view.retry.isHidden, viewer.view.failureTitle.stringValue)
        viewer.view.retryButton.performClick(nil)
        await source.asked.wait(atLeast: 2)
        source.answer(.success(try Self.file(png: 400)))
        await arrivals.wait(atLeast: 2)
        let savableAfter = viewer.view.saveButton.isEnabled
        viewer.close()

        #expect(!savableWhileLoading)
        #expect(failed.0 == .failed(reason: failure.explanation, canRetry: true))
        #expect(failed.1 == failure.explanation && !failed.2)
        #expect(failed.3 == L10n.mediaViewerFailedPicture())
        #expect(source.asked.count == 2)
        #expect(savableAfter)
    }

    /// A failure asking again cannot help (a damaged file) has no Try Again.
    @Test func aDamagedOriginalHasNoTryAgain() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.failure(.unavailable(.hashMismatch)))
        await arrivals.wait(atLeast: 1)
        let retryHidden = viewer.view.retry.isHidden
        viewer.close()

        #expect(retryHidden)
    }

    /// An original whose header states 20,000 × 10,001 pixels (24 KB on disk, past the 200 MP decode cap) is not
    /// decoded: the viewer says the picture is too large to show, with no Try Again, and shows no original (hostile-input
    /// audit B5).
    @Test func anOriginalPastTheDecodeCapIsNotShownAndSaysSo() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let url = try TestScratch.newFolder(named: "bomb").appending(path: "original.png")
        try Self.pngBomb(width: 20_000, height: 10_001).write(to: url)

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.success(OpenedFile(kind: .image, title: "original.png", plaintext: .cacheFile(url))))
        await arrivals.wait(atLeast: 1)
        let refused = (viewer.view.phase, viewer.view.showsOriginal)
        let controls = (viewer.view.saveButton.isEnabled, viewer.view.copyButton.isEnabled, viewer.view.saveButton.toolTip)
        let menuSave = viewer.moreMenu().items.first { $0.title == L10n.mediaViewerSave() }?.isEnabled
        viewer.view.saveButton.performClick(nil)
        viewer.close()

        #expect(refused.0 == .failed(reason: L10n.mediaViewerTooLarge(), canRetry: false))
        #expect(!refused.1)
        #expect(controls.0 && !controls.1)
        #expect(controls.2 == L10n.mediaViewerSave())
        #expect(menuSave == true)
        #expect(source.actions == [.save])
    }

    // MARK: Paging

    /// The arrows show only toward a picture that exists; → and ← move between pictures and ask for each original, and an
    /// original that arrives for a picture no longer shown is let go.
    @Test func arrowsPageAndALateOriginalIsLetGo() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image, .image], index: 0), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        let atFirst = (viewer.view.previousButton.isHidden, viewer.view.nextButton.isHidden)

        #expect(viewer.key(try Self.key(NSRightArrowFunctionKey)))
        await source.asked.wait(atLeast: 2)
        let late = try Self.temporaryFile(try Self.png(side: 40), kind: .image)
        source.answer(.success(late.file), at: 0)
        await arrivals.wait(atLeast: 1)
        let lateKept = FileManager.default.fileExists(atPath: late.url.path(percentEncoded: false))
        let lateShown = (viewer.view.showsOriginal, viewer.view.phase)
        viewer.perform(.next)
        let atLast = (viewer.view.previousButton.isHidden, viewer.view.nextButton.isHidden, viewer.sequence.index)
        viewer.perform(.next)
        let stillLast = viewer.sequence.index
        viewer.close()

        #expect(atFirst == (true, false))
        #expect(!lateShown.0 && lateShown.1 == .loading(.waiting) && !lateKept)
        #expect(atLast == (false, true, 2))
        #expect(stillLast == 2)
    }

    // MARK: Zoom

    @Test func reversingAPageKeepsTheOriginalAndTheInspectedDetail() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 32))
        source.reducesMotion = true
        let sequence = try Self.sequence([.image, .image], size: CGSize(width: 2400, height: 1600))
        let viewer = try #require(MediaViewer.show(sequence, in: stage.window, source: source))
        defer { viewer.close() }
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.success(try Self.file(png: 280)))
        await arrivals.wait(atLeast: 1)
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let picture = viewer.view.picture
        let pixels = try #require(picture.pixels)
        viewer.perform(.rotate)
        picture.setScale(2)
        picture.pan(by: CGVector(dx: 160, dy: -120))
        let detail = picture.imageView.visibleRect
        viewer.perform(.next)
        await source.asked.wait(atLeast: 2)
        #expect(picture.quarterTurns == 0 && picture.zoom?.isFitted == true)
        viewer.perform(.previous)
        #expect(viewer.view.showsOriginal && viewer.view.progressBar.isHidden)
        #expect(picture.pixels === pixels && picture.zoom?.scale == 2 && picture.quarterTurns == 1)
        #expect(abs(picture.imageView.visibleRect.midX - detail.midX) < 1)
        #expect(abs(picture.imageView.visibleRect.midY - detail.midY) < 1)
        let late = try Self.temporaryFile(try Self.png(side: 42), kind: .image)
        source.answer(.success(late.file))
        await arrivals.wait(atLeast: 3)
        #expect(picture.pixels === pixels)
        #expect(!FileManager.default.fileExists(atPath: late.url.path(percentEncoded: false)))
    }

    /// ⌘+ and ⌘− zoom in steps and stop at the limits, where their buttons disable; ⌘0 is actual size.
    @Test func zoomKeysStayWithinTheLimits() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.reducesMotion = true
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image], size: CGSize(width: 4000, height: 3000)), in: stage.window, source: source))
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let fitted = try #require(viewer.view.picture.zoom?.scale)

        for _ in 0..<30 {
            _ = viewer.key(try Self.key("=", command: true))
        }
        let top = (viewer.view.picture.zoom?.scale, viewer.view.zoomInButton.isEnabled, viewer.view.picture.magnification)
        _ = viewer.key(try Self.key("0", command: true))
        let actual = viewer.view.picture.zoom?.scale
        for _ in 0..<30 {
            _ = viewer.key(try Self.key("-", command: true))
        }
        let bottom = (viewer.view.picture.zoom?.scale, viewer.view.zoomOutButton.isEnabled)
        viewer.close()

        #expect(fitted < 1)
        #expect(top.0 == 8 && !top.1 && abs(top.2 - 8) < 0.001)
        #expect(actual == 1)
        #expect(bottom.0 == fitted && !bottom.1)
    }

    @Test func aQuarterTurnKeepsZoomAndFocusAndBelongsOnlyToThePictureOnScreen() throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.reducesMotion = true
        let size = CGSize(width: 2400, height: 1600)
        let sequence = try Self.sequence([.image, .image], size: size)
        let viewer = try #require(MediaViewer.show(sequence, in: stage.window, source: source))
        defer { viewer.close() }
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let picture = viewer.view.picture
        let image = picture.imageView
        let original = image.image
        let before = picture.zoom

        viewer.view.rotateButton.performClick(nil)

        #expect(!viewer.view.rotateButton.isHidden)
        #expect(viewer.view.rotateButton.slackTooltip?.keys == ["R"])
        #expect(viewer.view.zoomInButton.slackTooltip?.keys == ["⌘", "+"])
        #expect(viewer.view.fitButton.slackTooltip?.keys == ["⌘", "0"])
        #expect(viewer.view.rotateButton.frame.maxX <= viewer.view.zoomGroup.frame.minX)
        #expect(picture.quarterTurns == 1 && picture.zoom?.isFitted == true)
        #expect(picture.documentView?.layer?.animation(forKey: "viewer.turn") == nil)
        #expect(picture.zoom?.picture == CGSize(width: size.height, height: size.width))
        #expect(image.image === original)
        for _ in 0..<3 { _ = viewer.key(try Self.key("r")) }
        #expect(picture.quarterTurns == 0 && picture.zoom == before)
        picture.setScale(2)
        #expect(viewer.view.fitButton.slackTooltip?.title == MediaStrings.viewerZoomToFit)
        #expect(viewer.view.fitButton.slackTooltip?.keys == [])
        picture.pan(by: CGVector(dx: 180, dy: 96))
        let focus = CGPoint(x: image.visibleRect.midX, y: image.visibleRect.midY)
        viewer.perform(.rotate)
        #expect(picture.zoom?.scale == 2)
        #expect(abs(image.visibleRect.midX - focus.x) < 1 && abs(image.visibleRect.midY - focus.y) < 1)
        picture.show(original, size: size, keepingScale: true)
        #expect(picture.quarterTurns == 1 && picture.zoom?.scale == 2)
        viewer.perform(.next)
        #expect(picture.quarterTurns == 0 && picture.zoom?.picture == size)
    }

    @Test func aSecondTurnContinuesTheFirstAndPagingEndsBothImmediately() throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.reducesMotion = false
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image]), in: stage.window, source: source))
        defer { viewer.close() }
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let picture = viewer.view.picture
        let document = try #require(picture.documentView?.layer)

        viewer.perform(.rotate)
        let first = try #require(document.animation(forKey: "viewer.turn"))
        viewer.perform(.rotate)
        let second = try #require(document.animation(forKey: "viewer.turn"))
        let angle = picture.quarterTurns
        viewer.perform(.next)

        #expect(first.duration == MotionToken.quick.seconds)
        #expect(second.duration > first.duration && second.duration < first.duration * 2)
        #expect(angle == 2)
        #expect(document.animation(forKey: "viewer.turn") == nil)
        #expect(picture.quarterTurns == 0)
    }

    @Test(arguments: [0.5, 2.0, 4.0])
    func draggingKeepsTheSamePixelUnderThePointer(at scale: Double) throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.reducesMotion = true
        let size = CGSize(width: 6000, height: 4000)
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image], size: size), in: stage.window, source: source))
        defer { viewer.close() }
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let picture = viewer.view.picture
        picture.setScale(scale)
        let image = picture.imageView
        let grabbed = CGPoint(x: image.visibleRect.midX, y: image.visibleRect.midY)
        let start = image.convert(grabbed, to: nil)
        let finish = CGPoint(x: start.x - 100, y: start.y + 40)
        let press = try #require(InactiveWindowClick.mouseDown(at: start, in: stage.window))
        let drag = try #require(NSEvent.mouseEvent(
            with: .leftMouseDragged, location: finish, modifierFlags: [], timestamp: 0,
            windowNumber: stage.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        image.mouseDown(with: press)
        image.mouseDragged(with: drag)
        let end = image.convert(grabbed, to: nil)

        #expect(abs(end.x - finish.x) < 1)
        #expect(abs(end.y - finish.y) < 1)
    }

    // MARK: Video

    /// A video plays when its original can play, with its sound on, and stops and lets its player and file go on close.
    @Test func aVideoStartsWithSoundAndStopsOnClose() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let viewer = try #require(MediaViewer.show(try Self.sequence([.video]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        let file = try Self.temporaryFile()

        source.answer(.success(file.file))
        await arrivals.wait(atLeast: 1)
        let playing = (viewer.videoPlays, viewer.videoSoundOn)
        let player = try #require(source.players.last)
        viewer.close()

        #expect(playing.0 == true && playing.1 == true)
        #expect(!player.isPlaying && player.paused)
        #expect(viewer.videoPlays == nil)
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
    }

    /// While a call is connected a video opens paused, so the call is never talked over.
    @Test func aVideoOpensPausedDuringACall() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)
        source.callConnected = true
        let viewer = try #require(MediaViewer.show(try Self.sequence([.video]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)

        source.answer(.success(try Self.temporaryFile().file))
        await arrivals.wait(atLeast: 1)
        let playing = viewer.videoPlays
        viewer.close()

        #expect(playing == false)
    }

    /// A downloaded but unreadable video keeps the loading indicator until the player reports failure.
    @Test func anUnreadableVideoKeepsItsThumbnailAndShowsTheVideoFailure() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.holdsVideoReadiness = true
        let viewer = try #require(MediaViewer.show(try Self.sequence([.video]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        let file = try Self.temporaryFile()

        source.answer(.success(file.file))
        await source.playerRequests.wait(atLeast: 1)
        let loading = (viewer.view.showsPicture, viewer.view.spinner.isHidden, viewer.view.progressBar.isHidden, viewer.videoPlays == nil)
        let player = try #require(source.players.last)
        player.resolveReadiness(false)
        await arrivals.wait(atLeast: 1)
        let failed = (viewer.view.phase, viewer.view.failureTitle.stringValue, viewer.view.retry.isHidden)
        viewer.close()

        #expect(loading == (true, false, true, true))
        #expect(failed.0 == .failed(reason: MediaOpenFailure.notAFile.explanation, canRetry: false))
        #expect(failed.1 == L10n.mediaViewerFailedVideo())
        #expect(failed.2)
        #expect(!player.isPlaying)
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
    }

    // MARK: Closing and focus

    /// Escape, ⌘W, Close and a click on the backdrop each close the viewer and give the keyboard back to the view that
    /// had it.
    @Test func everyWayOfClosingGivesTheKeyboardBack() async throws {
        let stage = try Stage()
        let ways: [(String, (MediaViewer) throws -> Void)] = [
            ("Escape", { _ = $0.key(try Self.key("\u{1B}")) }),
            ("⌘W", { _ = $0.key(try Self.key("w", command: true)) }),
            ("Close", { $0.view.closeButton.performClick(nil) }),
            ("backdrop", { viewer in
                viewer.view.mouseDown(with: try #require(Self.click(in: stage.window)))
                viewer.view.mouseUp(with: try Self.mouseUp(at: CGPoint(x: 4, y: 4), in: stage.window))
            }),
        ]
        var results: [String: (Bool, Bool, Bool)] = [:]

        for (name, close) in ways {
            stage.window.makeFirstResponder(stage.field)
            let source = ScriptedViewerSource(preview: nil)
            let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
            let tookKeyboard = stage.window.firstResponder === viewer.view
            try close(viewer)
            results[name] = (tookKeyboard, MediaViewer.showing(in: stage.window) == nil, stage.hasKeyboard)
        }

        for (name, result) in results {
            #expect(result == (true, true, true), "\(name)")
        }
    }

    /// A backdrop press completes on either backdrop region, and cancels on the picture.
    @Test func aBackdropPressWaitsAndCancelsOverThePicture() throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        viewer.view.layoutSubtreeIfNeeded()
        let picture = viewer.view.shownPictureFrame()
        let view = viewer.view
        let imagePoint = view.convert(CGPoint(x: picture.midX, y: picture.midY), to: nil)
        let clipPoint = view.convert(CGPoint(x: picture.minX - 1, y: picture.midY), to: nil)
        let down = try #require(InactiveWindowClick.mouseDown(at: clipPoint, in: stage.window))

        let clip = view.picture.contentView
        clip.mouseDown(with: down)
        let staysOnPress = viewer.isShown
        clip.mouseUp(with: try Self.mouseUp(at: imagePoint, in: stage.window))
        let staysOnCancel = viewer.isShown
        clip.mouseDown(with: down)
        clip.mouseUp(with: try Self.mouseUp(at: CGPoint(x: 4, y: 4), in: stage.window))

        #expect(staysOnPress)
        #expect(staysOnCancel)
        #expect(!viewer.isShown)
    }

    /// The open hand belongs only to the visible pannable image, while a toolbar release finds its button.
    @Test func aPanReleaseUsesTheViewAtTheReleasePoint() throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        source.reducesMotion = true
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image], size: CGSize(width: 1600, height: 1200)), in: stage.window, source: source))
        let view = viewer.view
        view.layoutSubtreeIfNeeded()

        view.picture.actualSize()
        view.layoutSubtreeIfNeeded()
        let image = view.shownPictureFrame()
        let picturePoint = view.convert(CGPoint(x: image.midX, y: image.midY), to: nil)
        let closePoint = view.closeButton.convert(CGPoint(x: view.closeButton.bounds.midX, y: view.closeButton.bounds.midY), to: nil)
        let icons = (view.panReleaseCursor(at: picturePoint), view.panReleaseCursor(at: closePoint), view.panReleaseCursor(at: CGPoint(x: 4, y: 4)))
        viewer.close()

        #expect(icons.0 == .openHand)
        #expect(icons.1 == .pointingHand)
        #expect(icons.2 == .arrow)
    }

    /// The shell's temporary key loop contains only viewer actions and leaves Space to a focused native control.
    @Test func viewerTabAndSpaceKeepTheirFocusAboveTheBackdrop() throws {
        let window = ShellWindow(size: CGSize(width: 1000, height: 700))
        window.keyboardNavigation = { true }
        let covered = NSTextField(frame: CGRect(x: 20, y: 20, width: 200, height: 24))
        window.contentView?.addSubview(covered)
        window.makeFirstResponder(covered)
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        var windowRegionMoves = 0
        let nextSection = NavigationShortcuts.nextSection
        window.shortcuts.register(nextSection, isEnabled: { true }) { windowRegionMoves += 1 }

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: window, source: source))
        let view = viewer.view
        view.update(.failed(reason: "The connection was interrupted.", canRetry: true))
        window.layoutIfNeeded()
        let stops = view.keyButtons
        let reached = stops.compactMap { KeyViewLoop.next(after: $0) }
        let tabConsumed = viewer.key(try Self.key("\t"))
        let focusAfterTab = window.firstResponder
        window.makeFirstResponder(view.retryButton)
        let viewerConsumedSpace = viewer.key(try Self.key(" "))
        viewer.close()
        let windowRegionRetained = window.shortcuts.perform(nextSection.id)

        #expect(!stops.isEmpty && reached.count == stops.count)
        #expect(Set(reached.map(ObjectIdentifier.init)) == Set(stops.map(ObjectIdentifier.init)))
        #expect(tabConsumed && focusAfterTab === stops.first)
        #expect(!viewerConsumedSpace)
        #expect(windowRegionRetained && windowRegionMoves == 1)
        #expect(window.firstResponder === covered || (window.firstResponder as? NSTextView)?.delegate === covered)
    }

    /// The click that only brings the window forward never closes the viewer: its backdrop refuses the first click.
    @Test func theBackdropRefusesTheFirstClick() throws {
        let stage = try Stage()
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: ScriptedViewerSource(preview: nil)))

        let takes = viewer.view.acceptsFirstMouse(for: Self.click(in: stage.window))
        let pictureTakes = viewer.view.picture.imageView.acceptsFirstMouse(for: Self.click(in: stage.window))
        viewer.close()

        #expect(!takes && !pictureTakes)
    }

    /// VoiceOver reads the viewer as a group named by the file, and the picture by its name, its zoom and its place.
    @Test func voiceOverReadsAGroupNamedByTheFile() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image], index: 1), in: stage.window, source: source))
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let group = (viewer.view.accessibilityRole(), viewer.view.accessibilityLabel())
        let picture = viewer.view.picture.imageView.accessibilityLabel() ?? ""
        viewer.close()

        #expect(group.0 == .group)
        #expect(group.1 == L10n.mediaViewerLabel(name: "picture-1.png"))
        #expect(picture.hasPrefix("picture-1.png") && picture.contains(L10n.mediaViewerPosition(position: 2, count: 2)))
    }

    // MARK: Animated pictures

    /// With autoplay off the same button stops a manual run or returns to Play after one cycle.
    @Test func manualAnimationKeepsItsStopButtonUntilItEnds() async throws {
        let stage = try Stage()
        let time = ManualTimeSource()
        let source = ScriptedViewerSource(preview: nil)
        source.animationOptions = .fixed(DisplayOptions(autoplay: .off))
        source.animationTime = time.timeSource
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.success(try Self.gif()))
        await arrivals.wait(atLeast: 1)
        stage.window.contentView?.layoutSubtreeIfNeeded()
        let button = viewer.view.playButton
        let originalFrame = button.frame
        let originalZoom = viewer.view.picture.zoom
        let before = button.toolTip

        button.performClick(nil)
        let playing = button.toolTip
        let isPlaying = viewer.view.picture.imageView.animates && !button.isHidden
        button.performClick(nil)
        let stopped = !viewer.view.picture.imageView.animates && button.toolTip == L10n.mediaViewerPlay()
        button.performClick(nil)
        await time.advance(by: .milliseconds(200))
        await viewer.settled()
        let completed = !viewer.view.picture.imageView.animates && button.toolTip == L10n.mediaViewerPlay()
        let stayedPut = viewer.isShown && button.frame == originalFrame && viewer.view.picture.zoom == originalZoom
        viewer.close()

        #expect(before == L10n.mediaViewerPlay())
        #expect(playing == L10n.mediaTileStopAnimation() && isPlaying)
        #expect(stopped && completed && stayedPut)
    }

    // MARK: Pictures no row draws

    /// A picture no row draws (one the viewer paged to) asks the window for a viewer-size picture and shows it while its
    /// original comes; the viewer tells the window what it shows, so the row that draws it keeps its picture, and that it
    /// closed; a late picture of a page the viewer left is not shown; a picture with a drawn preview asks for none.
    @Test func aPictureNoRowDrawsShowsAViewerSizePictureWhileItsOriginalComes() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)
        let drawn = ScriptedViewerSource(preview: Self.image(side: 40))
        let sequence = try Self.sequence([.image, .image])
        let late = try #require(Self.image(side: 30))

        let viewer = try #require(MediaViewer.show(sequence, in: stage.window, source: source))
        let beforeLate = viewer.view.showsPicture
        source.viewerPictureAsks.first?.deliver(late)
        let afterLate = (viewer.view.showsPicture, viewer.view.showsOriginal, viewer.view.phase)
        viewer.perform(.next)
        source.viewerPictureAsks.first?.deliver(late)
        let staleShown = viewer.view.showsPicture
        viewer.close()
        let withPreview = try #require(MediaViewer.show(sequence, in: stage.window, source: drawn))
        withPreview.close()

        let events = sequence.items.map(\.id)
        #expect(!beforeLate)
        #expect(afterLate.0 && !afterLate.1 && afterLate.2 == .loading(.waiting), "\(afterLate)")
        #expect(source.viewerPictureAsks.map(\.event) == events)
        #expect(!staleShown, "a late picture of the page left is not shown")
        #expect(source.shown == events.map(Optional.some) + [nil])
        #expect(drawn.viewerPictureAsks.isEmpty)
        #expect(drawn.shown == [events[0], nil])
    }

    // MARK: VoiceOver

    /// Opening moves VoiceOver to the picture; VoiceOver reaches zoom and paging through the picture's custom actions,
    /// each offered only while it can act, and hears the place: "2 of 3" on opening, the file name and the place on a new page; nothing is announced while
    /// VoiceOver does not run (C71, DESIGN.md 3.32.6).
    @Test func thePictureOffersZoomAndPagingToVoiceOverAndAnnouncesItsPlace() async throws {
        let stage = try Stage()
        let poster = RecordingPoster()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let sequence = try Self.sequence([.image, .image, .image], index: 1, size: CGSize(width: 4000, height: 3000))

        let viewer = try #require(MediaViewer.show(sequence, in: stage.window, source: source, poster: poster, screenReader: RunningScreenReader()))
        viewer.view.layoutSubtreeIfNeeded()
        let movedTo = poster.screenReaderMoves.map { $0 as? NSView }
        let fitted = Self.actionNames(of: viewer)
        try await Self.perform(L10n.mediaViewerZoomIn(), on: viewer)
        let zoomed = Self.actionNames(of: viewer)
        try await Self.perform(L10n.mediaViewerNext(), on: viewer)
        viewer.view.layoutSubtreeIfNeeded()
        let last = Self.actionNames(of: viewer)
        let announced = poster.announcements
        viewer.close()
        let quiet = RecordingPoster()
        let unheard = try #require(MediaViewer.show(sequence, in: stage.window, source: source, poster: quiet, screenReader: QuietScreenReader()))
        unheard.perform(.next)
        unheard.close()

        #expect(fitted == [L10n.mediaViewerZoomIn(), L10n.mediaViewerActualSize(), L10n.mediaViewerRotate(),
                           L10n.mediaViewerPrevious(), L10n.mediaViewerNext()])
        #expect(zoomed == [L10n.mediaViewerZoomIn(), L10n.mediaViewerZoomOut(), L10n.mediaViewerActualSize(), L10n.mediaViewerZoomToFit(),
                           L10n.mediaViewerRotate(), L10n.mediaViewerPrevious(), L10n.mediaViewerNext()])
        #expect(last == [L10n.mediaViewerZoomIn(), L10n.mediaViewerActualSize(), L10n.mediaViewerRotate(), L10n.mediaViewerPrevious()],
            "the newest picture has no Next")
        #expect(announced == [L10n.mediaViewerPosition(position: 2, count: 3), "picture-2.png, " + L10n.mediaViewerPosition(position: 3, count: 3)])
        #expect(quiet.announcements.isEmpty, "nothing is announced while VoiceOver does not run")
        #expect(movedTo.count == 1 && movedTo.first.flatMap { $0 } === viewer.view.picture.imageView, "opening moves VoiceOver to the picture")
    }

    /// The names of the shown picture's custom actions.
    static func actionNames(of viewer: MediaViewer) -> [String] {
        (viewer.view.picture.imageView.cell?.accessibilityCustomActions() ?? []).map(\.name)
    }

    /// Performs the picture's custom action `name` as VoiceOver does, and lets it act after the call is answered.
    static func perform(_ name: String, on viewer: MediaViewer) async throws {
        let action = try #require((viewer.view.picture.imageView.cell?.accessibilityCustomActions() ?? []).first { $0.name == name }, "no \(name)")
        #expect(action.handler?() == true)
        await Task.yield()
    }

    /// A More action cannot target a neighbour reached when the original was deleted.
    @Test func anOpenMoreMenuKeepsItsOriginalItem() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image]), in: stage.window, source: source))
        let arrivals = Self.arrivals(of: viewer)
        await source.asked.wait(atLeast: 1)
        source.answer(.success(try Self.file(png: 40)))
        await arrivals.wait(atLeast: 1)
        let original = viewer.sequence.current.id
        let menu = viewer.moreMenu()
        let save = try #require(menu.items.first { $0.title == L10n.mediaViewerSave() && $0.isEnabled })
        let selector = try #require(save.action)
        let target = try #require(save.target)

        NSApp.sendAction(selector, to: target, from: save)
        viewer.remove(original)
        await source.asked.wait(atLeast: 2)
        source.answer(.success(try Self.file(png: 40)))
        await arrivals.wait(atLeast: 2)
        NSApp.sendAction(selector, to: target, from: save)
        let neighbour = viewer.sequence.current.id
        let actions = source.actions
        viewer.close()

        #expect(neighbour != original)
        #expect(actions == [.save])
    }

    /// Removing a neighbour updates the arrow and count without opening the current file again.
    @Test func removingANeighbourUpdatesThePageControls() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let sequence = try Self.sequence([.image, .image], index: 1)
        let viewer = try #require(MediaViewer.show(sequence, in: stage.window, source: source))
        let other = try #require(sequence.items.first)
        await source.asked.wait(atLeast: 1)

        viewer.remove(other.id)
        let hidden = viewer.view.previousButton.isHidden
        let count = viewer.sequence.items.count
        let shown = viewer.sequence.current.id
        source.answer(.failure(.interrupted))
        viewer.close()

        #expect(hidden)
        #expect(count == 1)
        #expect(shown == sequence.current.id)
    }

    // MARK: Motion

    /// Opening reveals the viewer alone, a page crossfades within it, the original replaces the preview
    /// in a crossfade of the picture, and closing reveals the shell alone, each through the viewer's fader; under
    /// Reduce Motion nothing fades (C71, the lead, 2026-11-17). The fades are recorded, not read back from Core
    /// Animation, which finishes an animation of a window that never shows at the next commit.
    @Test func theViewerFadesUnlessReduceMotion() async throws {
        let stage = try Stage()
        let content = try #require(stage.window.contentView)
        var seen: [Bool: [String]] = [:]

        for reduced in [false, true] {
            let source = ScriptedViewerSource(preview: InWindowMediaViewerTests.image(side: 40))
            source.reducesMotion = reduced
            let fader = RecordingFader()
            let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image]), in: stage.window, source: source, fader: fader))
            let names: [ObjectIdentifier: String] = [
                ObjectIdentifier(content): "content", ObjectIdentifier(viewer.view): "viewer", ObjectIdentifier(viewer.view.picture.imageView): "picture",
            ]
            let arrivals = Self.arrivals(of: viewer)
            await source.asked.wait(atLeast: 1)
            source.answer(.success(try Self.file(png: 40)))
            await arrivals.wait(atLeast: 1)
            viewer.perform(.next)
            viewer.perform(.next)
            viewer.close()
            seen[reduced] = fader.faded.map { names[$0] ?? "another view" }
        }

        #expect(seen[false] == ["viewer", "picture", "viewer"], "open, the original, the page, and no fade on the close: \(String(describing: seen[false]))")
        #expect(seen[true] == [], "under Reduce Motion: \(String(describing: seen[true]))")
    }

    /// Closing puts the conversation back in one frame: no fade of the window's content, so no pale wash over it
    /// (DECISIONS.md, Motion), and nothing of the viewer is left behind.
    @Test func closingTheViewerFadesNothing() throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: Self.image(side: 40))
        let fader = RecordingFader()
        let viewer = try #require(MediaViewer.show(try Self.sequence([.image]), in: stage.window, source: source, fader: fader))
        let openingFades = fader.faded

        viewer.close()

        #expect(fader.faded == openingFades)
        #expect(!viewer.isShown)
        #expect(stage.window.contentView.map { !viewer.view.isDescendant(of: $0) } == true)
        #expect(MediaViewer.showing(in: stage.window) == nil)
    }

    /// The viewer's fade is a `quick` crossfade of the view's layer, keyed so a later fade replaces it.
    @Test func theFadeIsAQuickCrossfadeOfTheLayer() {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let layer = FadeRecordingLayer()
        view.layer = layer
        view.wantsLayer = true
        let bare = NSView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))

        LayerFading().fade(view)
        LayerFading().fade(bare)
        let fade = layer.transition

        #expect(layer.animationKey == MediaViewer.fadeKey)
        #expect(fade?.type == .fade)
        #expect(fade?.subtype == nil)
        #expect(fade?.duration == MotionToken.quick.seconds)
        #expect(bare.layer == nil, "a view without a layer gets none")
    }

    // MARK: Reduce Transparency

    /// With Reduce Transparency every glass control of the viewer is an opaque `floatingPillOpaque` shape (its dark
    /// value) with a 1 pt `hairline` edge, at the frame its glass had; with it off, each is glass again and nothing is
    /// filled. Every glass button and glass capsule under the viewer is read, so a control added later is held too.
    @Test func reduceTransparencyMakesEveryGlassControlOpaque() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)
        var forms: [Bool: [GlassForm]] = [:]
        var frames: [Bool: [CGRect]] = [:]
        var retryFills: [CGColor] = []

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image, .image], index: 1), in: stage.window, source: source))
        for reduced in [true, false] {
            source.reducesTransparency = reduced
            viewer.perform(reduced ? .next : .previous)
            viewer.view.layoutSubtreeIfNeeded()
            forms[reduced] = Self.glassForms(in: viewer.view)
            frames[reduced] = forms[reduced]?.map(\.frame)
            retryFills.append(try #require(viewer.view.retryButton.layer?.backgroundColor))
        }
        viewer.close()

        let opaque = FabricColor.resolved(.floatingPillOpaque, in: .dark).color.cgColor
        let reducedForms = try #require(forms[true])
        #expect(retryFills == [opaque, opaque], "Recovery stays legible over any image")
        #expect(reducedForms.count == 2, "the two paging arrows, the only glass left in Slack's toolbar: \(reducedForms.map(\.name))")
        for form in reducedForms {
            #expect(!form.glass, "\(form.name) still draws glass under Reduce Transparency")
            #expect(form.fill.map { $0 == opaque && $0.alpha == 1 } == true, "\(form.name) is filled \(String(describing: form.fill)), not opaque floatingPillOpaque")
            #expect(form.edge, "\(form.name) has no 1 pt hairline edge")
        }
        for form in try #require(forms[false]) {
            #expect(form.glass, "\(form.name) is not glass with Reduce Transparency off")
            #expect(form.fill == nil && !form.edge, "\(form.name) keeps an opaque shape with Reduce Transparency off")
        }
        #expect(frames[true] == frames[false], "the opaque shapes take the glass's frames")
    }

    /// Under Increase Contrast the opaque shapes keep their fill and take `hairline`'s stronger high-contrast edge; with
    /// Increase Contrast alone the controls stay the system's glass.
    @Test func increaseContrastGivesTheOpaqueShapesTheirStrongerEdge() async throws {
        let stage = try Stage()
        let source = ScriptedViewerSource(preview: nil)
        var edges: [String: [CGColor?]] = [:]
        var glass: [Bool] = []

        let viewer = try #require(MediaViewer.show(try Self.sequence([.image, .image, .image], index: 1), in: stage.window, source: source))
        for (name, transparency, contrast, move) in [("standard", true, false, MediaViewerCommand.next), ("increased", true, true, .previous), ("glass", false, true, .next)] {
            source.reducesTransparency = transparency
            source.increasesContrast = contrast
            viewer.perform(move)
            viewer.view.layoutSubtreeIfNeeded()
            let forms = Self.glassForms(in: viewer.view)
            edges[name] = forms.map(\.edgeColour)
            if name == "glass" {
                glass = forms.map(\.glass)
            }
        }
        viewer.close()

        let standard = FabricColor.resolved(.hairline, in: .dark).color.cgColor
        let increased = FabricColor.resolved(.hairline, in: .highContrastDark).color.cgColor
        #expect(standard != increased)
        #expect(edges["standard"]?.count == 2 && edges["standard"]?.allSatisfy { $0 == standard } == true, "\(String(describing: edges["standard"]))")
        #expect(edges["increased"]?.count == 2 && edges["increased"]?.allSatisfy { $0 == increased } == true, "\(String(describing: edges["increased"]))")
        #expect(glass.count == 2 && glass.allSatisfy { $0 }, "Increase Contrast alone leaves the system's glass")
    }

    /// Each glass control under `view`: a button with a glass bezel (glass while bordered) or a glass capsule (glass
    /// while its content is unfilled), its fill, whether its edge shows, and its frame in `view`.
    static func glassForms(in view: NSView) -> [GlassForm] {
        var found: [GlassForm] = []
        var pending: [NSView] = [view]
        while let next = pending.popLast() {
            pending += next.subviews
            let shape: NSView
            let glass: Bool
            if let button = next as? NSButton, button.bezelStyle == .glass {
                shape = button
                glass = button.isBordered
            } else if let capsule = next as? NSGlassEffectView, let content = capsule.contentView {
                shape = content
                glass = content.layer?.backgroundColor == nil
            } else {
                continue
            }
            let line = shape.layer?.sublayers?.lazy.compactMap { $0 as? InsideEdgeLayer }.first { !$0.isHidden && $0.lineWidth == 1 }
            let name = (next as? NSButton)?.toolTip ?? (next as? NSButton)?.title ?? String(describing: type(of: next))
            found.append(GlassForm(name: name, glass: glass, fill: shape.layer?.backgroundColor, edge: line != nil, edgeColour: line?.strokeColor, frame: next.convert(next.bounds, to: view)))
        }
        return found
    }

    // MARK: Fixtures

    /// A cache file holding a two-frame GIF.
    static func gif() throws -> OpenedFile {
        let url = try TestScratch.newFolder(named: "animated").appending(path: "wave.gif")
        let frames = try [0.3, 0.7].map { grey in
            let rect = CGRect(x: 0, y: 0, width: 40, height: 40)
            return try #require(CIContext().createCGImage(CIImage(color: CIColor(red: grey, green: grey, blue: grey)).cropped(to: rect), from: rect))
        }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil))
        for frame in frames {
            CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return OpenedFile(kind: .image, title: "wave.gif", plaintext: .cacheFile(url))
    }

    /// A window with a text field that has the keyboard.
    @MainActor
    struct Stage {
        let window: NSWindow
        /// The field.
        let field = NSTextField(frame: CGRect(x: 20, y: 20, width: 200, height: 24))

        init() throws {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
            window.contentView?.addSubview(field)
            window.makeFirstResponder(field)
        }

        /// Whether the field has the keyboard: it, or the window's field editor editing it.
        var hasKeyboard: Bool {
            let responder = window.firstResponder
            return responder === field || (responder as? NSTextView)?.delegate === field
        }
    }

    /// A sequence of pictures of `kinds`, Alice's, named `picture-n.png`, showing the one at `index`.
    static func sequence(_ kinds: [MediaKind], index: Int = 0, size: CGSize? = nil) throws -> MediaViewerSequence {
        let items = try kinds.enumerated().map { offset, kind -> MediaViewerItem in
            let event = try EventId("$p\(offset):example.org")
            let header = EventHeader(
                event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
                timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
                authenticity: .notEncrypted)
            let info = try size.map { MediaInfo(size: .valid(try PixelSize(width: Int($0.width), height: Int($0.height)))) }
            let media = MediaItem(
                header: header, kind: kind, media: MediaMessage(url: try MxcUri("mxc://example.org/p\(offset)"), info: info),
                body: UserText("picture-\(offset).png"), caption: nil, reply: .none, mentionsOfYou: .unmentioned)
            return try #require(MediaViewerItem(media), "a picture")
        }
        return try #require(MediaViewerSequence(items: items, index: index))
    }

    /// Counts the originals the viewer took in, or let go.
    static func arrivals(of viewer: MediaViewer) -> CountWaiters {
        let arrivals = CountWaiters()
        viewer.onArrival = { _ = arrivals.increment() }
        return arrivals
    }

    /// A grey square of `side` pixels.
    static func image(side: Int) -> CGImage? {
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return CIContext().createCGImage(CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: rect), from: rect)
    }

    /// The PNG bytes of a grey square of `side` pixels.
    static func png(side: Int) throws -> Data {
        let image = try #require(Self.image(side: side))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// A black-and-white PNG of `width` × `height` whose pixels are all zero: a few kilobytes whose header states a pixel
    /// count far past the decode cap.
    static func pngBomb(width: Int, height: Int) throws -> Data {
        let raw = Data(count: (width / 8 + 1) * height)
        let deflated = try (raw as NSData).compressed(using: .zlib) as Data
        let adler = UInt32(1) | (UInt32(raw.count % 65_521) << 16)
        let stream = [0x78, 0x01] + [UInt8](deflated) + bigEndian(adler)
        let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [1, 0, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", stream) + chunk("IEND", []))
    }

    /// One PNG chunk.
    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + payload
        return bigEndian(UInt32(payload.count)) + typed + bigEndian(crc32(typed))
    }

    /// `value` as four big-endian bytes.
    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// The CRC-32 of `bytes`, as PNG chunks carry it.
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    /// A cache file holding a PNG of `side` pixels.
    static func file(png side: Int) throws -> OpenedFile {
        let url = try TestScratch.newFolder(named: "original").appending(path: "original.png")
        try Self.png(side: side).write(to: url)
        return OpenedFile(kind: .image, title: "original.png", plaintext: .cacheFile(url))
    }

    /// A decrypted temporary file of `kind` holding `bytes`, which closing deletes.
    static func temporaryFile(_ bytes: Data = Data([0, 1, 2]), kind: MediaKind = .video) throws -> (file: OpenedFile, url: URL) {
        let area = TemporaryPlaintextArea(root: try TestScratch.newFolder(named: "viewer"), processID: 1)
        let temporary = try area.create()
        try bytes.write(to: temporary.url)
        return (OpenedFile(kind: kind, title: "clip", plaintext: .temporary(temporary)), temporary.url)
    }

    /// A key-down of `key` (a function key's code) in no window.
    static func key(_ key: Int, command: Bool = false) throws -> NSEvent {
        try Self.key(String(Character(try #require(Unicode.Scalar(key)))), command: command)
    }

    /// A key-down of `characters`.
    static func key(_ characters: String, command: Bool = false) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    /// A release at a window coordinate without moving the system pointer.
    static func mouseUp(at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }

    /// A left mouse-down near the top leading corner of `window`, on the backdrop.
    static func click(in window: NSWindow) -> NSEvent? {
        InactiveWindowClick.mouseDown(at: CGPoint(x: 4, y: 4), in: window)
    }
}

/// A source whose originals the test answers, one request at a time, and whose players have no sound.
@MainActor
final class ScriptedViewerSource: MediaViewerSource {
    /// What each row draws.
    let preview: CGImage?
    /// Each request for an original.
    let asked = CountWaiters()
    /// The waiting requests, oldest first.
    private var waiting: [(progress: @MainActor (MediaViewerProgress) -> Void, answer: CheckedContinuation<Result<OpenedFile, MediaOpenFailure>, Never>)] = []
    /// The setting and clock used by tests of picture playback.
    var animationOptions: DisplayOptionsSource = .fixed(DisplayOptions())
    /// A clock supplied by the test that advances a manual run; a clock nobody advances until a test supplies its own.
    var animationTime: TimeSource = ManualTimeSource().timeSource
    var callConnected = false
    /// Controls whether players report readiness when asked or wait for the test.
    var holdsVideoReadiness = false
    /// Each player request, observed after the viewer installs its readiness watcher.
    let playerRequests = CountWaiters()
    /// The players handed out.
    private(set) var players: [RecordingPlayer] = []
    /// The actions performed.
    private(set) var actions: [MediaViewerAction] = []

    /// A source drawing `preview` for every row.
    init(preview: CGImage?) {
        self.preview = preview
    }

    /// The row's picture.
    func preview(of item: MediaViewerItem) -> CGImage? {
        preview
    }

    /// Waits for the test's answer.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure> {
        await withCheckedContinuation { continuation in
            waiting.append((progress, continuation))
            asked.increment()
        }
    }

    /// Tells the newest request how far it came.
    func progress(_ value: MediaViewerProgress) {
        waiting.last?.progress(value)
    }

    /// Answers the request at `index` (the newest by default).
    func answer(_ result: Result<OpenedFile, MediaOpenFailure>, at index: Int? = nil) {
        guard !waiting.isEmpty else {
            return
        }
        let request = waiting.remove(at: index ?? waiting.count - 1)
        request.answer.resume(returning: result)
    }

    /// Records the action.
    func perform(_ action: MediaViewerAction, on item: MediaViewerItem, from control: NSView) {
        actions.append(action)
    }

    /// Every action.
    func offers(_ action: MediaViewerAction) -> Bool {
        true
    }

    /// A player that records what it is told and plays nothing.
    func player(for url: URL) -> any MediaViewerPlayer {
        let player = RecordingPlayer()
        player.holdsReadiness = holdsVideoReadiness
        players.append(player)
        playerRequests.increment()
        return player
    }

    var reducesMotion = false

    var reducesTransparency = false

    var increasesContrast = false

    /// What the viewer said it shows, in order; nil once it closed.
    private(set) var shown: [EventId?] = []
    /// The pictures a viewer-size picture was asked for, in order, with the delivery of each.
    private(set) var viewerPictureAsks: [(event: EventId, deliver: @MainActor (CGImage) -> Void)] = []

    /// Records what the viewer shows.
    func showing(_ item: MediaViewerItem?) {
        shown.append(item?.id)
    }

    /// Records the ask; the test delivers.
    func viewerPicture(of item: MediaViewerItem, deliver: @escaping @MainActor (CGImage) -> Void) -> ModelTask? {
        viewerPictureAsks.append((item.id, deliver))
        return nil
    }

    /// The test plays as the shipping app would; its players record and play nothing, so nothing reaches the speakers.
    var speakersAllowed: Bool {
        true
    }
}

/// A fader that records the views it was asked to fade, in order, and fades nothing.
@MainActor
final class RecordingFader: MediaViewerFading {
    /// The views, in order.
    private(set) var faded: [ObjectIdentifier] = []

    /// Records `view`.
    func fade(_ view: NSView) {
        faded.append(ObjectIdentifier(view))
    }

    /// Records the receiving surface's reveal alongside the internal crossfades.
    func reveal(_ view: NSView) {
        faded.append(ObjectIdentifier(view))
    }
}

/// A screen reader that never runs.
@MainActor
final class QuietScreenReader: ScreenReaderStatus {
    /// VoiceOver does not run.
    var state: ScreenReaderState {
        .notRunning
    }
}

/// A glass control of the viewer as a test reads it: its name, whether it draws glass, its fill, whether its 1 pt edge
/// shows and in what colour, and its frame in the viewer.
struct GlassForm {
    /// Its tooltip, title or type.
    let name: String
    /// Whether it draws glass.
    let glass: Bool
    /// Its layer's fill.
    let fill: CGColor?
    /// Whether a 1 pt inside edge shows.
    let edge: Bool
    let edgeColour: CGColor?
    /// Its frame in the viewer.
    let frame: CGRect
}

/// A video player that records play and pause, with its sound on, and plays nothing.
@MainActor
final class RecordingPlayer: MediaViewerPlayer {
    /// Whether it was told to play last.
    private(set) var isPlaying = false
    /// Whether it was ever paused.
    private(set) var paused = false

    /// Whether to keep the viewer waiting for a test-controlled result.
    var holdsReadiness = false
    /// Reports readiness to the viewer when the test releases it.
    private var readiness: (@MainActor @Sendable (Bool) -> Void)?

    /// Normally opens immediately, with an option to stage a pending or failed file.
    func watchReadiness(_ answer: @escaping @MainActor @Sendable (Bool) -> Void) {
        if holdsReadiness {
            readiness = answer
        } else {
            answer(true)
        }
    }

    /// Releases a replaced or failed watcher.
    func stopWatchingReadiness() { readiness = nil }

    /// Completes the readiness check without starting a real player.
    func resolveReadiness(_ ready: Bool) { readiness?(ready) }

    /// No system player.
    var avPlayer: AVPlayer? {
        nil
    }

    /// The file's sound, untouched.
    var soundOn: Bool {
        true
    }

    /// Records playing.
    func play() {
        isPlaying = true
    }

    func pause() {
        isPlaying = false
        paused = true
    }
}

/// Records a layer transition when it is scheduled. AppKit can drop a transition from a view it has not drawn.
private final class FadeRecordingLayer: CALayer {
    /// The scheduled transition.
    private(set) var transition: CATransition?
    /// The key used to schedule it.
    private(set) var animationKey: String?

    /// Records the animation submitted to this layer without displaying it.
    override func add(_ anim: CAAnimation, forKey key: String?) {
        transition = anim as? CATransition
        animationKey = key
    }
}
