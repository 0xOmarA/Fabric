import AppKit
import FabricJSON
import FabricTestHarness
import FabricTextLayout
import Foundation
import QuartzCore

/// Snapshot AppKit's own frame view once, including the toolbar and titlebar. Export the
/// same sRGB bitmap for optional review. Offscreen glass is AppKit's inactive fallback.
/// No window is ever ordered onto the screen and nothing reads the screen: a render of a window that is visible fails
/// before and after drawing, and the pixels come only from the window's own views.
@MainActor
enum WindowRenderer {
    /// The pixels per point of every render.
    static let scale = 2

    /// Wait for hosted views to settle before measuring content-sized windows.
    static func render(_ window: NSWindow, _ request: RenderRequest) throws(RenderFailure) -> RenderOutput {
        guard !window.isVisible else {
            throw .windowShown
        }
        RenderProcess.prepare()
        window.appearance = NSAppearance(named: RenderAppearance.name(for: request.key.appearance, contrast: request.key.contrast))
        let size = NSSize(width: request.key.size.width, height: request.key.size.height)
        if window.frame.size != size {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        }
        guard let frameView = FrameView.of(window) else {
            throw .noContent
        }
        OverlayScrollers.apply(in: frameView)
        settle(window, frameView)
        let key = try drawnKey(request.key, of: window)
        let restoreEdges = WindowFacts.forceHardEdges(of: window)
        defer { restoreEdges() }
        settle(window, frameView)
        let hidden = OffscreenDecorations.hide(in: frameView)
        defer { OffscreenDecorations.restore(hidden) }
        let bitmap = try snapshot(frameView, scale: scale)
        if GlassFrameBackground.isNeeded(by: window) {
            GlassFrameBackground.underpaint(bitmap, appearance: window.effectiveAppearance)
        }
        guard let srgb = bitmap.converting(to: .sRGB, renderingIntent: .default),
            let image = srgb.cgImage, let pixels = RenderPixels.pixels(of: image, scale: scale)
        else {
            throw .conversion
        }
        let sidecar = RenderSidecar(
            render: key, displayOptions: request.displayOptions, transcriptTextSize: request.transcriptTextSize,
            views: ViewSnapshotter.snapshot(of: window), drawnText: DrawnTextReader.texts(of: window))
        guard !window.isVisible else { throw .windowShown }
        if let root = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !root.isEmpty {
            try export(srgb, key: key, to: URL(filePath: root, directoryHint: .isDirectory))
        }
        return RenderOutput(sidecar: sidecar, pixels: pixels)
    }

    private static func export(_ srgb: NSBitmapImageRep, key: RenderKey, to folder: URL) throws(RenderFailure) {
        let png = key.pngURL(in: folder)
        let sidecarURL = png.deletingPathExtension().appendingPathExtension("json")
        guard let data = srgb.representation(using: .png, properties: [:]) else {
            throw .encoding
        }
        do {
            try FileManager.default.createDirectory(at: png.deletingLastPathComponent(), withIntermediateDirectories: true)
            /* The sidecar first: a suite sharing the run folder (several shards' processes side by side) that lists
               the PNGs of a surface finds each one's sidecar already there. */
            try Data(key.metadata.encoded()).write(to: sidecarURL, options: .atomic)
            try data.write(to: png, options: .atomic)
        } catch {
            throw .write(png.path, "\(error)")
        }
    }

    /// `key` with the size `window` has once settled: the requested size, or the size a form fitted its window to.
    static func drawnKey(_ key: RenderKey, of window: NSWindow) throws(RenderFailure) -> RenderKey {
        let drawn = DesignSize(width: Int(window.frame.width.rounded()), height: Int(window.frame.height.rounded()))
        guard drawn != key.size else {
            return key
        }
        do {
            return try RenderKey(surface: key.surface, state: key.state, appearance: key.appearance, contrast: key.contrast, size: drawn, variant: key.variant)
        } catch {
            throw .noContent
        }
    }

