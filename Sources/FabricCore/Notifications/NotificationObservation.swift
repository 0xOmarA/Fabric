package import Foundation

/// How a `NotificationObservation` hands a notification to its handler.
nonisolated package enum NotificationDelivery: Sendable, Equatable {
    /// Synchronously, inside the post, as a selector observer is called: for notifications AppKit posts on the main
    /// thread (a view's bounds, a window's key and occlusion state, the application's activation), whose handler must
    /// run before the post returns.
    case duringPost
    /// On the main queue after the post: for notifications posted on any thread (the time zone, the locale, the day,
    /// the workspace's accessibility options).
    case mainQueue
}

/// A shared registration with a `NotificationCenter` for views and presentation models (backbone 3.7, lint L23,
/// CR-W13-41): every observer is a synchronous handler on the main actor that applies a change of the system's state
/// to a model or a view. No task waits on a notification, so a manual clock has nothing to account for; the
/// registrations stay in this file, which the L23 allowlist names, instead of spreading raw callbacks.
///
/// The observation ends when it is released or cancelled, so an owner that keeps it as a property stops observing
/// with itself.
///
/// ```swift
/// observation = NotificationObservation(
///     center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost
/// ) { [weak self] in self?.scrolled() }
/// ```
@MainActor
package final class NotificationObservation {
    /// The center observed.
    private let center: NotificationCenter
    /// The registrations to remove.
    private var registrations: [Registration] = []

    /// Observes each of `names` posted by `object` (any poster when absent) on `center`, calling `handler` as
    /// `delivery` says.
    package init(
        center: NotificationCenter, names: [Notification.Name], object: AnyObject?, delivery: NotificationDelivery,
        handler: @escaping @MainActor () -> Void
    ) {
        self.center = center
        for name in names {
            switch delivery {
            case .duringPost:
                let trampoline = NotificationTrampoline { _ in handler() }
                center.addObserver(trampoline, selector: #selector(NotificationTrampoline.posted(_:)), name: name, object: object)
                registrations.append(.selector(trampoline))
            case .mainQueue:
                let token = center.addObserver(forName: name, object: object, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        handler()
                    }
                }
                registrations.append(.block(token))
            }
        }
    }

    /// Observes each of `names` posted by any poster on `center`, calling `posted` inside each post with the post's object
    /// (the menu whose tracking began, for one): for notifications AppKit posts on the main thread.
    package init(center: NotificationCenter, duringPostOf names: [Notification.Name], posted: @escaping @MainActor (AnyObject?) -> Void) {
        self.center = center
        for name in names {
            let trampoline = NotificationTrampoline(handler: posted)
            center.addObserver(trampoline, selector: #selector(NotificationTrampoline.posted(_:)), name: name, object: nil)
            registrations.append(.selector(trampoline))
        }
    }

    /// Stops observing; later posts call nothing.
    package func cancel() {
        for registration in registrations {
            switch registration {
            case .selector(let trampoline): center.removeObserver(trampoline)
            case .block(let token): center.removeObserver(token)
            }
        }
        registrations = []
    }

    /// Stops observing when the owner goes.
    isolated deinit {
        cancel()
    }
}

/// One registration of a `NotificationObservation`.
private enum Registration {
    /// A selector observer and the object it calls.
    case selector(NotificationTrampoline)
    /// A block observer's token.
    case block(any NSObjectProtocol)
}

/// The target of a selector observer: calls the handler inside the post, with the post's object.
@MainActor
private final class NotificationTrampoline: NSObject {
    /// What a post runs.
    private let handler: @MainActor (AnyObject?) -> Void

    /// A target running `handler`.
    init(handler: @escaping @MainActor (AnyObject?) -> Void) {
        self.handler = handler
    }

    /// Runs the handler for one post.
    @objc func posted(_ notification: Notification) {
        handler(notification.object as AnyObject?)
    }
}
