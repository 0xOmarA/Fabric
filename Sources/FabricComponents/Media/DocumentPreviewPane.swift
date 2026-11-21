package import AppKit

/// Holds Quick Look's own renderer and its fallback. The host clears the renderer's item as soon as the request changes.
package final class DocumentPreviewPane: NSView {
    /// The display phases of the currently selected document.
    nonisolated package enum Phase: Equatable, Sendable {
        /// Awaiting the file, with the progress indicator past its grace period.
        case loading(showProgress: Bool)
        /// The native renderer has the requested item.
        case ready
        /// The native renderer draws its empty preview.
        case unavailable
    }

    /// The view supplied by the system renderer.
    package let preview: NSView
    /// The waiting affordance, with a name from the host.
    package let progress = NSProgressIndicator()
    /// The current phase, independent of previous items.
    package private(set) var phase: Phase = .loading(showProgress: false)
    /// Whether the indicator should animate.
    private let reducesMotion: () -> Bool

    /// A renderer in the standard document window with an accessible waiting affordance.
    package init(preview: NSView, waiting: String, reducesMotion: @escaping () -> Bool) {
        self.preview = preview
        self.reducesMotion = reducesMotion
        super.init(frame: NativeMediaPreviewWindow.Kind.quickLook.frame)
        addSubview(preview)
        addSubview(progress)
        progress.style = .spinning
        progress.controlSize = .small
        progress.isIndeterminate = true
        progress.isDisplayedWhenStopped = true
        progress.setAccessibilityLabel(waiting)
        progress.identifier = NSUserInterfaceItemIdentifier("fabric.design.quick-look-progress")
        update(.loading(showProgress: false))
    }

    /// The component's native views are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// Updates the loading affordance and exposes the native preview when appropriate.
    package func update(_ phase: Phase) {
        self.phase = phase
        preview.isHidden = switch phase {
        case .loading: true
        case .ready, .unavailable: false
        }
        progress.isHidden = phase != .loading(showProgress: true)
        if progress.isHidden || reducesMotion() {
            progress.stopAnimation(nil)
        } else {
            progress.startAnimation(nil)
        }
    }

    /// Keep the system preview on the full rect and center the waiting mark.
    override package func layout() {
        super.layout()
        preview.frame = bounds
        let side = NativeMediaPreviewMetrics.progressSide
        progress.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }
}
