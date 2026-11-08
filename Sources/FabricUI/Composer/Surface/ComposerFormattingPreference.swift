/// Whether the message boxes show Slack's formatting bar (Aa), one choice for every composer of the app (DESIGN.md
/// 3.11.7): Aa in the conversation's box shows or hides the bar in the thread's box too. Slack shows its bar until the
/// person hides it, so it starts shown.
///
/// ```swift
/// let preference = ComposerFormattingPreference.shared
/// preference.shown.toggle() // every surface bound to it lays out again
/// ```
@MainActor
package final class ComposerFormattingPreference {
    /// The app's one choice.
    package static let shared = ComposerFormattingPreference()

    /// Whether the formatting bar shows.
    package var shown: Bool {
        didSet {
            guard shown != oldValue else {
                return
            }
            observers = observers.filter { $0.target != nil }
            for observer in observers {
                observer.changed()
            }
        }
    }
    /// The surfaces following the choice.
    private var observers: [Observer] = []

    /// A choice starting `shown`.
    package init(shown: Bool = true) {
        self.shown = shown
    }

    /// Calls `changed` whenever the choice changes, while `target` lives.
    package func observe(_ target: AnyObject, changed: @escaping @MainActor () -> Void) {
        observers = observers.filter { $0.target != nil && $0.target !== target }
        observers.append(Observer(target: target, changed: changed))
    }

    /// One follower.
    private struct Observer {
        /// The follower, held weakly.
        weak var target: AnyObject?
        /// What it does on a change.
        let changed: @MainActor () -> Void
    }
}
