/// Whether the message boxes show Slack's formatting bar (Aa), one choice for every composer of a window's app
/// (DESIGN.md 3.11.7): Aa in the conversation's box shows or hides the bar in the thread's box and in an edit too. Slack
/// shows its bar until the person hides it, so it starts shown. The app builds one from its stored preference and keeps
/// every change there (`keep`), so the choice comes back after a relaunch; a test builds one of its own, so no two
/// compositions of a process share it.
///
/// ```swift
/// let preference = ComposerFormattingPreference(shown: preferences.formattingBarShown) { preferences.formattingBarShown = $0 }
/// preference.shown.toggle() // every surface bound to it lays out again, and the choice is stored
/// ```
@MainActor
package final class ComposerFormattingPreference {
    /// Whether the formatting bar shows.
    package var shown: Bool {
        didSet {
            guard shown != oldValue else {
                return
            }
            keep(shown)
            observers = observers.filter { $0.target != nil }
            observers.forEach { $0.changed() }
        }
    }
    /// Stores each change of the choice.
    private let keep: @MainActor (Bool) -> Void
    /// The surfaces following the choice.
    private var observers: [Observer] = []

    /// A choice starting `shown`, each change of it handed to `keep`.
    package init(shown: Bool = true, keep: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.shown = shown
        self.keep = keep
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
