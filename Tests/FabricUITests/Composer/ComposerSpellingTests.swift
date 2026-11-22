import AppKit
import FabricUI
import Testing

/// The owner's sixth report of 2026-11-18: no way to turn autocorrect off. One spelling choice for every box: the
/// conversation's and the thread's (`ComposerSurfaceView`) and an edit in place (`InlineEditorView`) follow it the moment
/// it changes, and the Edit menu's Spelling and Grammar items show it and change it.
@MainActor
@Suite
struct ComposerSpellingTests {
    /// Formatting choices whose spelling starts with every feature on, as a person who turned correction on has them.
    static func everythingOn() -> ComposerFormattingPreference {
        ComposerFormattingPreference(spelling: ComposerSpellingPreference(choices: ComposerSpellingChoices(correctsAutomatically: true, underlinesMisspellings: true, checksGrammar: true)))
    }

    /// The text system's switches of a box: correction, text replacement, the underline, grammar.
    static func switches(_ view: ComposerTextView) -> [Bool] {
        [view.isAutomaticSpellingCorrectionEnabled, view.isAutomaticTextReplacementEnabled, view.isContinuousSpellCheckingEnabled, view.isGrammarCheckingEnabled]
    }

    /// Turning correction off stops automatic correction and text replacement in every box at once, the conversation's,
    /// the thread's and an edit's, and leaves the underline and grammar marks; smart quotes and dashes stay off throughout.
    @Test func correctionOffReachesEveryBoxAtOnce() {
        // Arrange
        let formatting = Self.everythingOn()
        let conversation = ComposerControllerFixture()
        let thread = ComposerControllerFixture()
        let edited = ComposerControllerFixture()
        let conversationSurface = ComposerSurfaceView(formatting: formatting)
        let threadSurface = ComposerSurfaceView(formatting: formatting)
        conversationSurface.bind(conversation.controller)
        threadSurface.bind(thread.controller)
        let editor = InlineEditorView(composer: edited.controller, formatting: formatting)
        let views = [conversation.controller.textView, thread.controller.textView, editor.composer.textView]
        let before = views.map(Self.switches)

        // Act
        formatting.spelling.choices.correctsAutomatically = false
        let after = views.map(Self.switches)

        // Assert
        #expect(before.allSatisfy { $0 == [true, true, true, true] })
        #expect(after.allSatisfy { $0 == [false, false, true, true] }, "\(after)")
        #expect(views.allSatisfy { !$0.isAutomaticQuoteSubstitutionEnabled && !$0.isAutomaticDashSubstitutionEnabled })
    }

    /// Edit › Spelling and Grammar shows the app's choice in every box and changes it for every box: Correct Spelling
    /// Automatically and Text Replacement are one choice; Check Spelling While Typing and Check Grammar With Spelling are
    /// their own; Smart Quotes and Smart Dashes are unavailable in a box.
    @Test func editMenuItemsShowAndChangeTheOneChoice() {
        // Arrange
        let formatting = Self.everythingOn()
        let first = ComposerControllerFixture()
        let second = ComposerControllerFixture()
        let firstSurface = ComposerSurfaceView(formatting: formatting)
        let secondSurface = ComposerSurfaceView(formatting: formatting)
        firstSurface.bind(first.controller)
        secondSurface.bind(second.controller)
        let correct = NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")
        let replace = NSMenuItem(title: "Text Replacement", action: #selector(NSTextView.toggleAutomaticTextReplacement(_:)), keyEquivalent: "")
        let underline = NSMenuItem(title: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: "")
        let quotes = NSMenuItem(title: "Smart Quotes", action: #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)), keyEquivalent: "")

        // Act
        _ = first.controller.textView.validateMenuItem(correct)
        let shownOn = correct.state
        first.controller.textView.toggleAutomaticSpellingCorrection(correct)
        _ = second.controller.textView.validateMenuItem(correct)
        _ = second.controller.textView.validateMenuItem(replace)
        let shownOff = (correct.state, replace.state)
        second.controller.textView.toggleContinuousSpellChecking(underline)
        _ = first.controller.textView.validateMenuItem(underline)
        let quotesEnabled = first.controller.textView.validateMenuItem(quotes)
        first.controller.textView.toggleAutomaticQuoteSubstitution(quotes)

        // Assert
        #expect(shownOn == .on)
        #expect(shownOff == (.off, .off))
        #expect(!formatting.spelling.choices.correctsAutomatically)
        #expect(!second.controller.textView.isAutomaticSpellingCorrectionEnabled && !second.controller.textView.isAutomaticTextReplacementEnabled)
        #expect(underline.state == .off && !first.controller.textView.isContinuousSpellCheckingEnabled)
        #expect(!quotesEnabled && !first.controller.textView.isAutomaticQuoteSubstitutionEnabled)
    }

    /// The owner's report 8 of 2026-11-22: a person who made no choice gets no automatic correction and no text
    /// replacement in any box, the conversation's, the thread's or an edit's, and Edit › Spelling and Grammar › Correct
    /// Spelling Automatically shows it off; the red underline and grammar marks stay on, since they change nothing.
    @Test func correctionIsOffUntilThePersonTurnsItOn() {
        // Arrange
        let formatting = ComposerFormattingPreference()
        let conversation = ComposerControllerFixture()
        let edited = ComposerControllerFixture()
        let surface = ComposerSurfaceView(formatting: formatting)
        surface.bind(conversation.controller)
        let editor = InlineEditorView(composer: edited.controller, formatting: formatting)
        let correct = NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")

        // Act
        let switches = [conversation.controller.textView, editor.composer.textView].map(Self.switches)
        _ = conversation.controller.textView.validateMenuItem(correct)

        // Assert
        #expect(switches.allSatisfy { $0 == [false, false, true, true] }, "\(switches)")
        #expect(correct.state == .off)
        #expect(ComposerSpellingChoices.standard == ComposerSpellingChoices(correctsAutomatically: false, underlinesMisspellings: true, checksGrammar: true))
    }
}
