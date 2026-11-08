package import AppKit
internal import Observation

/// Follows a form model for an AppKit form: `apply` reads the model's observed state and draws it. When what it read
/// changes, the follower marks `host` as needing a constraint update, and the window's next update pass (the run loop's,
/// or a render's `layoutIfNeeded`) calls `update()`, which applies again: one application per pass, after the model's
/// change is complete, with no timer and no task of its own.
///
/// ```swift
/// follower = FormFollower(host: view) { [weak self] in self?.show(model.state) }
/// // in the controller's updateViewConstraints():
/// follower.update()
/// ```
@MainActor
package final class FormFollower {
    /// The view whose constraint pass applies the model.
    private weak var host: NSView?
    /// Reads the model and draws what it read.
    private let apply: @MainActor () -> Void
    /// Whether what was read changed since the last application.
    package private(set) var isStale = true

    /// A follower drawing with `apply` in `host`'s constraint passes.
    package init(host: NSView, apply: @escaping @MainActor () -> Void) {
        self.host = host
        self.apply = apply
    }

    /// Applies when the model changed since the last application (and the first time).
    package func update() {
        guard isStale else {
            return
        }
        isStale = false
        withObservationTracking {
            apply()
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.invalidate()
            }
        }
    }

    /// The model changed: the next pass applies.
    private func invalidate() {
        isStale = true
        host?.needsUpdateConstraints = true
        host?.needsLayout = true
    }
}
