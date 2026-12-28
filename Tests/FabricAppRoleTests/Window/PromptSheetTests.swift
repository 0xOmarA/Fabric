import AppKit
import FabricAppRole
import FabricComponents
import FabricRichText
import FabricRuntime
import FabricStrings
import FabricTestViews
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

        let classes = Self.classes(in: held.contentView)
        let look = (
            title: sheet.sheet?.titleLabel.font?.fontName, detail: sheet.detailLabel?.font?.fontName, line: sheet.checkboxLine?.font,
            box: sheet.checkbox?.words.font?.fontName, styles: sheet.buttons.map(\.style), titles: sheet.buttons.map(\.title)
        )
        sheet.checkbox?.box.performClick(nil)
        sheet.confirmButton?.performClick(nil)

        #expect(!classes.contains { $0.contains("NSAlert") }, "\(classes)")
        #expect(look.title == FormSheetView.modalTitleFont.fontName && look.title?.hasPrefix("Lato") == true)
        #expect(look.detail == "Lato-Regular" && look.box == "Lato-Regular")
        #expect(look.line?.fontName == "Lato-Regular" && look.line?.pointSize == 13)
        #expect(look.styles == [.outlined, .destructive] && look.titles == ["Cancel", "Remove"])
        #expect(answers.map(\.0) == [.confirmed] && answers.map(\.1) == [true])
        #expect(sheets.sheets.isEmpty)
    }

    /// Each question registers the right commands while its sheet is open.
    @Test(arguments: [FabricAppRole.Confirmation.ShortcutContext.damagedFileRemoval, .deviceSignOut, .sendAsText, .sendAsFile], [false, true])
    func shortcutsAnswerTheShownQuestion(context: FabricAppRole.Confirmation.ShortcutContext, confirm: Bool) throws {
        let parent = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let commands: (cancel: ShortcutCommand, confirm: ShortcutCommand) = switch context {
        case .damagedFileRemoval: (SearchCallFileShortcuts.cancelDamagedRemoval, SearchCallFileShortcuts.confirmDamagedRemoval)
        case .deviceSignOut: (SearchCallFileShortcuts.cancelDeviceSignOut, SearchCallFileShortcuts.confirmDeviceSignOut)
        case .sendAsText: (ComposerShortcuts.cancelPrompt, ComposerShortcuts.sendUnknownCommand)
        case .sendAsFile: (ComposerShortcuts.cancelPrompt, ComposerShortcuts.sendLongPaste)
        }
        let command = confirm ? commands.confirm : commands.cancel
        let question = Confirmation(
            message: "Continue?", detail: "Changes this Mac.", confirmTitle: "Continue",
            destructive: true, defaultButton: .cancel, shortcuts: context)
        var answers: [PromptAnswer] = []
        let shown = prompts.confirm(question, on: parent) { answers.append($0) }
        let window = try #require(sheets.attachedSheet as? SheetWindow)

        let performed = window.shortcuts.perform(command.id)

        #expect(performed)
        #expect(answers == [confirm ? .confirmed : .cancelled])
        #expect(!shown.isShown && sheets.sheets.isEmpty)
    }

    /// A message is Slack's one-button alert (`states/058`): the message as the title, no close ×, and one green OK, which
    /// ends it.
    @Test func messagesHaveOneGreenOK() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let message = prompts.inform("That link leads nowhere.", on: window)
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)

        let reading = (
            title: sheet.sheet?.titleLabel.stringValue, titles: sheet.buttons.map(\.title), styles: sheet.buttons.map(\.style), close: sheet.sheet?.close.isHidden
        )
        sheet.confirmButton?.performClick(nil)

        #expect(reading.title == "That link leads nowhere.")
        #expect(reading.titles == ["OK"] && reading.styles == [.green] && reading.close == true)
        #expect(sheets.sheets.isEmpty && !message.isShown)
    }

    /// Add Link is Slack's Add link sheet, as wide as Slack's: Text, a field holding the selection, then Link, labelled
    /// for VoiceOver, the focus in Link; an address Fabric can't link to keeps the sheet open and says why under the
    /// fields; a usable one answers the words and the address once and ends the sheet.
    @Test func addLinkAsksForTheWordsAndTheAddress() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var links: [LinkAnswer] = []
        _ = prompts.askForLink(text: "release notes", on: window) { links.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let address = try #require(sheet.fields.last)

        let empty = sheet.window.shortcuts.perform(ComposerShortcuts.applyLink.id)
        let labels = sheet.fields.map { $0.field.accessibilityLabel() }
        let width = sheet.view.fittingSize.width
        let focused = sheet.window.initialFirstResponder === address.field
        address.field.stringValue = "javascript:alert(1)"
        address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: address.field))
        let invalid = sheet.window.shortcuts.perform(ComposerShortcuts.applyLink.id)
        let afterInvalid = (held: sheets.sheets.count, error: sheet.errorLabel?.isHidden == false ? sheet.errorLabel?.stringValue : nil, links: links)
        address.field.stringValue = "https://example.org/notes"
        address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: address.field))
        let afterCorrection = (hidden: sheet.errorLabel?.isHidden, held: sheets.sheets.count, focus: sheet.window.initialFirstResponder)
        sheet.confirmButton?.performClick(nil)

        #expect(!empty && !invalid)
        #expect(sheet.fields.count == 2)
        #expect(sheet.fields.first?.field.stringValue == "release notes")
        #expect(width == SheetPrompts.linkSheetWidth, "\(width)")
        #expect(labels == [L10n.composerLinkText(), L10n.composerLinkAddress()])
        #expect(focused)
        #expect(sheet.confirmButton?.title == L10n.composerLinkSave())
        #expect(afterInvalid.held == 1)
        #expect(afterInvalid.error == L10n.composerLinkInvalid())
        #expect(afterInvalid.links.isEmpty)
        #expect(afterCorrection.hidden == true && afterCorrection.held == 1)
        #expect(afterCorrection.focus === address.field)
        #expect(links == [.link(try LinkURL("https://example.org/notes"), text: "release notes")])
        #expect(sheets.sheets.isEmpty)
    }

    @Test func editLinkOffersTheCurrentAddressAndAnExplicitWayToUnlink() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var answers: [LinkAnswer] = []
        let url = "https://example.org/x?a=1&b=2"
        _ = prompts.askForLink(text: "Guide", existingAddress: url, on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        #expect(sheet.fields.map { $0.field.stringValue } == ["Guide", url])
        #expect(sheet.window.initialFirstResponder === sheet.fields.last?.field)
        #expect(sheet.confirmButton?.isEnabled == true)
        let remove = try #require(sheet.buttons.first { $0.title == "Remove link" })
        remove.performClick(nil)
        #expect(answers == [.remove])
        #expect(sheets.sheets.isEmpty)
    }

    /// The destination displayed above Save must be exactly the one used in the message.
    @Test(arguments: ["example.org/orbit?x=1&y=2#cover", "team+print@example.org"])
    func aBareAddressShowsItsDestinationBeforeSave(_ input: String) throws {
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let window = AccountSheetEndingTests.window()
        var answers: [LinkAnswer] = []
        _ = prompts.askForLink(text: "Orbit guide", on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let address = try #require(sheet.fields.last)
        let url = try LinkURL((input.contains("@") ? "mailto:" : "https://") + input)
        address.field.stringValue = input
        address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: address.field))
        let hint = try #require(sheet.errorLabel)
        #expect(!hint.isHidden && hint.stringValue.contains(url.rawValue))
        #expect(address.field.accessibilityHelp() == hint.stringValue)
        #expect(address.field.stringValue == input)
        #expect(sheet.window.shortcuts.perform(ComposerShortcuts.applyLink.id))
        #expect(answers == [.link(url, text: "Orbit guide")])
    }

    @Test func addLinkDoesNotGuessAtIncompleteOrAmbiguousAddresses() {
        for text in [
            " ", "https:/", "../path", "//example.org", "example..org", "-example.org", "name@example.", "@name:example.org",
            "data:text/html,x", "user:pass@example.org", "example.org:8443/path", "a%0Db@example.org", "sample.org\\example.org",
            "a..b@example.org", "a@example.org/path", "exam\u{200B}ple.org", "example.org/hello world", "a@b@example.org",
        ] {
            #expect(ComposerTypingRules.linkAddress(text) == nil, "\(text)")
        }
        for text in ["http://example.org", "ftp://example.org/name", "mailto:help@example.org", "https://example.org:8443/path", "magnet:?xt=abc"] {
            let parsed = ComposerTypingRules.linkAddress(text)
            #expect(parsed?.url.rawValue == text && parsed?.inferred == false)
        }
    }

    /// Add Link's one-line hint shows without the sheet growing: its fields and buttons stay where they were (B-82).
    @Test func addLinksErrorKeepsTheSheetsSize() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        _ = prompts.askForLink(text: "release notes", on: window) { _ in }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let address = try #require(sheet.fields.last)
        sheet.view.layoutSubtreeIfNeeded()
        let before = (size: sheet.view.fittingSize, field: address.convert(address.bounds, to: sheet.view), confirm: sheet.confirmButton.map { $0.convert($0.bounds, to: sheet.view) })

        address.field.stringValue = "javascript:alert(1)"
        address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: address.field))
        sheet.confirmButton?.performClick(nil)
        sheet.view.layoutSubtreeIfNeeded()
        let shown = sheet.errorLabel?.isHidden == false
        let after = (size: sheet.view.fittingSize, field: address.convert(address.bounds, to: sheet.view), confirm: sheet.confirmButton.map { $0.convert($0.bounds, to: sheet.view) })

        #expect(shown, "no error shown")
        #expect(after.size == before.size, "\(before.size) → \(after.size)")
        #expect(after.field == before.field, "\(before.field) → \(after.field)")
        #expect(after.confirm == before.confirm, "\(String(describing: before.confirm)) → \(String(describing: after.confirm))")
    }

    /// A saved custom level is visible, and leaving it alone cannot save.
    @Test func permissionsPickerRequiresChangingTheSavedLevel() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let options = [L10n.roomAdminCustomLevel(level: 75), "Everyone", "Moderators", FormsCopy.customLevelOption]
        let question = Confirmation(message: "Send Messages", detail: "Who may send messages", confirmTitle: FormsCopy.saveChanges,
                                    optionBehavior: .edit(alternate: options.count - 1))
        var answers: [OptionAnswer] = []
        _ = prompts.chooseOption(question, options: options, selected: options.startIndex, on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let picker = try #require(sheet.control as? AppKitPromptPicker)
        let confirm = try #require(sheet.confirmButton)
        let action = try #require(picker.popUp.action)

        let current = picker.popUp.selectedItem?.title
        let before = confirm.isEnabled
        confirm.performClick(nil)
        let first = answers
        picker.popUp.selectItem(withTitle: "Moderators")
        NSApplication.shared.sendAction(action, to: picker.popUp.target, from: picker.popUp)
        let changed = confirm.isEnabled
        picker.popUp.selectItem(withTitle: FormsCopy.customLevelOption)
        NSApplication.shared.sendAction(action, to: picker.popUp.target, from: picker.popUp)

        #expect(current == L10n.roomAdminCustomLevel(level: 75))
        #expect(!before && first.isEmpty)
        #expect(changed && answers == [.chosen(options.count - 1)])
        #expect(sheets.sheets.isEmpty)
    }

    /// The native upper bound and the field's validation agree before and after an explicit adjustment.
    @Test func numericPromptRefusesTheSavedValueAndOutOfRangeTyping() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let range: ClosedRange<Int64> = -100...80
        let question = Confirmation(message: FormsCopy.customLevelTitle, detail: FormsCopy.customLevelBounds(range),
                                    confirmTitle: FormsCopy.saveChanges, stepperRange: range)
        var answers: [ReasonAnswer] = []
        _ = prompts.askForText(question, placeholder: "", initial: "75", on: window, validating: { text in
            guard let level = Int64(text), range.contains(level) else { return FormsCopy.customLevelBounds(range) }
            return level == 75 ? FormsCopy.customLevelUnchanged : nil
        }) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let field = try #require(sheet.field)
        let confirm = try #require(sheet.confirmButton)
        let stepper = try #require(TestViews.all(NSStepper.self, in: sheet.view).first)
        let step = try #require(stepper.action)

        let currentMaySave = confirm.isEnabled
        field.text = "81"
        field.onChange?(field.text)
        confirm.performClick(nil)
        let held = sheets.sheets.count
        stepper.doubleValue = 80
        NSApplication.shared.sendAction(step, to: stepper.target, from: stepper)
        confirm.performClick(nil)

        #expect(!currentMaySave && held == 1)
        #expect(stepper.minValue == -100 && stepper.maxValue == 80 && !stepper.valueWraps)
        #expect(field.text == "80" && answers == [.confirmed(reason: "80")])
        #expect(sheets.sheets.isEmpty)
    }

    /// Location's sheet shows the position and how far off it may be before anything is sent, with the Description field
    /// focused and labelled for VoiceOver; Send Location answers the description, Cancel answers cancelled.
    @Test func locationSheetShowsThePositionAndWaits() throws {
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let preview = LocationPreview(LocationFix(latitude: 51.500_70, longitude: -0.124_6, altitude: .unknown, accuracy: 34.2), conversation: "Design review")
        let threaded = LocationPreview(LocationFix(latitude: 51.500_70, longitude: -0.124_6, altitude: .unknown, accuracy: 34.2), conversation: "Design review", inThread: true)
        var answers: [LocationAnswer] = []
        _ = prompts.confirmLocation(preview, on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let description = try #require(sheet.fields.first)

        let shown = (detail: sheet.detailLabel?.stringValue, label: description.field.accessibilityLabel(), focused: sheet.window.initialFirstResponder === description.field)
        let titles = Self.texts(in: sheet.view)
        description.field.stringValue = "Meeting point"
        sheet.confirmButton?.performClick(nil)
        _ = prompts.confirmLocation(preview, on: window) { answers.append($0) }
        let second = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        second.cancelButton?.performClick(nil)
        _ = prompts.confirmLocation(threaded, on: window) { answers.append($0) }
        let third = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        let threadTitles = Self.texts(in: third.view)
        third.cancelButton?.performClick(nil)

        #expect(preview == LocationPreview(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 35), conversation: "Design review"))
        #expect(preview.coordinates == "51.5007, -0.1246")
        #expect(preview.metres == 35)
        #expect(shown.detail == L10n.locationConfirmDetail(coordinates: "51.5007, -0.1246", metres: 35))
        #expect(shown.label == L10n.locationDescription())
        #expect(shown.focused)
        #expect(sheet.confirmButton?.title == L10n.locationSend())
        #expect(titles.contains("Send your location to “Design review”?"), "\(titles)")
        #expect(threadTitles.contains("Send your location to the thread in “Design review”?"), "\(threadTitles)")
        #expect(answers == [.send(description: "Meeting point"), .cancelled, .cancelled])
        #expect(sheets.sheets.isEmpty)
    }

    /// The texts of the text fields in `view` and every view under it, with the bidirectional isolation marks a name
    /// argument carries taken out.
    static func texts(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        let own = (view as? NSTextField).map { [$0.stringValue.filter { !"\u{2068}\u{2069}".contains($0) }] } ?? []
        return own + view.subviews.flatMap { texts(in: $0) }
    }

    /// The class names of `view` and every view under it.
    static func classes(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        return [String(describing: type(of: view))] + view.subviews.flatMap { classes(in: $0) }
    }
}
