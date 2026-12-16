package import AppKit
internal import FabricComponents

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
    package static let scale = 2

    private enum DrawingError: Error { case noPixels }

    package static func blankBitmap(size: CGSize) throws -> NSBitmapImageRep {
        let width = Int((size.width * CGFloat(scale)).rounded(.up))
        let height = Int((size.height * CGFloat(scale)).rounded(.up))
        guard let bitmap = FabricComponents.Bitmap.transparent(pixelsWide: width, pixelsHigh: height) else {
            throw DrawingError.noPixels
        }
        bitmap.size = size
        return bitmap
    }

    /// Existing views keep their geometry and appearance. Account for AppKit's offscreen label and glass behavior.
    package static func bitmap(of view: NSView) throws -> NSBitmapImageRep {
        let bitmap = try blankBitmap(size: view.bounds.size)
        OffscreenLabels.prepareForCaching(view)
        prepareGlass(in: view)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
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
        guard let bitmap = try? blankBitmap(size: size) else { return nil }
        native.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        return bitmap
    }

    // Vibrancy makes labelColor opaque on live glass. Offscreen AppKit otherwise keeps its alpha.
    private static func prepareGlass(in view: NSView, onGlass: Bool = false) {
        let glass = onGlass || view is NSGlassEffectView
        if glass {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                let opaque = NSColor.labelColor.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? .labelColor
                switch view {
                case let button as NSButton where button.contentTintColor == .labelColor: button.contentTintColor = opaque
                case let image as NSImageView where image.contentTintColor == .labelColor: image.contentTintColor = opaque
                case let field as NSTextField where field.textColor == .labelColor: field.textColor = opaque
                default: break
                }
            }
        }
        for child in view.subviews {
            prepareGlass(in: child, onGlass: glass)
        }
    }
}
