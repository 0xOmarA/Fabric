import AppKit
import FabricCore
import FabricRichText
import FabricStrings
import FabricUI
import Testing

/// Panels and sheets shown off screen (ES 1.13, E8; backbone 3.7, CR-W13-41): the quick switcher, the autocomplete
/// popup and the composer's sheets are recorded and never ordered, while focus and answers take their usual path.
@MainActor
struct SurfacePresentationTests {
    /// A window with a composer stand-in that has focus, never ordered on screen.
    @MainActor
    final class PromptWindow {
        /// The window.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        /// The view standing for the composer.
        let composer = FocusCoordinatorTests.FocusableView()
        /// The window's focus coordinator.
        let focus = FocusCoordinator()

        /// The window with the composer of `ComposerFixture.room` focused.
        init() {
            window.isReleasedWhenClosed = false
            window.contentView = composer
            focus.register(composer, as: .mainComposer(ComposerFixture.room), in: window)
            focus.focus(.mainComposer(ComposerFixture.room))
        }
    }

    /// The quick switcher shown off screen takes focus into its field and is recorded, and its panel is never ordered;
    /// closing it is recorded and gives focus back.
    @Test func quickSwitcherShownOffscreenTakesFocusAndIsNeverOrdered() {
        // Arrange
        let fixture = PromptWindow()
        let surfaces = SurfaceRecorder()
        let switcher = QuickSwitcherController(source: FocusCoordinatorTests.FixedRooms(rooms: []), presentation: .offscreen(surfaces))

        // Act
        switcher.show(focus: fixture.focus)
        let recordedShown = surfaces.isVisible(.quickSwitcher)
        let ordered = switcher.panel.isVisible
        let editor = switcher.field.currentEditor()
        let ownerWhileShown = fixture.focus.current
        switcher.close()

        // Assert
        #expect(recordedShown)
        #expect(ordered == false)
        #expect(editor != nil && switcher.panel.firstResponder === editor)
        #expect(ownerWhileShown == .quickSwitcher)
        #expect(surfaces.isVisible(.quickSwitcher) == false)
        #expect(surfaces.events == [.shown(.quickSwitcher), .hidden(.quickSwitcher)])
        #expect(fixture.focus.current == .mainComposer(ComposerFixture.room))
    }

    /// The autocomplete popup shown off screen is recorded with its suggestions and never ordered; Escape records it
    /// hidden.
    @Test func autocompletePopupShownOffscreenIsRecordedAndNeverOrdered() async {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred", "Bob"]))
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()

        // Act
        let recordedShown = fixture.surfaces.isVisible(.autocompletePopup)
        let ordered = fixture.controller.autocompletePanel.isVisible
        let shown = fixture.controller.suggestions.map(\.title)
        fixture.controller.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // Assert
        #expect(recordedShown)
        #expect(ordered == false)
        #expect(shown == ["Alice", "Alfred"])
        #expect(fixture.surfaces.isVisible(.autocompletePopup) == false)
        #expect(fixture.surfaces.events.last == .hidden(.autocompletePopup))
        #expect(fixture.controller.autocompletePanel.isVisible == false)
    }

    /// A composer question off screen waits in the recorder with focus held for it; the test's answer reaches the
    /// composer as the user's click would and gives focus back, and a second answer finds no sheet.
    @Test func composerQuestionOffscreenWaitsForTheRecordedAnswer() {
        // Arrange
        let fixture = PromptWindow()
        let surfaces = SurfaceRecorder()
        let alerts = ComposerAlerts(window: fixture.window, focus: fixture.focus, presentation: .offscreen(surfaces))
        var answers: [PromptAnswer] = []

        // Act
        alerts.composerAsksToSendUnknownCommand("frobnicate") { answers.append($0) }
        let pendingTitle = surfaces.pendingSheet?.messageText
        let ownerWhileAsking = fixture.focus.current
        let answered = surfaces.answerSheet(with: .alertFirstButtonReturn)
        let again = surfaces.answerSheet(with: .alertFirstButtonReturn)

        // Assert
        #expect(pendingTitle == L10n.composerUnknownCommandTitle(command: "frobnicate"))
        #expect(ownerWhileAsking == .transient(.composerPrompt))
        #expect(answered == .answered(.composerPrompt))
        #expect(again == .noSheetPending)
        #expect(answers == [.confirmed])
        #expect(fixture.focus.current == .mainComposer(ComposerFixture.room))
        #expect(surfaces.events == [.sheetBegan(.composerPrompt), .sheetAnswered(.composerPrompt, .alertFirstButtonReturn)])
        #expect(fixture.window.isVisible == false)
    }

    /// The link question off screen reads the address the test types into the sheet's field, and a cancel answers
    /// cancelled.
    @Test func linkQuestionOffscreenReadsTheTypedAddress() throws {
        // Arrange
        let fixture = PromptWindow()
        let surfaces = SurfaceRecorder()
        let alerts = ComposerAlerts(window: fixture.window, focus: fixture.focus, presentation: .offscreen(surfaces))
        var answers: [LinkAnswer] = []
        alerts.composerAsksForLink { answers.append($0) }
        let field = try #require(surfaces.pendingSheet?.accessoryView as? NSTextField)
        field.stringValue = "https://example.org/a"

        // Act
        surfaces.answerSheet(with: .alertFirstButtonReturn)
        alerts.composerAsksForLink { answers.append($0) }
        surfaces.answerSheet(with: .alertSecondButtonReturn)

        // Assert
        #expect(answers == [.link(try LinkURL("https://example.org/a")), .cancelled])
        #expect(surfaces.pendingSheet == nil)
    }
}
