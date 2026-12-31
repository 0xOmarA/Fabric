internal import AppKit

/// Aa stores one formatting preference. Each window shows the tools beside the
/// message being written, including an inline edit or a thread reply.
/// The boxes' emoji picker keeps its default skin tone here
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
    /// Remember where typing belonged even when the sidebar has taken focus
    /// and the departing conversation is no longer attached to its window.
    private let writers = NSMapTable<NSWindow, ComposerController>.weakToWeakObjects()

    func lastWriter(in window: NSWindow?) -> ComposerController? {
        window.flatMap { writers.object(forKey: $0) }
    }

    /// An editor that left the window shouldn't hide the next writer's tools.
    func visibleWriter(in window: NSWindow?) -> ComposerController? {
        guard let window, let writer = lastWriter(in: window),
              FormKit.window(of: writer.textView) === window, !writer.textView.isHiddenOrHasHiddenAncestor else { return nil }
        return writer
    }

    func setWriter(_ editor: ComposerController?, in window: NSWindow?) {
        guard let window, writers.object(forKey: window) !== editor else { return }
        if let editor {
            writers.setObject(editor, forKey: window)
        } else {
            writers.removeObject(forKey: window)
        }
        if shown { notify(in: window) }
    }

    private func notify(in window: NSWindow? = nil) {
        observers = observers.filter { $0.target != nil }
        for observer in observers {
            if let window {
                guard let view = observer.target as? NSView, FormKit.window(of: view) === window else { continue }
            }
            observer.changed()
        }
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
