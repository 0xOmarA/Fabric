/// The person's spelling choices for every message box (the owner's report of 2026-11-18: no way to turn autocorrect
/// off). One choice for all of the app's boxes, the conversation's, the thread's and every edit in place, kept across
/// launches.
///
/// - `correctsAutomatically` (Settings › Messages & Media › Correct spelling automatically, and Edit › Spelling and
///   Grammar › Correct Spelling Automatically): the text system's automatic correction and its text replacement, the two
///   features that change what was typed without being asked; off, neither ever replaces a word. Off until the person
///   turns it on (the owner's report 8 of 2026-11-22): a message box never changes a word unasked by default.
/// - `underlinesMisspellings` (Edit › Spelling and Grammar › Check Spelling While Typing): the red underline, which marks
///   a word and changes nothing; on by default whatever the correction choice.
/// - `checksGrammar` (Edit › Spelling and Grammar › Check Grammar With Spelling): the grammar marks, likewise.
///
/// Smart quotes and smart dashes are always off in a message box, because they corrupt code (ES 1.8.6 rule 6), so no
/// switch is offered for them anywhere: Edit › Substitutions shows them unavailable while a box has the keyboard.
nonisolated package struct ComposerSpellingChoices: Sendable, Equatable {
    /// Automatic correction and text replacement.
    package var correctsAutomatically: Bool
    /// The red underline under misspelt words.
    package var underlinesMisspellings: Bool
    /// The grammar marks.
    package var checksGrammar: Bool

    /// Choices of their parts.
    package init(correctsAutomatically: Bool, underlinesMisspellings: Bool, checksGrammar: Bool) {
        self.correctsAutomatically = correctsAutomatically
        self.underlinesMisspellings = underlinesMisspellings
        self.checksGrammar = checksGrammar
    }

    /// The choices of a person who made none: automatic correction off (the owner's report 8 of 2026-11-22), the underline
    /// and grammar marks on, since they change nothing.
    package static let standard = ComposerSpellingChoices(correctsAutomatically: false, underlinesMisspellings: true, checksGrammar: true)
}

/// The app's spelling choices, which every message box follows the moment they change.
///
/// ```swift
/// let spelling = ComposerSpellingPreference(choices: preferences.composerSpelling) { preferences.composerSpelling = $0 }
/// spelling.choices.correctsAutomatically = false // every box stops correcting, and the choice is stored
/// ```
@MainActor
package final class ComposerSpellingPreference {
    /// The choices.
    package var choices: ComposerSpellingChoices {
        didSet {
            guard choices != oldValue else {
                return
            }
            keep(choices)
            observers = observers.filter { $0.target != nil }
            observers.forEach { $0.changed() }
        }
    }
    /// Stores each change.
    private let keep: @MainActor (ComposerSpellingChoices) -> Void
    /// The boxes and panes following the choices.
    private var observers: [Observer] = []

    /// Choices starting at `choices`, each change handed to `keep`.
    package init(choices: ComposerSpellingChoices = .standard, keep: @escaping @MainActor (ComposerSpellingChoices) -> Void = { _ in }) {
        self.choices = choices
        self.keep = keep
    }

    /// Calls `changed` whenever the choices change, while `target` lives.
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
