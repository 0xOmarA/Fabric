package import AppKit
package import SwiftUI

/// Embeds a native Settings control with its own interaction and a measured SwiftUI footprint.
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

    /// Creates the native control once for this placement.
    package func makeNSView(context: Context) -> Control { make() }

    /// Updates the existing control when its form changes.
    package func updateNSView(_ view: Control, context: Context) { update(view) }

    /// Uses the measured form size or SwiftUI’s default proposal.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? { size }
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
