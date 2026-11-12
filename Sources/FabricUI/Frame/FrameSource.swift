package import AppKit
internal import QuartzCore

/// Where a `FrameScheduler` gets its display refreshes (ES 1.8.3).
///
/// The production source is the window's display link; tests drive refreshes by hand with a source of their own,
/// so frames are counted rather than timed. A source calls the connected handler once per refresh while resumed and
/// never while paused.
package protocol FrameSource: AnyObject {
    /// Sets the handler called at each refresh; the scheduler connects itself once, at construction.
    func connect(_ handler: @escaping @MainActor () -> Void)
    /// Starts delivering refreshes.
    func resume()
    /// Stops delivering refreshes.
    func pause()
}

/// The display link of a window (`NSWindow.displayLink(target:selector:)`): refreshes at the rate of the screen the
/// window is on, follow the window across screens, and stop while paused, so an idle app runs no display link
/// (PERF-05).
///
/// The link belongs to the window, never to one of its views: a window's content view is replaced when the window takes
/// its content view controller, and the display link of a view that left its window never fires again.
///
/// ```swift
/// let source = DisplayLinkFrameSource(window: window)
/// let scheduler = FrameScheduler(source: source)
/// ```
package final class DisplayLinkFrameSource: FrameSource {
    /// The object the display link calls; it holds the handler, never the source, so the link's strong reference
    /// to its target keeps no cycle alive.
    private let target = DisplayLinkTarget()
    /// The link, created paused and added to the main run loop in the common modes (it keeps running during live
    /// resize and scroll tracking).
    private let link: CADisplayLink

    /// A paused source over `window`'s display link.
    package init(window: NSWindow) {
        link = window.displayLink(target: target, selector: #selector(DisplayLinkTarget.refresh(_:)))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
    }

    /// Sets the refresh handler.
    package func connect(_ handler: @escaping @MainActor () -> Void) {
        target.handler = handler
    }

    /// Unpauses the link.
    package func resume() {
        link.isPaused = false
    }

    /// Pauses the link.
    package func pause() {
        link.isPaused = true
    }

    /// Removes the link from the run loop when the source goes.
    isolated deinit {
        link.invalidate()
    }
}

/// The display link's target: forwards each refresh to the connected handler.
private final class DisplayLinkTarget: NSObject {
    /// The handler, once connected.
    var handler: (@MainActor () -> Void)?

    /// One refresh of the link.
    @objc func refresh(_ link: CADisplayLink) {
        handler?()
    }
}