    /// Applies what the window's models hold, lays the window out and displays what changed, so the views the snapshot
    /// reads have their final frames and draw their models' current state (DESIGN.md 5.4 steps 3 and 4).
    ///
    /// Hosted SwiftUI applies the window size its `NSHostingController` asks for when Core Animation commits its
    /// transaction: a change made while a transaction is open (one the last render or layout began, in the same turn of
    /// the main run loop) takes effect only at that commit, which the run loop makes when it next goes idle. The scene
    /// never waits for the run loop, so a render taken before that commit drew the window at the size the render had
    /// set a moment before, with the form floating in it (row 18's directory form, about one run in 16). Committing the
    /// transaction here runs SwiftUI's update first, on this call, whatever the run loop did. A render of a form's
    /// previous state was never reproduced without it (DESIGN.md 5.4 step 4).
    static func settle(_ window: NSWindow, _ frameView: NSView) {
        CATransaction.flush()
        window.layoutIfNeeded()
        frameView.layoutSubtreeIfNeeded()
        frameView.displayIfNeeded()
    }

    /// A bitmap of `view` at the window's backing scale in the colour space AppKit caches it in (the display's),
    /// before any conversion; it fails unless that scale is `scale`, since every token is checked at 2x. The scale is
    /// read from the bitmap's width against the view's width in pixels at `scale`, within the one pixel a fractional
    /// width rounds by: a view half a point wide (the message box beside the profile panel, 531.5 pt) caches 1063
    /// pixels at 2x, which rounding its points first (532, so 1064) would refuse.
    static func snapshot(_ view: NSView, scale: Int) throws(RenderFailure) -> NSBitmapImageRep {
        guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw .snapshot
        }
        guard abs(CGFloat(cached.pixelsWide) - view.bounds.width * CGFloat(scale)) < 1 else {
            throw .backingScale(pixels: cached.pixelsWide, points: Int(view.bounds.width.rounded()))
        }
        view.cacheDisplay(in: view.bounds, to: cached)
        return cached
    }
}

/// The window's frame view, the root of its view tree that holds the titlebar and toolbar beside the content view.
///
/// `NSView.superview` is an `unowned(unsafe)` reference, which strict memory safety refuses outside an unsafe island,
/// so the frame view is found as the nearest view the content view shares with the window's close button.
@MainActor
enum FrameView {
    /// The frame view of `window`, or its content view for a window without a titlebar.
    static func of(_ window: NSWindow) -> NSView? {
        guard let content = window.contentView else {
            return nil
        }
        if let close = window.standardWindowButton(.closeButton), let root = content.ancestorShared(with: close) {
            return root
        }
        return content
    }
}

/// What one render is of and how it is drawn.
struct RenderRequest {
    /// Where the render goes.
    let key: RenderKey
    /// The display options injected into Fabric's drawing.
    let displayOptions: DesignDisplayOptions
    let transcriptTextSize: Double

    init(key: RenderKey, displayOptions: DesignDisplayOptions? = nil, transcriptTextSize: Double = 15) {
        self.key = key
        self.displayOptions = displayOptions ?? Self.options(for: key)
        self.transcriptTextSize = transcriptTextSize
    }

    static func options(for key: RenderKey) -> DesignDisplayOptions {
        DesignDisplayOptions(
            reduceTransparency: .off, increaseContrast: key.contrast == .high ? .on : .off, reduceMotion: .off, differentiateWithoutColour: .off)
    }
}

struct RenderOutput {
    let sidecar: RenderSidecar
    let pixels: RenderPixels
}

/// Why a render failed.
enum RenderFailure: Error, Equatable {
    /// The window was on screen, which no render may ever cause or use.
    case windowShown
    /// The window has no content view.
    case noContent
    /// The view could not be cached into a bitmap.
    case snapshot
    /// The window's backing scale is not 2x (the window is placed on a 1x display): renders are checked at 2x.
    case backingScale(pixels: Int, points: Int)
    /// The bitmap could not be converted to sRGB.
    case conversion
    /// The bitmap could not be encoded as PNG.
    case encoding
    /// A file could not be written.
    case write(String, String)
}

