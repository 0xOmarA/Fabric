import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// What takes an account's sheets down on the window (DESIGN.md 3.19): the running app's questions (`SheetPrompts`'
/// Slack-drawn sheets, which the account's scope dismisses) and the details sheet the scope attaches. AppKit shows the first sheet begun on a
/// window and queues each one begun after it, attaching it once the one before ended; a gating test never asks the
/// window server (docs/TESTING.md 2 "UI"), so the sheets begin in `QueuedSheets`, which holds them that way. Each case
/// is checked shown and queued: taken down, the sheet leaves the window's sheets at once and never shows later. The
/// oracles are the sheets held, the one shown and the answers heard.
@MainActor
@Suite
struct AccountSheetEndingTests {
    /// The account the sheets belong to.
    static let account = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

    /// A dismissed question ends its alert sheet as Cancel does and answers cancelled once; a dismissed message and a
    /// dismissed Add Link prompt end theirs, the window keeping no sheet.
    @Test func dismissingAShownAlertEndsItsSheet() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var answers: [PromptAnswer] = []
        var links: [LinkAnswer] = []
        let question = prompts.confirm(Self.question, on: window) { answers.append($0) }
        let shown = (sheets.attachedSheet != nil, question.isShown)

        // Act
        question.dismiss()
        let afterQuestion = sheets.sheets.isEmpty
        let message = prompts.inform("The account left.", on: window)
        let messageShown = sheets.sheets.count
        message.dismiss()
        let afterMessage = sheets.sheets.isEmpty
        let link = prompts.askForLink(text: "", on: window) { links.append($0) }
        let linkShown = sheets.sheets.count
        link.dismiss()
        let afterLink = sheets.sheets.isEmpty

