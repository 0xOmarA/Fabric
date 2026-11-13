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
    /// The fill.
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

/// A view class no list names: what a surface package's own drawing would look like to `CustomViewAudit`.
final class UnlistedFixtureView: NSView {}

/// A view class the test registers in a package list with a reason.
final class RegisteredFixtureView: NSView {}

/// A stand-in for a message bubble that animates its arrival: with Reduce Motion off it rises and fades in, with it on
/// it only fades (DESIGN.md 2.10), unless it is the faulty variant, which ignores Reduce Motion.
final class ArrivingBubbleFixture: NSView {
    /// Whether the fixture follows the Reduce Motion rule.
    let behaviour: MotionBehaviour

    /// A layer-backed fixture at `frame`.
    init(frame: NSRect, behaviour: MotionBehaviour) {
        self.behaviour = behaviour
        super.init(frame: frame)
        wantsLayer = true
    }

    /// Fixtures are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Plays the arrival with Reduce Motion `reduceMotion`.
    func arrive(reduceMotion: DisplayFlag) {
        guard let layer else {
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.15
        layer.add(fade, forKey: "arrive.fade")
        guard reduceMotion == .off || behaviour == .ignoresReduceMotion else {
            return
        }
        let rise = CASpringAnimation(keyPath: "position.y")
        rise.fromValue = layer.position.y - 12
        rise.toValue = layer.position.y
        rise.stiffness = 300
        rise.damping = 25
        layer.add(rise, forKey: "arrive.rise")
    }
}

/// A stand-in for the typing bubble's three dots: with Reduce Motion off they pulse, with it on they hold still.
final class TypingDotsFixture: NSView {
    /// Whether the fixture follows the Reduce Motion rule.
    let behaviour: MotionBehaviour

    /// A layer-backed fixture at `frame` with three dot layers.
    init(frame: NSRect, behaviour: MotionBehaviour) {
        self.behaviour = behaviour
        super.init(frame: frame)
        wantsLayer = true
        for index in 0..<3 {
            let dot = CALayer()
            dot.name = "dot\(index)"
            dot.frame = CGRect(x: 8 + CGFloat(index) * 12, y: 8, width: 8, height: 8)
            dot.cornerRadius = 4
            layer?.addSublayer(dot)
        }
    }

    /// Fixtures are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Starts the dots with Reduce Motion `reduceMotion`.
    func start(reduceMotion: DisplayFlag) {
        for dot in layer?.sublayers ?? [] {
            guard reduceMotion == .off || behaviour == .ignoresReduceMotion else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                dot.opacity = 0.6
                CATransaction.commit()
                continue
            }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.35
            pulse.toValue = 1
            pulse.duration = 1.2
            pulse.repeatCount = .infinity
            dot.add(pulse, forKey: "typing.pulse")
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.85
            scale.toValue = 1
            scale.duration = 1.2
            scale.repeatCount = .infinity
            dot.add(scale, forKey: "typing.scale")
        }
    }
}

/// Whether a motion fixture follows Reduce Motion.
enum MotionBehaviour {
    /// It follows DESIGN.md 2.10.
    case followsReduceMotion
    /// It animates as if Reduce Motion were off: the defect the recorder must see.
    case ignoresReduceMotion
}
