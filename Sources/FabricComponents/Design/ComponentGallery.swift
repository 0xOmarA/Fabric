package import AppKit
internal import CoreImage

/// The component gallery's four display environments. Pass high contrast explicitly for custom drawing.
nonisolated package enum ComponentGalleryAppearance: CaseIterable, Equatable, Sendable {
    /// Default light.
    case light
    /// Default dark.
    case dark
    /// Light with increased contrast.
    case increasedLight
    /// Dark with increased contrast.
    case increasedDark

    /// The native appearance AppKit applies to an offscreen view, including increased contrast.
    package var appearance: NSAppearance.Name {
        switch self {
        case .light: .aqua
        case .dark: .darkAqua
        case .increasedLight: .accessibilityHighContrastAqua
        case .increasedDark: .accessibilityHighContrastDarkAqua
        }
    }

    /// The contrast flag to inject into the component's own colour resolution.
    package var increasedContrast: Bool {
        self == .increasedLight || self == .increasedDark
    }
}

/// An offscreen case renders the same view and intrinsic geometry a screen embeds.
@MainActor
package enum ComponentGallery {
    /// Offscreen renders use the reference capture's scale.
    private static let scale: CGFloat = 2
    /// The CPU renders transparent pixels without a visible display or a GPU context.
    private nonisolated static let blankContext = CIContext(
        options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .useSoftwareRenderer: true])

    /// A transparent, colour-tagged bitmap at prescribed pixel dimensions.
    nonisolated package static func blankBitmap(pixelsWide: Int, pixelsHigh: Int) -> NSBitmapImageRep? {
        guard pixelsWide > 0, pixelsHigh > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        guard let pixels = blankContext.createCGImage(clear, from: clear.extent, format: .RGBA8, colorSpace: srgb) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: pixels)
    }

    /// Renders a component at the requested geometry and returns readable pixels. The view never joins a window.
    package static func bitmap(
        size: CGSize, appearance: ComponentGalleryAppearance, makeView: (ComponentGalleryAppearance) -> NSView
    ) -> NSBitmapImageRep? {
        guard let native = NSAppearance(named: appearance.appearance), size.width > 0, size.height > 0 else {
            return nil
        }
        let view = makeView(appearance)
        view.appearance = native
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard let bitmap = blankBitmap(pixelsWide: width, pixelsHigh: height) else {
            return nil
        }
        bitmap.size = size
        native.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        return bitmap
    }
}
