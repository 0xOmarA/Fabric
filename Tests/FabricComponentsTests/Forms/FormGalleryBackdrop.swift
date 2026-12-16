import AppKit
import FabricComponents
import FabricTestViews

/// Draws transparent form components over the window colour for inspection in the gallery.
@MainActor
enum FormGalleryBackdrop {
    /// Paints the supplied layer with the native window palette in the gallery's appearance.
    static func show(behind view: NSView, appearance: ComponentGalleryAppearance) {
        guard let native = NSAppearance(named: appearance.appearance) else { return }
        view.wantsLayer = true
        native.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}
