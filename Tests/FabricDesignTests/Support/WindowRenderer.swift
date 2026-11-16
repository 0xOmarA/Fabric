import AppKit
import CoreImage
import FabricJSON
import FabricTestHarness
import FabricTextLayout
import Foundation
import ImageIO
import QuartzCore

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

    /// Renders `window` as `request` says and writes the PNG and sidecar into `run`. A window whose content sizes it (a
    /// SwiftUI form in its `NSHostingController`, which fits the window to the form as it does on screen) renders at
    /// the size the form takes once settled, and the key it writes records that size, so a form's render never depends
    /// on whether its controller had resized the window yet.
    static func render(_ window: NSWindow, _ request: RenderRequest, into run: RenderRunFolder) throws(RenderFailure) -> RenderOutput {
        guard !window.isVisible else {
            throw .windowShown
        }
        RenderProcess.prepare()
        window.appearance = NSAppearance(named: RenderAppearance.name(for: request.key.appearance, contrast: request.key.contrast))
        let size = NSSize(width: request.key.size.width, height: request.key.size.height)
        if window.frame.size != size {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        }
        guard let frameView = FrameView.of(window), let contentView = window.contentView else {
            throw .noContent
        }
        OverlayScrollers.apply(in: frameView)
        settle(window, frameView)
        let key = try drawnKey(request.key, of: window)
        let liveEdges = WindowFacts.scrollEdges(of: window)
        let forced = WindowFacts.forceHard(liveEdges)
        defer { WindowFacts.restore(forced) }
        settle(window, frameView)
        let hidden = OffscreenDecorations.hide(in: frameView)
        defer { OffscreenDecorations.restore(hidden) }
        let dark = key.appearance == .dark
        let toolbar: ToolbarKind = window.toolbarStyle == .preference ? .preferencePanes : .standard
        let passes = try GlassEmulation.render(frameView: frameView, contentView: contentView, toolbar: toolbar, dark: dark, scale: scale)
        if GlassFrameBackground.isNeeded(by: window) {
            GlassFrameBackground.underpaint(passes.plain, appearance: window.effectiveAppearance)
            GlassFrameBackground.underpaint(passes.critic, appearance: window.effectiveAppearance)
        }
        if window.styleMask.contains(.titled) {
            // A borderless window (the composer's suggestions panel, a popover's content) draws its own shape.
            WindowCorners.clear(passes.critic, radius: windowCorner)
        }
        guard let srgb = passes.critic.converting(to: .sRGB, renderingIntent: .default),
            let plain = passes.plain.converting(to: .sRGB, renderingIntent: .default)?.cgImage
        else {
            throw .conversion
        }
        let snapshot = ViewSnapshotter.snapshot(of: window)
        let drawnText = DrawnTextReader.texts(of: window)
        let accessibility = RenderAccessibility.findings(of: window, render: key)
        let edges = liveEdges.map { edge in
            let index = snapshot.index(of: edge.view)
            let region = edge.view.identifier.flatMap { DesignRegion(identifier: $0.rawValue) }
                ?? index.flatMap { id in snapshot.views.indices.contains(id) ? snapshot.views[id].region : nil }
            return SidecarScrollEdge(view: index, region: region, accessory: edge.accessory, style: edge.style)
        }
        let sidecar = RenderSidecar(
            render: key, set: request.set, scale: scale, displayOptions: request.displayOptions, transcriptTextSize: request.transcriptTextSize,
            media: request.media, views: snapshot.views, menus: ViewSnapshotter.menus(request.menus), initialKeyView: snapshot.initialKeyView,
            keyState: request.keyState, scrollEdges: edges, field: WindowFacts.field(of: window), toolbarTints: WindowFacts.toolbarTints(of: window),
            drawnText: drawnText)
        let png = key.pngURL(in: run.url)
        let sidecarURL = key.sidecarURL(in: run.url)
        guard let data = srgb.representation(using: .png, properties: [:]) else {
            throw .encoding
        }
        do {
            try FileManager.default.createDirectory(at: png.deletingLastPathComponent(), withIntermediateDirectories: true)
            /* The sidecar first: a suite sharing the run folder (several shards' processes side by side) that lists
               the PNGs of a surface finds each one's sidecar already there. */
            try Data(sidecar.jsonValue().encoded()).write(to: sidecarURL, options: .atomic)
            try data.write(to: png, options: .atomic)
        } catch {
            throw .write(png.path, "\(error)")
        }
        guard !window.isVisible else {
            throw .windowShown
        }
        guard PNGPixels.isSRGB(png), let pixels = PNGPixels.pixels(of: plain, scale: scale), let critic = srgb.cgImage.flatMap({ PNGPixels.pixels(of: $0, scale: scale) })
        else {
            throw .unreadable(png.path)
        }
        return RenderOutput(png: png, sidecarURL: sidecarURL, sidecar: sidecar, pixels: pixels, criticPixels: critic, accessibility: accessibility)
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

    /// The window corner the critic pass clips to: the compact toolbar's 20 pt (DESIGN.md 2.12 SM52, 5.4's artefacts).
    static let windowCorner: CGFloat = 20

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
    /// Whether the window is drawn as the key window (set I draws it not key).
    let keyState: DesignKeyState

    /// A request for `key` of `set` with standard options (Increase Contrast for a high-contrast key, set C's), the
    /// default text size, media loaded, no menus and the window key.
    init(
        key: RenderKey, set: RenderSet = .a, displayOptions: DesignDisplayOptions? = nil, transcriptTextSize: Double = 15, media: MediaReadiness = .ready,
        menus: [NSMenu] = [], keyState: DesignKeyState = .key
    ) {
        self.key = key
        self.set = set
        self.displayOptions = displayOptions ?? Self.options(for: key)
        self.transcriptTextSize = transcriptTextSize
        self.media = media
        self.menus = menus
        self.keyState = keyState
    }
}

