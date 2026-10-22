import AppKit
import CoreImage
import FabricJSON
import FabricTestHarness
import Foundation
import ImageIO

/// Renders a window offscreen into an sRGB PNG at 2x with its sidecar (DESIGN.md 5.4 steps 4 to 7): it sets the
/// window's appearance and size explicitly, lays it out, renders the frame view (`contentView.superview`, so the
/// titlebar and toolbar are included) with `cacheDisplay(in:to:)`, applies the known offscreen artefact corrections,
/// converts the bitmap to sRGB and writes `<run>/<surface>/<state>.<appearance>.<contrast>.<size>[.<variant>].png`
/// and the sidecar JSON beside it.
///
/// No window is ever ordered onto the screen and nothing reads the screen: a render of a window that is visible fails
/// before and after drawing, and the pixels come only from the window's own views.
@MainActor
enum WindowRenderer {
    /// The pixels per point of every render.
    static let scale = 2

    /// Renders `window` as `request` says and writes the PNG and sidecar into `run`.
    static func render(_ window: NSWindow, _ request: RenderRequest, into run: RenderRunFolder) throws(RenderFailure) -> RenderOutput {
        guard !window.isVisible else {
            throw .windowShown
        }
        RenderProcess.prepare()
        let key = request.key
        window.appearance = NSAppearance(named: RenderAppearance.name(for: key.appearance, contrast: key.contrast))
        let size = NSSize(width: key.size.width, height: key.size.height)
        if window.frame.size != size {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        }
        guard let frameView = FrameView.of(window), let contentView = window.contentView else {
            throw .noContent
        }
        settle(window, frameView)
        let hidden = OffscreenDecorations.hide(in: frameView)
        defer { OffscreenDecorations.restore(hidden) }
        let dark = key.appearance == .dark
        let toolbar: ToolbarKind = window.toolbarStyle == .preference ? .preferencePanes : .standard
        let final = try GlassEmulation.render(frameView: frameView, contentView: contentView, toolbar: toolbar, dark: dark, scale: scale)
        WindowCorners.clear(final, radius: 15)
        guard let srgb = final.converting(to: .sRGB, renderingIntent: .default) else {
            throw .conversion
        }
        let snapshot = ViewSnapshotter.snapshot(of: window)
        let sidecar = RenderSidecar(
            render: key, set: request.set, scale: scale, displayOptions: request.displayOptions, transcriptTextSize: request.transcriptTextSize,
            media: request.media, views: snapshot.views, menus: ViewSnapshotter.menus(request.menus), initialKeyView: snapshot.initialKeyView)
        let png = key.pngURL(in: run.url)
        let sidecarURL = key.sidecarURL(in: run.url)
        guard let data = srgb.representation(using: .png, properties: [:]) else {
            throw .encoding
        }
        do {
            try FileManager.default.createDirectory(at: png.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: png, options: .atomic)
            try Data(sidecar.jsonValue().encoded()).write(to: sidecarURL, options: .atomic)
        } catch {
            throw .write(png.path, "\(error)")
        }
        guard !window.isVisible else {
            throw .windowShown
        }
        guard let pixels = PNGPixels.read(png, scale: scale) else {
            throw .unreadable(png.path)
        }
        return RenderOutput(png: png, sidecarURL: sidecarURL, sidecar: sidecar, pixels: pixels)
    }

    /// Lays the window out and displays what changed, so the views the snapshot reads have their final frames.
    static func settle(_ window: NSWindow, _ frameView: NSView) {
        window.layoutIfNeeded()
        frameView.layoutSubtreeIfNeeded()
        frameView.displayIfNeeded()
    }

    /// A bitmap of `view` at the window's backing scale in the colour space AppKit caches it in (the display's),
    /// before any conversion; it fails unless that scale is `scale`, since every token is checked at 2x.
    static func snapshot(_ view: NSView, scale: Int) throws(RenderFailure) -> NSBitmapImageRep {
        guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw .snapshot
        }
        let wide = Int(view.bounds.width.rounded()) * scale
        guard cached.pixelsWide == wide else {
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
    /// The set that asked for it.
    let set: RenderSet
    /// The display options injected into Fabric's drawing.
    let displayOptions: DesignDisplayOptions
    /// The transcript text size.
    let transcriptTextSize: Double
    /// Whether the media had loaded.
    let media: MediaReadiness
    /// The menus the surface offers, read into the sidecar.
    let menus: [NSMenu]

    /// A request for `key` of `set` with standard options, the default text size, media loaded and no menus.
    init(
        key: RenderKey, set: RenderSet = .a, displayOptions: DesignDisplayOptions = .standard, transcriptTextSize: Double = 13, media: MediaReadiness = .ready,
        menus: [NSMenu] = []
    ) {
        self.key = key
        self.set = set
        self.displayOptions = displayOptions
        self.transcriptTextSize = transcriptTextSize
        self.media = media
        self.menus = menus
    }
}

/// What a render wrote.
struct RenderOutput {
    /// The PNG.
    let png: URL
    /// The sidecar's file.
    let sidecarURL: URL
    /// The sidecar.
    let sidecar: RenderSidecar
    /// The PNG's pixels, read back from the file.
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
    /// The written PNG could not be read back.
    case unreadable(String)
}

/// The process-wide settings renders need, set once (DESIGN.md 5.4: font smoothing off, in the volatile argument
/// domain so nothing is written to preferences).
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
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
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

/// The `NSAppearance` names of the four render appearances.
enum RenderAppearance {
    /// The appearance name for `appearance` at `contrast`.
    static func name(for appearance: DesignAppearance, contrast: DesignContrast) -> NSAppearance.Name {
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

/// The window's rounded corners, which the window server masks on screen and `cacheDisplay` does not (15 pt
/// [M 09, 45a]).
@MainActor
enum WindowCorners {
    /// Clears everything of `rep` outside a rounded rectangle of `radius` points.
    static func clear(_ rep: NSBitmapImageRep, radius: CGFloat) {
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let bounds = NSRect(origin: .zero, size: rep.size)
        let outside = NSBezierPath(rect: bounds)
        outside.append(NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).reversed)
        context.compositingOperation = .clear
        outside.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Reading a written PNG back as sRGB pixels, so the sampler sees exactly the file.
enum PNGPixels {
    /// The pixels of the PNG at `url` as straight RGBA, or `nil` when it cannot be read or is not tagged sRGB.
    static func read(_ url: URL, scale: Int) -> RenderPixels? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            isSRGB(url), image.bitsPerComponent == 8, let data = image.dataProvider?.data as Data?
        else {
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
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let source = y * stride + x * step
                let target = (y * width + x) * 4
                guard source + step <= raw.count else {
                    return nil
                }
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

    /// Whether the PNG at `url` is tagged with the sRGB colour space: its colour space is sRGB, or its embedded
    /// profile is the sRGB IEC61966-2.1 profile.
    static func isSRGB(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return false
        }
        if colourSpaceName(of: url) == (CGColorSpace.sRGB as String) {
            return true
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (properties?[kCGImagePropertyProfileName] as? String)?.contains("sRGB") ?? false
    }

    /// The name of the colour space the PNG at `url` is tagged with, or `nil`.
    static func colourSpaceName(of url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return image.colorSpace?.name as String?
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
