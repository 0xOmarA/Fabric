package import AppKit
package import SwiftUI

/// Embeds a native Settings control with its own interaction and a measured SwiftUI footprint.
///
/// The control sits inside a plain container (`NativeControlHost`), never as the representable's own view: SwiftUI lists
/// the cell of a control it hosts directly in place of the control, and a press on that cell answers an assistive client
/// AXError -25205, which VoiceOver says as a failed press, whether or not the control acted (K19: Settings › Keyboard
/// Shortcuts' recorders, measured 11-27 in the real window). Inside the container the control is the element a client
/// reaches, with its own role, actions and answer.
package struct NativeFormControl<Control: NSView>: NSViewRepresentable {
    /// A fixed measure when the placement supplies one.
    private let size: CGSize?
    /// Supplies the AppKit control and its retained behavior.
    private let make: () -> Control
    /// Applies the current form data.
    private let update: (Control) -> Void

    /// Uses the control supplied by the form and keeps it across draft updates.
    package init(size: CGSize? = nil, make: @escaping () -> Control, update: @escaping (Control) -> Void) {
        self.size = size
        self.make = make
        self.update = update
    }

    /// Creates the native control once for this placement, inside its container.
    package func makeNSView(context: Context) -> NativeControlHost<Control> { NativeControlHost(make()) }

    /// Updates the existing control when its form changes.
    package func updateNSView(_ host: NativeControlHost<Control>, context: Context) {
        update(host.control)
        host.invalidateIntrinsicContentSize()
    }

    /// Uses the measured form size or SwiftUI’s default proposal.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeControlHost<Control>, context: Context) -> CGSize? { size }
}

/// A hosted control whose size changes outside a form update (a recorder's title as it starts recording) says so through
/// this, so its container measures it again.
@MainActor
package protocol NativeControlSizing: AnyObject {
    /// Set by the container; the control calls it after its own size changed.
    var sizeChanged: (() -> Void)? { get set }
}

/// The plain view a `NativeFormControl` places in SwiftUI: it holds the control over its whole bounds and takes the
/// control's size, and is no accessibility element itself, so the control is the element an assistive client reaches.
package final class NativeControlHost<Control: NSView>: NSView {
    /// The hosted control.
    package let control: Control

    /// Holds `control` over the container's whole bounds.
    package init(_ control: Control) {
        self.control = control
        super.init(frame: control.frame)
        setAccessibilityElement(false)
        control.autoresizingMask = [.width, .height]
        control.frame = bounds
        addSubview(control)
        (control as? any NativeControlSizing)?.sizeChanged = remeasure()
    }

    /// Measures the container again when its control's size changed.
    private func remeasure() -> () -> Void {
        { [weak self] in self?.invalidateIntrinsicContentSize() }
    }

    /// Built in code only.
    package required init?(coder: NSCoder) { nil }

    /// The control's own size; a control whose size changes outside an update invalidates its container's.
    override package var intrinsicContentSize: NSSize { control.intrinsicContentSize }

    /// Keeps the control over the whole container.
    override package func layout() {
        super.layout()
        control.frame = bounds
    }
}

/// Keeps an application icon attached to the same Settings control as a sheet updates.
package final class CachedFormIconImageView<Key: Equatable>: NSImageView {
    /// The last icon the form requested.
    package private(set) var icon: Key?
    /// The measure for which the current image was loaded.
    private var side: CGFloat?

    /// A decorative icon beside the already spoken form heading.
    package init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Forms create the icon view in code.
    package required init?(coder: NSCoder) { nil }

    /// Reads the file icon only when its identity or displayed size changes.
    package func show(_ key: Key, side: CGFloat, load: () -> NSImage) {
        guard key != icon || side != self.side else { return }
        icon = key
        self.side = side
        image = load()
    }
}