extension RenderRequest {
    /// The options a request for `key` takes unless it names its own: Increase Contrast on for a high-contrast key, as
    /// set C injects it with the high-contrast appearance names (DESIGN.md 5.3), every other flag off.
    static func options(for key: RenderKey) -> DesignDisplayOptions {
        DesignDisplayOptions(
            reduceTransparency: .off, increaseContrast: key.contrast == .high ? .on : .off, reduceMotion: .off, differentiateWithoutColour: .off)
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
    /// The plain pass's pixels, what AppKit drew before the critic pass's corrections: the pixel audits read these
    /// (DESIGN.md 5.4 step 5).
    let pixels: RenderPixels
    /// The critic pass's pixels, what the PNG holds: glass emulated, the window drawn active, the corners clipped.
    let criticPixels: RenderPixels
    /// What the accessibility audit found in the live window at the render (`RenderAccessibility`), which a sidecar
    /// cannot hold: the tree AppKit builds, tooltips and whether the field is exposed.
    let accessibility: [DesignFinding]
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

/// The process-wide settings renders need, set once before the first scene composes its app (DESIGN.md 5.2, 5.4): font
/// smoothing off and the `en_US` locale in the volatile argument domain (unless the process took a locale of its own
/// there first, as set G's locale child does, `LocaleChild`), so nothing is written to preferences, UTC as
/// the process's time zone, so every time a render shows is the corpus's own and never this Mac's zone, and Fabric's
/// Lato faces registered for the process (`Typeface`, principle 19) before any view measures text.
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

/// Reading a written PNG back as sRGB pixels, so the sampler sees exactly the file.
enum PNGPixels {
    /// The pixels of the PNG at `url` as straight RGBA, or `nil` when it cannot be read or is not tagged sRGB.
    static func read(_ url: URL, scale: Int) -> RenderPixels? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil), isSRGB(url) else {
            return nil
        }
        return pixels(of: image, scale: scale)
    }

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