        // Assert
        #expect(shown.0)
        #expect(shown.1)
        #expect(afterQuestion)
        #expect(answers == [.cancelled])
        #expect(messageShown == 1)
        #expect(afterMessage)
        #expect(linkShown == 1)
        #expect(afterLink)
        #expect(links == [.cancelled])
    }

    /// A question asked while another sheet shows waits in the window's queue; dismissed there, it leaves the queue, so
    /// once the other sheet ends no alert of the departed account comes up.
    @Test func dismissingAQueuedAlertTakesItOutOfTheQueue() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let other = Self.sheet()
        sheets.begin(other, on: window)
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var answers: [PromptAnswer] = []
        let question = prompts.confirm(Self.question, on: window) { answers.append($0) }
        let queued = (sheets.attachedSheet === other, sheets.sheets.count)

        // Act
        question.dismiss()
        let dismissed = sheets.sheets.count
        sheets.endSheet(other, returnCode: .OK)
        let after = (sheets.attachedSheet == nil, sheets.sheets.isEmpty)

        // Assert
        #expect(queued.0)
        #expect(queued.1 == 2)
        #expect(dismissed == 1)
        #expect(answers == [.cancelled])
        #expect(after.0)
        #expect(after.1)
    }

    /// A details sheet the scope attaches while another account's message shows waits in the queue; the account's
    /// departure ends it there and runs its end, so once the message ends the window shows no sheet of the account that
    /// left.
    @Test func aDetailsSheetQueuedBehindAnAlertEndsWithItsAccount() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let alert = Self.sheet()
        sheets.begin(alert, on: window) { _ in }
        let scope = AccountUIScope(
            account: Self.account, prompts: SheetPrompts(sheets: sheets, windows: .unrequested), presentation: .onScreen, tasks: ModelTasks(), sheets: sheets,
            screen: WindowScreenPlacement(environment: [:], screens: { [] }), windows: .unrequested)
        let details = Self.sheet()
        var ended = 0
        scope.attach(details, to: window, as: .detailsSheet) { ended += 1 }
        let queued = (sheets.attachedSheet === alert, sheets.sheets.contains { $0 === details })

        // Act
        scope.tearDown()
        let afterDeparture = sheets.sheets.contains { $0 === details }
        sheets.endSheet(alert, returnCode: .alertFirstButtonReturn)
        let after = (sheets.attachedSheet == nil, sheets.sheets.isEmpty)

        // Assert
        #expect(queued.0)
        #expect(queued.1)
        #expect(afterDeparture == false)
        #expect(ended == 1)
        #expect(after.0)
        #expect(after.1)
    }

    /// At a quit, what loses nothing goes and what holds work stays until the person chose to quit over it (DESIGN.md
    /// 3.30.4, `FabricApplication`): the first-run pages (shown, the sheet after every sign-in, whose close is the one
    /// that ends a wait for another device) and the details sheet queued behind them end as Cancel ends them, each heard
    /// once, while a question queued behind both stays; quitting over the question ends it too, answering cancelled
    /// once; the call surfaces, a window of
    /// their own, stay; the scope stays live; and a quit sheet begun next is the one shown, not queued.
    @Test func closingForQuitEndsWhatLosesNothingFirstAndTheRestOnlyWhenQuittingOverIt() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let scope = AccountUIScope(
            account: Self.account, prompts: prompts, presentation: .onScreen, tasks: ModelTasks(), sheets: sheets,
            screen: WindowScreenPlacement(environment: [:], screens: { [] }), windows: .unrequested)
        let pages = Self.sheet()
        var pagesEnded = 0
        scope.attach(pages, to: window, as: .firstRun) { pagesEnded += 1 }
        let details = Self.sheet()
        var detailsEnded = 0
        scope.attach(details, to: window, as: .detailsSheet) { detailsEnded += 1 }
        var answers: [PromptAnswer] = []
        scope.confirm(Self.question, on: window) { answers.append($0) }
        var callClosed = 0
        scope.own(.callSurfaces) { callClosed += 1 }
        let before = (sheets.attachedSheet === pages, sheets.sheets.count)

        // Act
        scope.closeForQuit(everything: false)
        let losesNothing = (sheets.sheets.count, scope.presented, detailsEnded, answers, pagesEnded)
        scope.closeForQuit(everything: true)
        let after = (sheets.sheets.isEmpty, scope.presented, scope.isLive)
        let quitSheet = Self.sheet()
        sheets.begin(quitSheet, on: window)
        let shown = sheets.attachedSheet === quitSheet

        // Assert
        #expect(before.0)
        #expect(before.1 == 3)
        #expect(losesNothing.0 == 1)
        #expect(Set(losesNothing.1) == [.question, .callSurfaces])
        #expect(losesNothing.2 == 1)
        #expect(losesNothing.3.isEmpty)
        #expect(losesNothing.4 == 1)
        #expect(after.0)
        #expect(after.1 == [.callSurfaces])
        #expect(after.2)
        #expect(detailsEnded == 1)
        #expect(pagesEnded == 1)
        #expect(answers == [.cancelled])
        #expect(callClosed == 0)
        #expect(shown)
    }

    /// A refused moderation's alert titles what did not happen and puts the reason under it, as Slack's one-button alert
    /// does, never one bold title holding both (C-425).
    @Test func aTitledMessageShowsItsDetailUnderTheTitle() throws {
        // Arrange
        let window = WindowScreenShowTests.recorder()
        let sheets = QueuedSheets()
        let screens = [WindowScreenShowTests.farExternal, WindowScreenShowTests.farBuiltin]
        let prompts = SheetPrompts(sheets: sheets, windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { screens })))

        // Act
        prompts.inform("Fabric couldn't ban Field Reviewer.", detail: "You are not allowed to do that here.", on: window)
        let sheet = try #require(sheets.sheets.first?.contentViewController as? PromptSheet)
        let form = try #require(sheet.sheet)
        let texts = Self.views(of: NSTextField.self, in: form.body).map(\.stringValue)

        // Assert
        #expect(form.titleLabel.stringValue == "Fabric couldn't ban Field Reviewer.")
        #expect(texts.contains("You are not allowed to do that here."), "\(texts)")
        #expect(sheet.buttons.map(\.title) == ["OK"])
    }

    /// The views of `type` under `root`, depth first.
    static func views<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        root.subviews.flatMap { ([$0 as? View].compactMap { $0 }) + views(of: type, in: $0) }
    }

    /// Forward… opens with no conversation chosen, so Forward stays off until the user picks one (B-76).
    @Test func forwardWaitsForAChosenConversation() throws {
        // Arrange
        let window = WindowScreenShowTests.recorder()
        let sheets = QueuedSheets()
        let screens = [WindowScreenShowTests.farExternal, WindowScreenShowTests.farBuiltin]
        let prompts = SheetPrompts(sheets: sheets, windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { screens })))
        let choices = [ConversationChoice(room: try RoomId("!plans:fabric.test"), name: "Plans"),
                       ConversationChoice(room: try RoomId("!notes:fabric.test"), name: "Notes")]

        // Act
        prompts.chooseConversation(from: choices, on: window) { _ in }
        let shown = sheets.sheets.first?.contentViewController as? PromptSheet
        let sheet = try #require(shown)

        // Assert
        #expect(sheet.confirmButton?.isEnabled == false)
    }

    /// Forward… shows the message it forwards above the conversations, its sender, time and words, so the person sees
    /// what goes where without remembering the row (B-80).
    @Test func forwardShowsTheMessageItForwards() throws {
        // Arrange
        let window = WindowScreenShowTests.recorder()
        let sheets = QueuedSheets()
        let screens = [WindowScreenShowTests.farExternal, WindowScreenShowTests.farBuiltin]
        let prompts = SheetPrompts(sheets: sheets, windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { screens })))
        let choices = [ConversationChoice(room: try RoomId("!plans:fabric.test"), name: "Plans")]
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:fabric.test", time: "9:23 AM", text: "Travel plans for Tuesday")

        // Act
        prompts.chooseConversation(from: choices, about: ForwardSubject(preview: preview, room: nil, avatars: nil), on: window) { _ in }
        let sheet = try #require(sheets.sheets.first?.contentViewController as? PromptSheet)
        let shown = Self.views(of: MessageTargetPreviewView.self, in: sheet.view)

        // Assert
        #expect(shown.count == 1)
        #expect(shown.first?.accessibilityLabel() == "Noor Haddad, 9:23 AM, Travel plans for Tuesday")
        #expect(sheet.confirmButton?.isEnabled == false)
    }

    /// Forward…'s message stands above the conversations' pop-up, whole and apart from it, and Forward is not the
    /// default button while it cannot act: it takes Return only once a conversation is chosen (B-76: the disabled
    /// Forward wore the default button's ring; the message's words were drawn over the pop-up).
    @Test func forwardsMessageStandsApartAndForwardIsNoDefaultUntilChosen() throws {
        // Arrange
        let window = WindowScreenShowTests.recorder()
        let sheets = QueuedSheets()
        let screens = [WindowScreenShowTests.farExternal, WindowScreenShowTests.farBuiltin]
        let prompts = SheetPrompts(sheets: sheets, windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { screens })))
        let choices = [ConversationChoice(room: try RoomId("!plans:fabric.test"), name: "Plans"),
                       ConversationChoice(room: try RoomId("!notes:fabric.test"), name: "Notes")]
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:fabric.test", time: "9:23 AM", text: "Travel plans for Tuesday")
        prompts.chooseConversation(from: choices, about: ForwardSubject(preview: preview, room: nil, avatars: nil), on: window) { _ in }
        let sheet = try #require(sheets.sheets.first?.contentViewController as? PromptSheet)
        sheet.view.layoutSubtreeIfNeeded()
        let card = try #require(Self.views(of: MessageTargetPreviewView.self, in: sheet.view).first)
        let popUp = try #require(Self.views(of: NSPopUpButton.self, in: sheet.view).first)
        let cardFrame = sheet.view.convert(card.bounds, from: card)
        let popUpFrame = sheet.view.convert(popUp.bounds, from: popUp)
        let keyBefore = sheet.confirmButton?.keyEquivalent
        let ringBefore = sheet.confirmButton?.drawsFocusRing

        // Act
        popUp.selectItem(at: popUp.numberOfItems - 1)
        popUp.sendAction(popUp.action, to: popUp.target)
        let keyAfter = sheet.confirmButton?.keyEquivalent
        let enabledAfter = sheet.confirmButton?.isEnabled
        let ringAfter = sheet.confirmButton?.drawsFocusRing

        // Assert
        #expect(cardFrame.height >= 40 && cardFrame.width >= 200, "\(cardFrame)")
        #expect(!cardFrame.intersects(popUpFrame), "\(cardFrame) \(popUpFrame)")
        #expect(keyBefore == "" && ringBefore == false, "\(String(describing: keyBefore)) \(String(describing: ringBefore))")
        #expect(ringAfter == true)
        #expect(enabledAfter == true && keyAfter == "\r", "\(String(describing: keyAfter))")
    }

    /// With a run that asks for no display, a prompt asked on a window that is not on screen (closed, miniaturised,
    /// hidden with the app, or never shown) begins its sheet on that window as it is, as it always did: a question, a
    /// question with an option, a message, New Message's and Forward…'s prompts each wait on their sheet, none is
    /// cancelled or dropped, and the window is not brought forward (AppKit runs a sheet begun on a closed window at once
    /// as a window of its own, and one on a miniaturised or hidden window when the window comes back).
    @Test func aPromptOnAWindowThatIsNotOnScreenBeginsThereWhenTheRunAsksForNoDisplay() throws {
        // Arrange
        let window = WindowScreenShowTests.recorder()
        let sheets = QueuedSheets()
        let screens = [WindowScreenShowTests.farExternal, WindowScreenShowTests.farBuiltin]
        let prompts = SheetPrompts(sheets: sheets, windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { screens })))
        let option = ConfirmationOption(title: "Leave conversations", line: "", isOn: false)
        let choices = [ConversationChoice(room: try RoomId("!plans:fabric.test"), name: "Plans")]
        var answers: [String] = []

        // Act
        let asked = [
            prompts.confirm(Self.question, on: window) { answers.append("\($0)") },
            prompts.confirm(Self.question, option: option, on: window) { answer, _ in answers.append("\(answer)") },
            prompts.inform("The file was not sent.", on: window),
            prompts.askForLink(text: "", on: window) { answers.append("\($0)") },
            prompts.chooseConversation(from: choices, on: window) { answers.append("\($0)") },
        ]

        // Assert
        #expect(window.isVisible == false)
        #expect(sheets.sheets.count == 5)
        #expect(asked.allSatisfy { $0.isShown })
        #expect(answers.isEmpty)
        #expect(window.orderedAt.isEmpty)
    }

    /// A yes-or-no question.
    static let question = Confirmation(message: "Leave the conversation?", detail: "", confirmTitle: "Leave")

    /// A window that is never ordered on screen.
    static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// A plain sheet window.
    static func sheet() -> SheetWindow {
        let sheet = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        return sheet
    }
}

