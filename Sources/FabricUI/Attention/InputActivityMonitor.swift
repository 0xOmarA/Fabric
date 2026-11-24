package import AppKit

/// Reports input events in Fabric's own windows to the attention publisher (ES 1.8.12): an `NSEvent` local monitor,
/// never a global one, so it needs no permission and sees nothing outside the app.
///
/// Input elsewhere in the session is not this monitor's job: every attention consumer refreshes the input instant
/// from the system-wide idle source when it evaluates (PN 1.3.6). The monitor passes every event on unchanged.
///
/// ```swift
/// let monitor = InputActivityMonitor { _ in publisher.recordInput() }
/// monitor.start()
/// ```
package final class InputActivityMonitor {
    /// The event kinds that count as input: keys, clicks, scrolling, pointer movement and trackpad gestures.
    package static let inputEvents: NSEvent.EventTypeMask = [
        .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .mouseMoved,
        .leftMouseDragged, .magnify, .swipe, .rotate, .gesture,
    ]

    /// Called with each input event.
    private let onInput: @MainActor (NSEvent) -> Void
    /// The installed monitor.
    private var monitor = InstalledMonitor.none

    /// A stopped monitor reporting to `onInput`.
    package init(onInput: @escaping @MainActor (NSEvent) -> Void) {
        self.onInput = onInput
    }

    /// Installs the local monitor; a second call changes nothing.
    package func start() {
        guard case .none = monitor else {
            return
        }
        let onInput = onInput
        let token = NSEvent.addLocalMonitorForEvents(matching: Self.inputEvents) { event in
            MainActor.assumeIsolated {
                onInput(event)
            }
            return event
        }
        monitor = token.map(InstalledMonitor.installed) ?? .none
    }

    /// Removes the monitor.
    package func stop() {
        guard case .installed(let token) = monitor else {
            return
        }
        NSEvent.removeMonitor(token)
        monitor = .none
    }

    /// Removes the monitor when the owner goes.
    isolated deinit {
        stop()
    }
}

/// Whether a monitor is installed.
nonisolated private enum InstalledMonitor {
    /// None.
    case none
    /// This one, as AppKit returned it.
    case installed(Any)
}