/// Set deterministic defaults for this process without changing user preferences.
@MainActor
enum RenderProcess {
    /// Whether the settings were applied.
    private static var prepared = PreparedState.notYet

    /// Applies the settings once.
    static func prepare() {
        guard prepared == .notYet else {
            return
        }
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleFontSmoothing"] = 0
        if domain["AppleLocale"] == nil {
            domain["AppleLocale"] = "en_US"
        }
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        if let utc = TimeZone(identifier: "UTC") {
            NSTimeZone.default = utc
        }
        Typeface.registerBundledFaces()
        DrawnTextReader.enable()
        prepared = .done
    }

    /// Whether the settings were applied.
    private enum PreparedState {
        /// Not yet.
        case notYet
        /// Applied.
        case done
    }
}

/// Every scroll view of a render takes overlay scrollers, as on a Mac with a trackpad: the system's style follows the
/// pointing devices of the machine that renders (a mouse gives legacy scrollers, a 17 pt track beside every list), and a
/// render never depends on the machine. At rest an overlay scroller draws nothing.
@MainActor
enum OverlayScrollers {
    /// Sets `.overlay` on every scroll view under `root`.
    static func apply(in root: NSView) {
        if let scroll = root as? NSScrollView, scroll.scrollerStyle != .overlay {
            scroll.scrollerStyle = .overlay
        }
        root.subviews.forEach(apply)
    }
}

/// The `NSAppearance` names of the four render appearances.
enum RenderAppearance {
    static func name(for appearance: SnapshotAppearance, contrast: DesignContrast) -> NSAppearance.Name {
        switch (appearance, contrast) {
        case (.dark, .standard): .darkAqua
        case (.light, .standard): .aqua
        case (.dark, .high): .accessibilityHighContrastDarkAqua
        case (.light, .high): .accessibilityHighContrastAqua
        }
    }
}

/// The offscreen decorations renders hide (DESIGN.md 5.4: the sidebar's scroll pocket and banner decoration draw a
/// hairline the live soft edge does not have) and put back afterwards, so a render never changes the window.
@MainActor
enum OffscreenDecorations {
    /// The classes hidden for a render.
    static let classes: Set<String> = ["_NSBannerDecorationView", "NSBannerView", "NSScrollPocket"]