extension PromptWindows {
    /// For a run that asks for no display, whatever the Mac's displays: no window is ever brought forward.
    static var unrequested: PromptWindows {
        PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { [] }))
    }
}

/// One window's sheets held as AppKit holds them: the first begun shows, the ones begun after it wait in order, ending
/// one (shown or queued) takes it out and answers its handler, and ending a sheet the window does not hold does
/// nothing.
@MainActor
final class QueuedSheets: WindowSheets, SheetHolding {
    /// The sheets held: the one shown, then the queue.
    private(set) var sheets: [NSWindow] = []
    /// The handlers of the sheets held, by their windows.
    private var handlers: [ObjectIdentifier: @MainActor (NSApplication.ModalResponse) -> Void] = [:]

    /// The sheet shown.
    var attachedSheet: NSWindow? {
        sheets.first
    }

    /// Queues `sheet`.
    func begin(_ sheet: SheetWindow, on window: NSWindow) {
        sheets.append(sheet)
    }

    /// Queues `sheet`, `ended` answering it.
    func begin(_ sheet: SheetWindow, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        sheets.append(sheet)
        handlers[ObjectIdentifier(sheet)] = ended
    }

    /// These sheets.
    func holder(of window: NSWindow) -> any SheetHolding {
        self
    }

    /// Takes `sheet` out, shown or queued, and answers its handler with `returnCode`.
    func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard let index = sheets.firstIndex(where: { $0 === sheet }) else {
            return
        }
        sheets.remove(at: index)
        handlers.removeValue(forKey: ObjectIdentifier(sheet))?(returnCode)
    }
}
