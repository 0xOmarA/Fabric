import AppKit
import CoreImage
@testable import FabricComponents
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Renders C71's controls and display states without a window, a download or a player.
@MainActor
struct MediaViewerGalleryTests {
    /// A 40 pt Gaussian crosses 10% to 90% intensity in about 103 points.
    @Test func backingSoftensSharpEdgesAndReusesTheRenderWhileZooming() throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 0, width: 200, height: 300))
        let chart = white.composited(over: CIImage(color: .black))
        let pixels = try #require(CIContext().createCGImage(chart, from: bounds))
        let backing = MediaViewerBacking(pixels)
        let area = CGSize(width: 1200, height: 900)
        // Act
        let result = try #require(backing.image(covering: area))
        let data = try #require(result.tiffRepresentation)
        let sample = try #require(NSBitmapImageRep(data: data))
        let edge = (0..<sample.pixelsWide).compactMap { x in
            sample.colorAt(x: x, y: sample.pixelsHigh / 2)?.usingColorSpace(.sRGB)?.redComponent
        }
        let transition = edge.count { (0.1...0.9).contains($0) }
        let points = CGFloat(transition) * area.width / CGFloat(sample.pixelsWide)
        // Assert
        #expect(backing.image(covering: area) === result)
        #expect((90...116).contains(points))
        #expect(backing.image(covering: CGSize(width: 700, height: 900)) !== result)
    }

    /// What the gallery asks the viewer to display.
    enum Example: CaseIterable, Sendable {
        /// An original is pending with no preview.
        case waiting
        /// A preview has replaced the initial spinner.
        case loadingUnknown
        /// The original has known progress.
        case loadingKnown
        /// The original image has arrived.
        case image
        /// Video uses the native player and has no image zoom or Copy.
        case video
        /// A video retains its preview while the player opens the file.
        case videoWaiting
        /// The original's data is available for saving past the decode cap.
        case saveableFailure
        /// A transient failure with the original's preview retained.
        case retryable
        /// A permanent failure with the original's preview retained.
        case permanent
    }

    /// Long failure text exercises the full explanation at the minimum window width.
    static let explanation = "This picture is too large to show here. Save it to open it in another app, where you can see it at its original size."

    /// Spinner, progress, actions, zoom and the centered failure stack use the measured viewer frames.
    @Test(arguments: Example.allCases, ComponentGalleryAppearance.allCases)
    func galleryKeepsItsVisibleStates(_ example: Example, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let viewer = Self.makeViewer()
        let previewSize = CGSize(width: 616, height: 440)
        let previewBounds = CGRect(origin: .zero, size: previewSize)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: previewBounds)
        let preview = try #require(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(white, from: previewBounds))
        let image = NSImage(cgImage: preview, size: previewSize)
        let nativePlayer = NSView()
        let video = example == .video || example == .videoWaiting
        let content = MediaViewerContent(
            name: "picture.png", subtitle: "Aster · 09:00", accessibilityLabel: "Picture viewer",
            caption: nil, size: previewSize, isImage: !video, failureTitle: "Couldn't load this picture",
            actions: video ? [.save] : [.save, .copy, .share],
            zoomLabel: { _ in "Fitted" }, placeLabel: { "\($0) of \($1)" })
        let failure = example == .permanent || example == .retryable || example == .saveableFailure
        viewer.increasesContrast = appearance.increasedContrast
        viewer.reducesTransparency = appearance.increasedContrast

        // Act
        viewer.show(content, preview: example == .waiting ? nil : preview, position: 2, count: 3, hasPrevious: true, hasNext: true)
        switch example {
        case .waiting, .loadingUnknown, .videoWaiting: break
        case .loadingKnown: viewer.display(.loading(0.4))
        case .image: viewer.showOriginal(image, reducesMotion: true)
        case .video:
            viewer.showPlayer(nativePlayer)
            viewer.display(.shown)
        case .retryable, .permanent: viewer.display(.failed(reason: Self.explanation, canRetry: example == .retryable))
        case .saveableFailure: viewer.display(.failed(reason: Self.explanation, canRetry: false), saveWithoutPreview: true)
        }
        let bareViewer = Self.makeViewer()
        bareViewer.show(content, preview: example == .waiting ? nil : preview, position: 2, count: 3, hasPrevious: true, hasNext: true)
        let frames = try [CGSize(width: 760, height: 480), CGSize(width: 1024, height: 576)].map { size in
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in viewer })
            if size.width == 760 {
                try Self.write(bitmap, named: "media-viewer-\(example)", appearance: appearance)
            }
            let sample = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2 - 200, y: bitmap.pixelsHigh / 2))
            let backdrop = try #require(bitmap.colorAt(x: 96, y: bitmap.pixelsHigh / 4))
            let baseline = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in bareViewer })
            let backdropAtRest = try #require(baseline.colorAt(x: 96, y: baseline.pixelsHigh / 4))
            return (size: size, sample: sample, backdrop: backdrop, backdropAtRest: backdropAtRest, area: viewer.picture.frame, explanation: viewer.failureReason.frame,
                    title: viewer.failureTitle.frame, retry: viewer.retry.frame, failureTop: viewer.failureTitle.frame.minY - 38,
                    nativePlayer: nativePlayer.frame, picture: viewer.shownPictureFrame())
        }

        // Assert
        #expect(viewer.spinner.isHidden == (example != .waiting && example != .videoWaiting))
        #expect(viewer.progressBar.isHidden == (example != .loadingKnown && example != .loadingUnknown))
        #expect(viewer.progressBar.isIndeterminate == (example != .loadingKnown))
        #expect(viewer.failureReason.isHidden == !failure)
        #expect(viewer.retry.isHidden == (example != .retryable))
        #expect(viewer.copyButton.isHidden == video)
        #expect(viewer.zoomGroup.isHidden == (example == .waiting || video))
        #expect(viewer.rotateButton.isHidden == viewer.zoomGroup.isHidden)
        #expect(viewer.saveButton.isEnabled == (example == .image || example == .video || example == .saveableFailure))
        #expect(viewer.closeButton.frame.size == CGSize(width: 36, height: 36))
        #expect(viewer.previousButton.frame.size == CGSize(width: 36, height: 36))
        #expect(viewer.progressBar.frame.height == 3)
        for frame in frames {
            #expect(frame.area.width == frame.size.width - 2 * MediaViewerMetrics.panelInset - 144)
            let backdrop = try #require(frame.backdrop.usingColorSpace(.sRGB))
            let backdropAtRest = try #require(frame.backdropAtRest.usingColorSpace(.sRGB))
            #expect(abs(backdrop.redComponent - backdropAtRest.redComponent) < 0.01,
                    "The failure veil never paints over the viewer backplate.")
            if example == .video { #expect(frame.nativePlayer == frame.picture) }
            let grey = try #require(frame.sample.usingColorSpace(.sRGB)).redComponent
            if example != .waiting && !failure {
                #expect(grey >= 0.95, "The capture samples the white preview in the loading and shown states.")
            }
            guard failure else { continue }
            #expect(frame.explanation.width == 420)
            #expect(frame.explanation.height > 20)
            let last = example == .retryable ? frame.retry.maxY : frame.explanation.maxY
            #expect(abs((frame.failureTop + last) / 2 - frame.area.midY) < 0.5)
            #expect(viewer.failureReason.stringValue == Self.explanation)
            if example == .retryable {
                #expect(frame.retry.minY - frame.explanation.maxY == 14)
                #expect(frame.retry.height == 28)
            }
            #expect(grey > 0.12, "The sampled point remains over the retained preview.")
            let ink = try #require(viewer.failureReason.textColor?.usingColorSpace(.sRGB))
            let alpha = ink.alphaComponent
            #expect(abs(alpha - (appearance.increasedContrast ? 0.85 : 0.7)) < 0.001)
            #expect(Self.contrast(ink: 1, background: grey) >= 4.5)
            #expect(Self.contrast(ink: alpha + (1 - alpha) * grey, background: grey) >= 4.5)
        }
    }

    /// The underlying conversation is dimmed, as under Slack's viewer, even at the first frame of the viewer's reveal.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theEntranceScrimDimsThePreviousSurface(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 220, height: 160)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let conversation = NSView(frame: host.bounds)
        conversation.wantsLayer = true
        conversation.layer?.backgroundColor = NSColor.red.cgColor
        host.addSubview(conversation)
        let viewer = Self.makeViewer()

        // Act
        viewer.install(in: host)
        viewer.isHidden = true
        let first = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try Self.write(first, named: "media-viewer-opening-matte", appearance: appearance)
        let before = try #require(first.colorAt(x: 40, y: 40)?.usingColorSpace(.sRGB))
        viewer.uninstall()
        let last = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try Self.write(last, named: "media-viewer-returned-content", appearance: appearance)
        let after = try #require(last.colorAt(x: 40, y: 40)?.usingColorSpace(.sRGB))

        // Assert
        #expect(before.redComponent < 0.7 && before.redComponent > 0.3)
        #expect(after.redComponent > 0.8 && after.greenComponent < 0.3)
        #expect(host.subviews.count == 1 && host.subviews.first === conversation)
    }

    /// Layout and repeated indeterminate updates keep the current 1.2 second sweep.
    @Test func anIndeterminateBarKeepsItsSweepThroughResize() throws {
        // Arrange
        let viewer = Self.makeViewer()
        let bar = viewer.progressBar
        bar.frame = CGRect(x: 0, y: 0, width: 400, height: 3)
        bar.progress = nil

        // Act
        let first = try #require(bar.sweepIdentity)
        bar.frame.size.width = 480
        bar.layoutSubtreeIfNeeded()
        bar.progress = nil
        let resized = bar.sweepIdentity
        viewer.reducesMotion = true

        // Assert
        #expect(resized == first)
        #expect(bar.sweepIdentity == nil)
        #expect(bar.isIndeterminate)
    }

    /// Samples both tips of the sweep against the surrounding area while the preview remains visible.
    @Test(arguments: [-0.18, 0.96], ComponentGalleryAppearance.allCases)
    func everySweepFrameClipsToItsTrack(_ position: CGFloat, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let viewer = Self.makeViewer()
        let bar = viewer.progressBar
        viewer.reducesMotion = true
        _ = try #require(ComponentGallery.bitmap(size: CGSize(width: 280, height: 180), appearance: appearance) { _ in viewer })
        bar.frame = CGRect(x: 30, y: 10, width: 120, height: 3)
        bar.layoutSubtreeIfNeeded()
        let track = try #require(bar.layer?.sublayers?.first)
        let segment = try #require(track.sublayers?.first)
        let canvas = CALayer()
        canvas.bounds = CGRect(x: 0, y: 0, width: 180, height: 22)
        canvas.backgroundColor = NSColor.black.cgColor

        // Act
        track.removeFromSuperlayer()
        track.position = CGPoint(x: 30, y: 10)
        segment.frame.origin.x = position
        let rendered = try #require(ComponentGallery.blankBitmap(pixelsWide: 180, pixelsHigh: 22))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rendered))
        canvas.addSublayer(track)
        canvas.render(in: context.cgContext)
        context.flushGraphics()
        try Self.write(rendered, named: "media-viewer-progress-\(position < 0 ? "entry" : "exit")", appearance: appearance)

        // Assert
        let inside = position < 0 ? 32 : 147
        let outside = position < 0 ? 24 : 156
        #expect(try #require(rendered.colorAt(x: inside, y: 11)?.usingColorSpace(.sRGB)).redComponent >= 0.94)
        #expect(try #require(rendered.colorAt(x: outside, y: 11)?.usingColorSpace(.sRGB)).redComponent <= 0.02)
        #expect(track.masksToBounds)
    }

    /// Play shows a denser circle under the pointer and a denser one again while held, and returns to rest (B-93).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func playShowsDistinctHoverAndHeldFaces(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let side = CGFloat(24)
        let button = MediaViewerPlayButton()
        button.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        button.contentTintColor = .white
        button.plateColour = { MediaViewerPlayButton.fill(NSColor.black.withAlphaComponent(0.35), for: $0) }
        let stage = NSView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        stage.wantsLayer = true
        stage.layer?.backgroundColor = NSColor.white.cgColor
        stage.addSubview(button)
        func face(_ name: String) throws -> CGFloat {
            let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: side, height: side), appearance: appearance) { _ in stage })
            try Self.write(bitmap, named: "media-viewer-play-\(name)", appearance: appearance)
            return try #require(bitmap.colorAt(x: 24, y: 5)?.usingColorSpace(.sRGB)).redComponent
        }

        // Act
        let rest = try face("rest")
        button.setHovered(true)
        let hovered = try face("hover")
        button.isHighlighted = true
        let held = try face("held")
        button.isHighlighted = false
        let restored = try face("hover-after-drag-back")
        button.setHovered(false)
        let settled = try face("rest-after-exit")

        // Assert
        #expect(rest - hovered > 0.08 && hovered - held > 0.08, "rest \(rest), hover \(hovered), held \(held)")
        #expect(abs(restored - hovered) < 0.01 && abs(settled - rest) < 0.01)
    }

    /// Writes the measured state to the caller's offscreen gallery.
    private static func write(_ bitmap: NSBitmapImageRep, named name: String, appearance: ComponentGalleryAppearance) throws {
        guard let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] else { return }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let file = "\(name)-\(appearance.appearance.rawValue).png"
        try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
    }

    /// Measures contrast using linearized sRGB for neutral pixels.
    static func contrast(ink: CGFloat, background: CGFloat) -> CGFloat {
        ((ink <= 0.04045 ? ink / 12.92 : pow((ink + 0.055) / 1.055, 2.4)) + 0.05)
            / ((background <= 0.04045 ? background / 12.92 : pow((background + 0.055) / 1.055, 2.4)) + 0.05)
    }

    /// The same 24 pt control shows both faces without re-laying out the picture.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theManualAnimationHasVisiblePlayAndStopFaces(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let storage = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(storage, UTType.gif.identifier as CFString, 2, nil))
        let pictureSize = CGSize(width: 500, height: 300)
        let bounds = CGRect(origin: .zero, size: pictureSize)
        for brightness in [0.48, 0.7] {
            let frame = CIImage(color: CIColor(red: brightness, green: 0.38, blue: 0.53)).cropped(to: bounds)
            let pixels = try #require(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(frame, from: bounds))
            CGImageDestinationAddImage(target, pixels, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(target))
        let image = try #require(NSImage(data: storage as Data))
        let viewer = Self.makeViewer()
        let content = MediaViewerContent(
            name: "Wave.gif", subtitle: "Aster · 09:00", accessibilityLabel: "Picture viewer",
            caption: nil, size: pictureSize, isImage: true, failureTitle: "Couldn't load this picture",
            actions: [.save, .copy, .share], zoomLabel: { _ in "Fitted" }, placeLabel: { "\($0) of \($1)" })
        let size = CGSize(width: 760, height: 480)
        viewer.show(content, preview: nil, position: 1, count: 1, hasPrevious: false, hasNext: false)
        viewer.showOriginal(image, reducesMotion: true, autoplay: false)

        // Act
        let idle = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in viewer })
        try Self.write(idle, named: "media-viewer-animation-play", appearance: appearance)
        let original = viewer.playButton.frame
        let defaultTitle = viewer.playButton.toolTip
        try #require(viewer.beginManualAnimation())
        let active = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in viewer })
        try Self.write(active, named: "media-viewer-animation-stop", appearance: appearance)
        let runningTitle = viewer.playButton.toolTip
        let runningFrame = viewer.playButton.frame
        viewer.finishManualAnimation()

        // Assert
        #expect(!viewer.playButton.isHidden && defaultTitle == "Play" && runningTitle == "Stop Animation")
        #expect(original.size == CGSize(width: 24, height: 24) && runningFrame == original && viewer.playButton.frame == original)
        #expect(!viewer.picture.imageView.animates && viewer.playButton.toolTip == "Play")
    }

    /// The visible title of each viewer command, as the app words it.
    static func title(_ command: MediaViewerCommand) -> String {
        switch command {
        case .close: "Close"
        case .previous: "Previous"
        case .next: "Next"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .zoomToFit: "Zoom to Fit"
        case .rotate: "Rotate clockwise"
        case .tryAgain: "Try Again"
        case .save: "Save"
        case .copy: "Copy"
        case .share: "Share"
        case .more: "More"
        }
    }

    /// Try Again in the failure state takes the viewer's text colour, as its other controls do, so its words read on the
    /// dark stage in light and dark (N28L-1: its title kept the default ink and was drawn black on the stage, 1.9:1).
    /// Mistake: Try Again left out of the controls the viewer inks; its title drawn in another colour.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func tryAgainReadsOnTheDarkStage(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let viewer = Self.makeViewer()
        viewer.frame = CGRect(x: 0, y: 0, width: 760, height: 480)
        viewer.increasesContrast = appearance.increasedContrast
        let content = MediaViewerContent(
            name: "picture.png", subtitle: "Aster · 09:00", accessibilityLabel: "Picture viewer", caption: nil, size: CGSize(width: 616, height: 440),
            isImage: true, failureTitle: "Couldn't load this picture", actions: [.save], zoomLabel: { _ in "Fitted" }, placeLabel: { "\($0) of \($1)" })

        // Act
        viewer.show(content, preview: nil, position: 1, count: 1, hasPrevious: false, hasNext: false)
        viewer.display(.failed(reason: Self.explanation, canRetry: true))
        viewer.layoutSubtreeIfNeeded()
        let button = viewer.retryButton
        let title = try AttributedString(button.attributedTitle, including: \.appKit)
        let titleInk = title.runs.first?.appKit.foregroundColor

        // Assert
        #expect(!viewer.retry.isHidden)
        #expect(button.contentTintColor == .white, "\(String(describing: button.contentTintColor))")
        #expect(titleInk == .white, "\(String(describing: titleInk))")
    }

    /// Installs the production view with neutral render inputs and the C71 failure veil token.
    /// A file shared in a room names the room after the time, with Slack's hash before its name; one in a direct
    /// message names none.
    @Test func subtitleMarksTheRoomWithItsGlyph() {
        // Arrange
        let viewer = Self.makeViewer()
        let line = "09:00 in design-review – picture.png"
        func content(_ place: MediaViewerPlace?) -> MediaViewerContent {
            MediaViewerContent(
                name: "picture.png", subtitle: place == nil ? "09:00 – picture.png" : line, accessibilityLabel: "Picture viewer", caption: nil,
                size: nil, isImage: true, failureTitle: "Couldn't load this picture", actions: [], zoomLabel: { _ in "Fitted" },
                placeLabel: { "\($0) of \($1)" }, place: place)
        }

        // Act
        viewer.show(content(MediaViewerPlace(name: "design-review", isPrivate: false)), preview: nil, position: 1, count: 1, hasPrevious: false, hasNext: false)
        let inRoom = viewer.subtitle.attributedStringValue
        viewer.show(content(nil), preview: nil, position: 1, count: 1, hasPrevious: false, hasNext: false)
        let inMessage = viewer.subtitle.attributedStringValue

        // Assert
        #expect(inRoom.containsAttachments)
        #expect(inRoom.string.contains("in \u{FFFC}design-review"))
        #expect(inRoom.string.replacingOccurrences(of: "\u{FFFC}", with: "") == line)
        #expect(inMessage.string == "09:00 – picture.png")
    }

    static func makeViewer() -> MediaViewerPane {
        MediaViewerPane(
            avatar: NSView(), controlTitle: Self.title, playTitle: "Play", stopTitle: "Stop Animation", loadingTitle: "Loading",
            waitingForDownload: "Available after download", makeButton: { ActionButtonView() },
            symbol: { name, size, weight in
                NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: size, weight: weight))
            },
            fonts: MediaViewerFonts(title: .boldSystemFont(ofSize: 15), secondary: .systemFont(ofSize: 13), failure: .boldSystemFont(ofSize: 15)),
            palette: { _, increased in
                MediaViewerPalette(
                    backdrop: NSColor(srgbRed: 0.114, green: 0.11, blue: 0.114, alpha: 1),
                    text: .white, secondaryText: .white.withAlphaComponent(increased ? 0.85 : 0.7),
                    progressTrack: .white.withAlphaComponent(0.2), playFill: .black.withAlphaComponent(0.35),
                    opaqueGlass: .darkGray, glassEdge: .lightGray, increasedContrast: increased)
            },
            placeEdge: { _, _, _ in }, afterAnswering: { $0() })
    }
}
