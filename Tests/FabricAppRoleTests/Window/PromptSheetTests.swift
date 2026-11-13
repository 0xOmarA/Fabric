import AppKit
import FabricAppRole
import FabricCore
import FabricRichText
import FabricRuntime
import FabricStrings
import FabricUI
import Testing

/// The window's questions and messages are Slack's own confirm dialogs, never the system's alert (DESIGN.md 3.30.1;
/// `states/046`, `states/051`, `states/058`): the sheets the window's prompts begin hold no `NSAlert` view, their title is
/// 22 pt Lato Bold with the close ×, their words and the checkbox's line are Lato, the checkbox is Slack's, and the
/// footer is Cancel outlined then the confirming button filled. The sheets begin in `QueuedSheets`, which holds them as
/// AppKit does, so no window server is asked (docs/TESTING.md 2 "UI").
@MainActor
@Suite
struct PromptSheetTests {
    /// A question with a checkbox: the sheet is the confirm anatomy in Lato with Slack's checkbox and its line in 13 pt
    /// Lato `metaText`; ticking the box and pressing the confirming button ends the sheet and answers confirmed with the
    /// box ticked.
    @Test func questionsAreSlacksConfirmDialogs() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let option = ConfirmationOption(title: "Leave conversations", line: "Leaves every conversation the guest account joined.", isOn: false)
        var answers: [(PromptAnswer, Bool)] = []
        _ = prompts.confirm(
            Confirmation(message: "Remove guest account?", detail: "The guest account is signed out.", confirmTitle: "Remove", destructive: true), option: option,
            on: window
        ) { answers.append(($0, $1)) }
        let held = try #require(sheets.attachedSheet)
        let sheet = try #require(held.contentViewController as? PromptSheet)

        // Act
        let classes = Self.classes(in: held.contentView)
        let look = (
            title: sheet.sheet?.titleLabel.font?.fontName, detail: sheet.detailLabel?.font?.fontName, line: sheet.checkboxLine?.font,
            box: sheet.checkbox?.words.font?.fontName, styles: sheet.buttons.map(\.style), titles: sheet.buttons.map(\.title)
        )
        sheet.checkbox?.box.performClick(nil)
        sheet.confirmButton?.performClick(nil)

