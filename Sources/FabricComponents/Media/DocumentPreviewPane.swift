package import AppKit

/// Holds Quick Look's own renderer and its fallback. The host clears the renderer's item as soon as the request changes.
package final class DocumentPreviewPane: ProgrammaticView {
    /// The display phases of the currently selected document.
    nonisolated package enum Phase: Equatable, Sendable {
        /// Awaiting the file, with the progress indicator past its grace period.
        case loading(showProgress: Bool)
        /// The native renderer has the requested item.
        case ready
        /// The file could not be opened.
        case unavailable
    }

    /// The view supplied by the system renderer.
    package let preview: NSView
    /// The waiting affordance, with a name from the host.
    package let progressBar = MediaViewerProgressBar()
    private let loadingTitle: NSTextField
    /// The current phase, independent of previous items.
    package private(set) var phase: Phase = .loading(showProgress: false)
    /// Whether the indicator should animate.
    private let reducesMotion: () -> Bool
    /// The available explanation and recovery for the current file.
    private var failure: NSView?

    /// A renderer in the standard document window with an accessible waiting affordance.
    package init(preview: NSView, waiting: String, reducesMotion: @escaping () -> Bool) {
        self.preview = preview
        self.reducesMotion = reducesMotion
        loadingTitle = NSTextField(labelWithString: waiting)
        super.init(frame: NativeMediaPreviewWindow.Kind.quickLook.frame)
        addSubview(preview)
        addSubview(progressBar)
        addSubview(loadingTitle)
        loadingTitle.alignment = .center
        loadingTitle.textColor = .secondaryLabelColor
        loadingTitle.setAccessibilityElement(false)
        loadingTitle.cell?.setAccessibilityElement(false)
        progressBar.setAccessibilityLabel(waiting)
        progressBar.identifier = NSUserInterfaceItemIdentifier("fabric.design.quick-look-progress")
        update(.loading(showProgress: false))
    }

    /// Updates the loading affordance and exposes the native preview when appropriate.
    package func update(_ phase: Phase) {
        if phase != .unavailable {
            failure?.removeFromSuperview()
            failure = nil
        }
        self.phase = phase
        preview.isHidden = switch phase {
        case .loading: true
        case .ready: false
        case .unavailable: failure != nil
        }
        progressBar.isHidden = phase != .loading(showProgress: true)
        loadingTitle.isHidden = progressBar.isHidden
        if progressBar.isHidden { progressBar.progress = nil }
        progressBar.reducesMotion = reducesMotion()
    }

    /// Replaces the native renderer with an explanation and action in this window.
    package func showFailure(_ content: NSView) {
        failure?.removeFromSuperview()
        failure = content
        content.frame = bounds
        addSubview(content)
        update(.unavailable)
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Keep the system preview full size, including after a slow request.
    override package func layout() {
        super.layout()
        preview.frame = bounds
        failure?.frame = bounds
        let width = min(bounds.width, MediaViewerMetrics.loadingBarWidth)
        let gap = MediaViewerMetrics.loadingLabelGap
        let height = loadingTitle.fittingSize.height
        let y = floor(bounds.midY + (gap + MediaViewerMetrics.barHeight - height) / 2)
        loadingTitle.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
        progressBar.frame = CGRect(x: floor(bounds.midX - width / 2), y: loadingTitle.frame.minY - gap - MediaViewerMetrics.barHeight,
            width: width, height: MediaViewerMetrics.barHeight)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            progressBar.apply(track: .tertiaryLabelColor, fill: .labelColor)
        }
    }
}
