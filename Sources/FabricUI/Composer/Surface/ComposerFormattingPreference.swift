internal import AppKit

/// Whether the message boxes show Slack's formatting bar (Aa), one choice for every composer of a window's app
/// (DESIGN.md 3.11.7): Aa in the conversation's box shows or hides the bar in the thread's box and in an edit too. Slack
/// shows its bar until the person hides it, so it starts shown. The boxes' emoji picker keeps its default skin tone here
/// too (C50), one choice for every box, none until the person picks one, and so do its spelling choices
/// (`ComposerSpellingPreference`). The app builds one from its stored preferences
/// and keeps every change there (`keep`, `keepSkinTone`), so the choices come back after a relaunch; a test builds one
/// of its own, so no two compositions of a process share it.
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
            notify()
        }
    }
    /// An edit borrows the tools of the drafts in its window. Keep the owner
    /// while opening a menu or a sheet, and never persist this focus change.
    private let edits = NSMapTable<NSWindow, ComposerController>.weakToWeakObjects()

    func editor(in window: NSWindow?) -> ComposerController? {
        window.flatMap { edits.object(forKey: $0) }
    }

    func showTools(for editor: ComposerController?, in window: NSWindow?) {
        guard let window, edits.object(forKey: window) !== editor else { return }
        if let editor {
            edits.setObject(editor, forKey: window)
        } else {
            edits.removeObject(forKey: window)
        }
        notify()
    }

    private func notify() {
        observers = observers.filter { $0.target != nil }
        observers.forEach { $0.changed() }
    }
    /// The emoji picker's default skin tone.
    package var skinTone: EmojiSkinTone {
        didSet {
            if skinTone != oldValue {
                keepSkinTone(skinTone)
            }
        }
    }
    /// The spelling choices every box follows (Settings › Messages & Media, Edit › Spelling and Grammar).
    package let spelling: ComposerSpellingPreference
    /// Stores each change of the choice.
    private let keep: @MainActor (Bool) -> Void
    /// Stores each change of the skin tone.
    private let keepSkinTone: @MainActor (EmojiSkinTone) -> Void
    /// The surfaces following the choice.
    private var observers: [Observer] = []

    /// A choice starting `shown` with the skin tone `skinTone`, each change of them handed to `keep` and `keepSkinTone`.
    package init(
        shown: Bool = true, skinTone: EmojiSkinTone = .none, keep: @escaping @MainActor (Bool) -> Void = { _ in },
        keepSkinTone: @escaping @MainActor (EmojiSkinTone) -> Void = { _ in }, spelling: ComposerSpellingPreference = ComposerSpellingPreference()
    ) {
        self.spelling = spelling
        self.shown = shown
        self.skinTone = skinTone
        self.keep = keep
        self.keepSkinTone = keepSkinTone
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
