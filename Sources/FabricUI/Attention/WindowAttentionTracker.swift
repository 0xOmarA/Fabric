package import AppKit
package import FabricCore

/// Follows the main window's attention state for the publisher (ES 1.8.12): the window is attended only while the
/// app is active, the window is key, some part of it is visible on screen, and it is not miniaturised.
///
/// It observes the application's activation and the window's key, occlusion and miniaturisation notifications and
/// reports each change of the combined state once.
///
/// ```swift
/// let tracker = WindowAttentionTracker(window: window) { publisher.windowChanged($0) }
/// publisher.windowChanged(tracker.current)
/// ```
package final class WindowAttentionTracker: NSObject {
    /// The window followed.
    private weak var window: NSWindow?
    /// The application whose activation counts.
    private let application: NSApplication
    /// Where changes go.
    private let onChange: (WindowAttention) -> Void
    /// The state last reported.
    package private(set) var current: WindowAttention

    /// A tracker of `window` in `application`, reporting each change to `onChange`.
    package init(window: NSWindow, application: NSApplication = .shared, onChange: @escaping (WindowAttention) -> Void) {
        self.window = window
        self.application = application
        self.onChange = onChange
        current = WindowAttention(WindowFacts(window: window, application: application))
        super.init()
        let center = NotificationCenter.default
        let selector = #selector(stateMayHaveChanged(_:))
        center.addObserver(self, selector: selector, name: NSApplication.didBecomeActiveNotification, object: application)
        center.addObserver(self, selector: selector, name: NSApplication.didResignActiveNotification, object: application)
        for name in [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ] {
            center.addObserver(self, selector: selector, name: name, object: window)
        }
    }

    /// Re-reads the window and reports a change.
    @objc private func stateMayHaveChanged(_ notification: Notification) {
        guard let window else {
            return
        }
        let next = WindowAttention(WindowFacts(window: window, application: application))
        guard next != current else {
            return
        }
        current = next
        onChange(next)
    }

    /// Stops observing when the tracker goes.
    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

/// The four window facts the attention state is made of, read from AppKit or given by a test.
nonisolated package struct WindowFacts: Sendable, Equatable {
    /// Whether the application is active.
    package let application: AttentionApplicationActivity
    /// Whether the window is key.
    package let key: KeyStatus
    /// Whether some part of the window is visible on screen.
    package let occlusion: AttentionWindowVisibility
    /// Whether the window is in the Dock.
    package let miniaturisation: Miniaturisation

    /// Facts from their parts.
    package init(application: AttentionApplicationActivity, key: KeyStatus, occlusion: AttentionWindowVisibility, miniaturisation: Miniaturisation) {
        self.application = application
        self.key = key
        self.occlusion = occlusion
        self.miniaturisation = miniaturisation
    }

    /// The facts of `window` in `application` now.
    @MainActor package init(window: NSWindow, application: NSApplication) {
        self.application = application.isActive ? .active : .inactive
        key = window.isKeyWindow ? .key : .notKey
        occlusion = window.occlusionState.contains(.visible) ? .visible : .occluded
        miniaturisation = window.isMiniaturized ? .miniaturised : .onScreen
    }
}

/// The window attention of a set of window facts.
extension WindowAttention {
    /// Attended only when every fact allows it (PN 1.11.3).
    package init(_ facts: WindowFacts) {
        switch (facts.application, facts.key, facts.occlusion, facts.miniaturisation) {
        case (.active, .key, .visible, .onScreen): self = .keyAndVisible
        case (.inactive, _, _, _), (_, .notKey, _, _), (_, _, .occluded, _), (_, _, _, .miniaturised): self = .notAttended
        }
    }
}

/// Whether the application is the active one.
nonisolated package enum AttentionApplicationActivity: Sendable, Equatable {
    /// Active.
    case active
    /// Another application is active.
    case inactive
}

/// Whether the window is key.
nonisolated package enum KeyStatus: Sendable, Equatable {
    /// It receives keyboard events.
    case key
    /// Another window does.
    case notKey
}

/// Whether some part of the window is on screen.
nonisolated package enum AttentionWindowVisibility: Sendable, Equatable {
    /// At least part of it is visible.
    case visible
    /// Fully covered, off screen, or on another Space.
    case occluded
}

/// Whether the window is miniaturised.
nonisolated package enum Miniaturisation: Sendable, Equatable {
    /// On screen.
    case onScreen
    /// In the Dock.
    case miniaturised
}
