import AppKit
import FabricTestHarness
import Foundation

/// Windows and views that the harness's own tests render: each reproduces one thing an audit must catch (or must
/// let pass), so an audit that stops working fails its test instead of passing every render.
@MainActor
enum FixtureWindows {
    /// A window of `size` that is never ordered onto the screen, with its content view layer-backed: titled unless
    /// `styleMask` says otherwise (a borderless one holds a popover's content for a render).
    static func make(size: DesignSize = .standard, styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let content = NSView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
        content.wantsLayer = true
        window.contentView = content
        return window
    }

    /// A label at `frame` showing `text` in `colour` at 13 pt.
    static func label(_ text: String, frame: NSRect, colour: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.frame = frame
        field.font = NSFont.systemFont(ofSize: 13)
        field.textColor = colour
        return field
    }

    /// A layer-backed view filled with `colour`, resolved when the view draws.
    static func swatch(frame: NSRect, colour: NSColor) -> SwatchView {
        let view = SwatchView(frame: frame)
        view.wantsLayer = true
        view.fill = colour
        return view
    }

    /// `labelColor` as it resolves in Aqua, frozen into a plain colour: the dark-mode text bug, a colour captured once
    /// in the light appearance and drawn on after the window turned dark.
    static var labelColourCapturedInLight: NSColor {
        var captured = NSColor.black
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            captured = NSColor(cgColor: NSColor.labelColor.cgColor) ?? .black
        }
        return captured
    }
}

/// A layer-backed view whose layer is filled with a colour resolved in the view's own appearance each time AppKit
/// updates the layer, as a correct dynamic colour is.
final class SwatchView: NSView {
    var fill: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    /// Draws through `updateLayer`.
    override var wantsUpdateLayer: Bool { true }

    /// Sets the layer's colour in the current drawing appearance.
    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
    }
}