    /// Hides every decoration under `root` that is shown and returns them.
    static func hide(in root: NSView) -> [NSView] {
        var hidden: [NSView] = []
        func walk(_ view: NSView) {
            if classes.contains(NSStringFromClass(type(of: view))), !view.isHidden {
                view.isHidden = true
                hidden.append(view)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return hidden
    }

    /// Shows `views` again.
    static func restore(_ views: [NSView]) {
        for view in views {
            view.isHidden = false
        }
    }
}

/// The background of a window whose frame the system draws as glass (an alert, `NSGlassContentFrameView`): the window
/// is not opaque and its background colour is clear, and the glass is a layer an offscreen snapshot leaves empty, so the
/// render would show the alert's text and buttons over nothing, white on white in dark. The render puts the window
/// background the system's glass shows over a plain desktop, the appearance's `windowBackgroundColor`, under the
/// window's own pixels.
@MainActor
enum GlassFrameBackground {
    /// Whether `window` draws no background of its own offscreen.
    static func isNeeded(by window: NSWindow) -> Bool {
        !window.isOpaque && window.backgroundColor.alphaComponent == 0
    }

    /// Fills `rep` with the window background of `appearance` and draws its pixels back over it.
    static func underpaint(_ rep: NSBitmapImageRep, appearance: NSAppearance) {
        guard let drawn = (rep.copy() as? NSBitmapImageRep)?.cgImage, let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let bounds = NSRect(origin: .zero, size: rep.size)
        appearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
        NSImage(cgImage: drawn, size: rep.size).draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension RenderPixels {
    /// The pixels of an 8-bit `image` as straight RGBA, or `nil` for a format renders never produce.
    static func pixels(of image: CGImage, scale: Int) -> RenderPixels? {
        guard image.bitsPerComponent == 8, let data = image.dataProvider?.data as Data? else {
            return nil
        }
        let layout = PixelLayout(image)
        guard let layout else {
            return nil
        }
        let raw = [UInt8](data)
        let width = image.width
        let height = image.height
        let stride = image.bytesPerRow
        let step = image.bitsPerPixel / 8
        guard height > 0, stride >= width * step, raw.count >= (height - 1) * stride + width * step else {
            return nil
        }
        if step == 4, layout.rgb == [0, 1, 2], layout.alpha == 3 {
            return RenderPixels(width: width, height: height, scale: scale, bytes: straightRGBA(raw, width: width, height: height, stride: stride, form: layout.alphaForm))
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let source = y * stride + x * step
                let target = (y * width + x) * 4
                let alpha = layout.alpha.map { raw[source + $0] } ?? 255
                for (channel, index) in layout.rgb.enumerated() {
                    let value = raw[source + index]
                    bytes[target + channel] =
                        layout.alphaForm == .premultiplied && alpha > 0 && alpha < 255 ? UInt8(min(255, (Double(value) * 255 / Double(alpha)).rounded())) : value
                }
                bytes[target + 3] = alpha
            }
        }
        return RenderPixels(width: width, height: height, scale: scale, bytes: bytes)
    }

    /// RGBA rows already in render order copied row by row, with only the partly transparent pixels of a premultiplied
    /// image divided by their alpha: a render is opaque almost everywhere, so this skips the per-channel work of the
    /// general path for nearly every pixel.
    private static func straightRGBA(_ raw: [UInt8], width: Int, height: Int, stride: Int, form: AlphaForm) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            bytes += raw[(y * stride)..<(y * stride + width * 4)]
        }
        guard form == .premultiplied else {
            return bytes
        }
        for alphaIndex in Swift.stride(from: 3, to: bytes.count, by: 4) where bytes[alphaIndex] > 0 && bytes[alphaIndex] < 255 {
            let alpha = Double(bytes[alphaIndex])
            for channel in (alphaIndex - 3)..<alphaIndex {
                bytes[channel] = UInt8(min(255, (Double(bytes[channel]) * 255 / alpha).rounded()))
            }
        }
        return bytes
    }
}

/// Where the colour channels of one pixel lie in an image's bytes.
private struct PixelLayout {
    /// The byte offsets of red, green and blue within a pixel.
    let rgb: [Int]
    /// The byte offset of alpha, or `nil` when the image has none.
    let alpha: Int?
    /// How the colour channels hold alpha.
    let alphaForm: AlphaForm

    /// The layout of `image`, or `nil` for a format renders never produce (16-bit channels, packed formats).
    init?(_ image: CGImage) {
        let little = image.byteOrderInfo == .order32Little
        switch (image.bitsPerPixel, image.alphaInfo) {
        case (24, .none):
            rgb = [0, 1, 2]
            alpha = nil
            alphaForm = .straight
        case (32, .last), (32, .premultipliedLast), (32, .noneSkipLast):
            rgb = little ? [3, 2, 1] : [0, 1, 2]
            alpha = image.alphaInfo == .noneSkipLast ? nil : (little ? 0 : 3)
            alphaForm = image.alphaInfo == .premultipliedLast ? .premultiplied : .straight
        case (32, .first), (32, .premultipliedFirst), (32, .noneSkipFirst):
            rgb = little ? [2, 1, 0] : [1, 2, 3]
            alpha = image.alphaInfo == .noneSkipFirst ? nil : (little ? 3 : 0)
            alphaForm = image.alphaInfo == .premultipliedFirst ? .premultiplied : .straight
        default:
            return nil
        }
    }
}

/// Whether a pixel's colour channels are multiplied by its alpha.
private enum AlphaForm {
    /// Straight: the channels are the colour.
    case straight
    /// Premultiplied: the channels are the colour times alpha.
    case premultiplied
}
