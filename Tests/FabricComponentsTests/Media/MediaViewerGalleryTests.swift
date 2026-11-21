import AppKit
import CoreImage
import FabricComponents
import Testing

/// Renders C71's controls and display states without a window, a download or a player.
@MainActor
struct MediaViewerGalleryTests {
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
        let frames = try [CGSize(width: 760, height: 480), CGSize(width: 1024, height: 576)].map { size in
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in viewer })
            let sample = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2 - 460, y: bitmap.pixelsHigh / 2))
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
        #expect(viewer.zoomControls.isHidden == (example == .waiting || video))
        #expect(viewer.saveButton.isEnabled == (example == .image || example == .video || example == .saveableFailure))
        #expect(viewer.closeButton.frame.size == CGSize(width: 28, height: 28))
        #expect(viewer.previousButton.frame.size == CGSize(width: 36, height: 36))
        #expect(viewer.progressBar.frame.height == 3)
        for frame in frames {
            #expect(frame.area.width == frame.size.width - 144)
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
            #expect(grey <= (appearance.increasedContrast ? 0.20 : 0.26))
            #expect(Self.contrast(ink: 1, background: grey) >= 4.5)
            #expect(Self.contrast(ink: alpha + (1 - alpha) * grey, background: grey) >= 4.5)
        }
    }

    /// Layout and repeated indeterminate updates keep the current 1.2 second sweep.
    @Test func anIndeterminateBarKeepsItsSweepThroughResize() throws {
        // Arrange
        let viewer = Self.makeViewer()
        let bar = viewer.progressBar
        bar.frame = CGRect(x: 0, y: 0, width: 400, height: 3)
        bar.progress = nil

        // Act
        let first = try #require(bar.sweepStart)
        bar.frame.size.width = 480
        bar.layoutSubtreeIfNeeded()
        bar.progress = nil
        let resized = bar.sweepStart
        viewer.reducesMotion = true

        // Assert
        #expect(resized == first)
        #expect(bar.sweepStart == nil)
        #expect(bar.isIndeterminate)
    }

    /// Measures contrast using linearized sRGB for neutral pixels.
    static func contrast(ink: CGFloat, background: CGFloat) -> CGFloat {
        ((ink <= 0.04045 ? ink / 12.92 : pow((ink + 0.055) / 1.055, 2.4)) + 0.05)
            / ((background <= 0.04045 ? background / 12.92 : pow((background + 0.055) / 1.055, 2.4)) + 0.05)
    }

    /// Installs the production view with neutral render inputs and the C71 failure veil token.
    static func makeViewer() -> MediaViewerPane {
        MediaViewerPane(
            avatar: NSView(), controlTitle: { String(describing: $0) }, playTitle: "Play", loadingTitle: "Loading",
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
