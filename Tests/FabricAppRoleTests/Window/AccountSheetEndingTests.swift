import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// What takes an account's sheets down on the window (DESIGN.md 3.19): the running app's alerts (`SheetPrompts`, which
/// the account's scope dismisses) and the details sheet the scope attaches. AppKit shows the first sheet begun on a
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
    /// dismissed New Message prompt end theirs, the window keeping no sheet.
    @Test func dismissingAShownAlertEndsItsSheet() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets)
        var answers: [PromptAnswer] = []
        var people: [PersonAnswer] = []
        let question = prompts.confirm(Self.question, on: window) { answers.append($0) }
        let shown = (sheets.attachedSheet != nil, question.isShown)

        // Act
        question.dismiss()
        let afterQuestion = sheets.sheets.isEmpty
        let message = prompts.inform("The account left.", on: window)
        let messageShown = sheets.sheets.count
        message.dismiss()
        let afterMessage = sheets.sheets.isEmpty
        let person = prompts.askForPerson(on: window) { people.append($0) }
        let personShown = sheets.sheets.count
        person.dismiss()
        let afterPerson = sheets.sheets.isEmpty

        // Assert
        #expect(shown.0)
        #expect(shown.1)
        #expect(afterQuestion)
        #expect(answers == [.cancelled])
        #expect(messageShown == 1)
        #expect(afterMessage)
        #expect(personShown == 1)
        #expect(afterPerson)
        #expect(people == [.cancelled])
    }

    /// A question asked while another sheet shows waits in the window's queue; dismissed there, it leaves the queue, so
    /// once the other sheet ends no alert of the departed account comes up.
    @Test func dismissingAQueuedAlertTakesItOutOfTheQueue() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let other = Self.sheet()
        sheets.begin(other, on: window)
        let prompts = SheetPrompts(sheets: sheets)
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

    /// A details sheet the scope attaches while an alert shows waits in the queue; the account's departure ends it there
    /// and runs its end, so once the alert ends the window shows no sheet of the account that left.
    @Test func aDetailsSheetQueuedBehindAnAlertEndsWithItsAccount() {
        // Arrange
        let window = Self.window()
        let sheets = QueuedSheets()
        let alert = NSAlert()
        alert.messageText = "Another account's message"
        sheets.begin(alert, on: window) { _ in }
        let scope = AccountUIScope(account: Self.account, prompts: SheetPrompts(sheets: sheets), presentation: .onScreen, tasks: ModelTasks(), sheets: sheets)
        let details = Self.sheet()
        var ended = 0
        scope.attach(details, to: window, as: .detailsSheet) { ended += 1 }
        let queued = (sheets.attachedSheet === alert.window, sheets.sheets.contains { $0 === details })

        // Act
        scope.tearDown()
        let afterDeparture = sheets.sheets.contains { $0 === details }
        sheets.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
        let after = (sheets.attachedSheet == nil, sheets.sheets.isEmpty)

        // Assert
        #expect(queued.0)
        #expect(queued.1)
        #expect(afterDeparture == false)
        #expect(ended == 1)
        #expect(after.0)
        #expect(after.1)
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
    static func sheet() -> NSWindow {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        return sheet
    }
}

/// One window's sheets held as AppKit holds them: the first begun shows, the ones begun after it wait in order, ending
/// one (shown or queued) takes it out and answers its alert's handler, and ending a sheet the window does not hold does
/// nothing.
@MainActor
final class QueuedSheets: WindowSheets, SheetHolding {
    /// The sheets held: the one shown, then the queue.
    private(set) var sheets: [NSWindow] = []
    /// The handlers of the alerts held, by their windows.
    private var handlers: [ObjectIdentifier: @MainActor (NSApplication.ModalResponse) -> Void] = [:]

    /// The sheet shown.
    var attachedSheet: NSWindow? {
        sheets.first
    }

    /// Queues `sheet`.
    func begin(_ sheet: NSWindow, on window: NSWindow) {
        sheets.append(sheet)
    }

    /// Queues `alert`'s window, `ended` answering it.
    func begin(_ alert: NSAlert, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        sheets.append(alert.window)
        handlers[ObjectIdentifier(alert.window)] = ended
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