        // Assert
        #expect(!classes.contains { $0.contains("NSAlert") }, "\(classes)")
        #expect(look.title == FabricFont.font(.sheetTitle).fontName && look.title?.hasPrefix("Lato") == true)
        #expect(look.detail == "Lato-Regular" && look.box == "Lato-Regular")
        #expect(look.line?.fontName == "Lato-Regular" && look.line?.pointSize == 13)
        #expect(look.styles == [.outlined, .destructive] && look.titles == ["Cancel", "Remove"])
        #expect(answers.map(\.0) == [.confirmed] && answers.map(\.1) == [true])
        #expect(sheets.sheets.isEmpty)
    }

    /// A message is Slack's one-button alert (`states/058`): the message as the title, no close ×, and one green OK, which
    /// ends it.
    @Test func messagesHaveOneGreenOK() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let message = prompts.inform("That link leads nowhere.", on: window)
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)

        // Act
        let reading = (
            title: sheet.sheet?.titleLabel.stringValue, titles: sheet.buttons.map(\.title), styles: sheet.buttons.map(\.style), close: sheet.sheet?.close.isHidden
        )
        sheet.confirmButton?.performClick(nil)

        // Assert
        #expect(reading.title == "That link leads nowhere.")
        #expect(reading.titles == ["OK"] && reading.styles == [.green] && reading.close == true)
        #expect(sheets.sheets.isEmpty && !message.isShown)
    }

    /// New Message keeps its sheet open on text that is not a Matrix ID and says so in its detail, then answers the
    /// person once a Matrix ID is typed.
    @Test func newMessageAsksAgainInPlace() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var people: [PersonAnswer] = []
        _ = prompts.askForPerson(on: window) { people.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let field = try #require(sheet.field)

        // Act
        field.field.stringValue = "alex"
        sheet.confirmButton?.performClick(nil)
        let afterInvalid = (held: sheets.sheets.count, detail: sheet.detailLabel?.stringValue, people: people)
        field.field.stringValue = " @alex:example.org "
        sheet.confirmButton?.performClick(nil)

        // Assert
        #expect(afterInvalid.held == 1)
        #expect(afterInvalid.detail == AppCopy.newMessageInvalid)
        #expect(afterInvalid.people.isEmpty)
        #expect(people == [.person(try UserId("@alex:example.org"))])
        #expect(sheets.sheets.isEmpty)
    }

    /// Add Link is Slack's Add link sheet: Text holding the selection and Link, labelled for VoiceOver, the focus in
    /// Link since the text is there; an address Fabric can't link to keeps the sheet open and says why under the
    /// fields; a usable one answers the words and the address once and ends the sheet.
    @Test func addLinkAsksForTheWordsAndTheAddress() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var links: [LinkAnswer] = []
        _ = prompts.askForLink(text: "release notes", on: window) { links.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let words = try #require(sheet.fields.first)
        let address = try #require(sheet.fields.last)

        // Act
        let labels = sheet.fields.map { $0.field.accessibilityLabel() }
        let focused = sheet.window.initialFirstResponder === address.field
        address.field.stringValue = "javascript:alert(1)"
        sheet.confirmButton?.performClick(nil)
        let afterInvalid = (held: sheets.sheets.count, error: sheet.errorLabel?.isHidden == false ? sheet.errorLabel?.stringValue : nil, links: links)
        words.field.stringValue = "notes"
        address.field.stringValue = "https://example.org/notes"
        sheet.confirmButton?.performClick(nil)

        // Assert
        #expect(sheet.fields.count == 2)
        #expect(words.field.stringValue == "notes")
        #expect(labels == [L10n.composerLinkText(), L10n.composerLinkAddress()])
        #expect(focused)
        #expect(sheet.confirmButton?.title == L10n.composerLinkApply())
        #expect(afterInvalid.held == 1)
        #expect(afterInvalid.error == L10n.composerLinkInvalid())
        #expect(afterInvalid.links.isEmpty)
        #expect(links == [.link(try LinkURL("https://example.org/notes"), text: "notes")])
        #expect(sheets.sheets.isEmpty)
    }

    /// Location's sheet shows the position and how far off it may be before anything is sent, with the Description field
    /// focused and labelled for VoiceOver; Send Location answers the description, Cancel answers cancelled.
    @Test func locationSheetShowsThePositionAndWaits() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let preview = LocationPreview(LocationFix(latitude: 51.500_70, longitude: -0.124_6, altitude: .unknown, accuracy: 34.2))
        var answers: [LocationAnswer] = []
        _ = prompts.confirmLocation(preview, on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let description = try #require(sheet.fields.first)

        // Act
        let shown = (detail: sheet.detailLabel?.stringValue, label: description.field.accessibilityLabel(), focused: sheet.window.initialFirstResponder === description.field)
        description.field.stringValue = "Meeting point"
        sheet.confirmButton?.performClick(nil)
        _ = prompts.confirmLocation(preview, on: window) { answers.append($0) }
        let second = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        second.cancelButton?.performClick(nil)

        // Assert
        #expect(preview == LocationPreview(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 35)))
        #expect(preview.coordinates == "51.5007, -0.1246")
        #expect(preview.metres == 35)
        #expect(shown.detail == L10n.locationConfirmDetail(coordinates: "51.5007, -0.1246", metres: 35))
        #expect(shown.label == L10n.locationDescription())
        #expect(shown.focused)
        #expect(sheet.confirmButton?.title == L10n.locationSend())
        #expect(answers == [.send(description: "Meeting point"), .cancelled])
        #expect(sheets.sheets.isEmpty)
    }

    /// The class names of `view` and every view under it.
    static func classes(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        return [String(describing: type(of: view))] + view.subviews.flatMap { classes(in: $0) }
    }
}
