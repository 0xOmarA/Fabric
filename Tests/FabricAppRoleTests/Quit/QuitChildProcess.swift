import AppKit
import FabricAppRole
import FabricPlatform
import FabricTestBeeps
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The child side of `QuitPathTests`: it runs only in a process `QuitChild.run` started for its scenario, and does
/// nothing in an ordinary run. It names `FabricApplication` before anything else creates the shared application, so
/// AppKit's `terminate:` here is the app's. The windows lie off every display and the process never activates, so
/// nothing shows on the Mac's screens and nothing takes the focus.
@MainActor
@Suite(.serialized)
struct QuitChildProcess {
    /// Runs the scenario and writes `QuitOutcome` into the folder the parent named.
    @Test(.enabled(if: QuitScenario.current != nil))
    func childQuits() throws {
        // Arrange
        let scenario = try #require(QuitScenario.current)
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment[QuitChild.folderVariable]))
        let fabric = try #require(FabricApplication.shared as? FabricApplication)
        _ = fabric.setActivationPolicy(.accessory)
        fabric.bringForward = {}
        let delegate = RecordingQuitDelegate()
        fabric.delegate = delegate
        let bindings = ShortcutBindings()
        let rebound = MenuKeyEquivalent("j", [.command, .control, .option])
        if scenario == .assignedKey {
            try #require(bindings.set([rebound], for: WindowShortcuts.quit) == .available)
        }
        let menu = MainMenuBuilder.build(bindings: bindings)
        fabric.mainMenu = menu.menu
        fabric.finishLaunching()
        let window = Self.offscreenWindow()
        if scenario == .assignedKey {
            try #require(!fabric.isActive && window.frame.origin == OffscreenWindow.origin, "window at \(window.frame), active \(fabric.isActive)")
        }
        let preparation = StandInPreparation(questionShows: scenario == .quitQuestionShows)
        fabric.quitPreparation = preparation
        Self.attachSheet(for: scenario, to: window, preparation: preparation)
        RunLoopPump.until { window.attachedSheet != nil || [.noSheet, .assignedKey, .textBeingEdited].contains(scenario) }
        var staleKeyWasHandled = false

        // Act
        let beepsBefore = fabric_test_beeps_heard()
        _ = AppKitBeeps.expecting {
            if scenario == .logOutWithAForm {
                Self.sendQuitEvent(reason: OSType(kAELogOut))
            } else if scenario == .quitEventWithAForm {
                Self.sendQuitEvent(reason: nil)
            } else if scenario == .assignedKey {
                staleKeyWasHandled = Self.press(MenuKeyEquivalent("q", [.command]), keyCode: 12, in: fabric)
                Self.press(rebound, keyCode: 38, in: fabric)
            } else {
                Self.press(MenuKeyEquivalent("q", [.command]), keyCode: 12, in: fabric)
            }
            RunLoopPump.until { !delegate.asked.isEmpty || QuitQuestionOverSheet.find(in: fabric.windows) != nil }
            RunLoopPump.settle()
        }
        let asked = delegate.asked
        let question = QuitQuestionOverSheet.find(in: fabric.windows)
        var askedAfterAnswering: [String] = []
        if let question {
            question.performClick(nil)
            RunLoopPump.until { delegate.asked.count > asked.count }
            askedAfterAnswering = Array(delegate.asked.dropFirst(asked.count))
        }
        RunLoopPump.settle()
        let outcome = QuitOutcome(
            asked: asked, askedOverTheSheet: question != nil, askedAfterAnswering: askedAfterAnswering,
            sheetsLeft: delegate.sheetsWhenLastAsked ?? fabric.windows.filter { $0.sheetParent == nil && $0.attachedSheet != nil }.count,
            beeps: Int(fabric_test_beeps_heard() - beepsBefore))
        try JSONEncoder().encode(outcome).write(to: folder.appending(path: QuitChild.resultName))

        // Assert
        #expect(!staleKeyWasHandled)
        #expect(outcome == scenario.expected)
    }

    /// A titled window placed far off every display and ordered in without activating the process.
    static func offscreenWindow() -> NSWindow {
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 480, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(OffscreenWindow.origin)
        window.orderFrontRegardless()
        return window
    }

    /// Attaches the sheet `scenario` has to `window`, telling `preparation` which ones lose nothing.
    static func attachSheet(for scenario: QuitScenario, to window: NSWindow, preparation: StandInPreparation) {
        switch scenario {
        case .noSheet, .assignedKey:
            break
        case .textBeingEdited:
            let field = NSTextField(string: "a message being typed")
            window.contentView?.addSubview(field)
            window.makeFirstResponder(field)
        case .firstRunPages:
            let sheet = Self.sheetWindow(title: "Verify This Mac")
            preparation.losesNothing.append(sheet)
            window.beginSheet(sheet)
        case .formWithWork, .logOutWithAForm, .quitQuestionShows, .quitEventWithAForm:
            window.beginSheet(Self.sheetWindow(title: "Add Contact"))
        case .settingsSheet:
            window.contentViewController = NSHostingController(rootView: SettingsSheetHost())
        case .alertSheet:
            let alert = NSAlert()
            alert.messageText = "Leave “Design”?"
            alert.addButton(withTitle: "Leave")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { _ in }
        }
    }

    /// A `SheetWindow`, as the first-run pages and the forms use, titled `title`.
    static func sheetWindow(title: String) -> SheetWindow {
        let sheet = SheetWindow(contentViewController: NSHostingController(rootView: Text(title).frame(width: 320, height: 160)))
        sheet.title = title
        return sheet
    }

    /// Delivers Quit's current key directly to the isolated application's menu.
    @discardableResult
    static func press(_ key: MenuKeyEquivalent, keyCode: UInt16, in application: NSApplication) -> Bool {
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: 0, context: nil, characters: key.key,
                charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: keyCode)
        else {
            return false
        }
        return application.mainMenu?.performKeyEquivalent(with: event) == true
    }

    /// The quit Apple event sent to this process: with `reason` loginwindow's at a log out, without one the Dock's Quit's.
    static func sendQuitEvent(reason: OSType?) {
        let target = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            event.setAttribute(NSAppleEventDescriptor(typeCode: reason), forKeyword: AEKeyword(kAEQuitReason))
        }
        _ = try? event.sendEvent(options: [.waitForReply], timeout: 5)
    }
}

/// The application delegate of a child: it records each termination request AppKit asks about and cancels it.
@MainActor
final class RecordingQuitDelegate: NSObject, NSApplicationDelegate {
    /// The requests asked about, in order.
    private(set) var asked: [String] = []
    /// How many sheets were attached when AppKit last asked.
    private(set) var sheetsWhenLastAsked: Int?

    /// Records the request and the sheets attached now, and cancels it, so the child goes on.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        sheetsWhenLastAsked = sender.windows.filter { $0.sheetParent == nil && $0.attachedSheet != nil }.count
        switch TerminationRequest.current() {
        case .quitFabric: asked.append("quitFabric")
        case .sessionEnds: asked.append("sessionEnds")
        }
        return .terminateCancel
    }
}

/// The composition's part of a quit, standing in: it ends the sheets that lose nothing and says whether the quit question
/// shows.
@MainActor
final class StandInPreparation: QuitPreparing {
    /// Whether the quit question shows.
    let questionShows: Bool
    /// The sheets it takes down without asking.
    var losesNothing: [NSWindow] = []

    /// A stand-in whose quit question shows when `questionShows`.
    init(questionShows: Bool) {
        self.questionShows = questionShows
    }

    /// Whether the quit question shows.
    func bringQuitQuestionForward() -> Bool {
        questionShows
    }

    /// Ends the sheets that lose nothing.
    func takeDownForQuit(everything: Bool) {
        for sheet in losesNothing {
            sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
        }
        losesNothing = []
    }

    /// Asks over `sheet` in the app's own confirm dialog, with the general sentence.
    func askToQuit(over sheet: NSWindow, answer: @escaping @MainActor (Bool) -> Void) {
        let question = Confirmation(
            message: AppCopy.quitWithSheetTitle, detail: AppCopy.quitWithSheet(named: sheet.title), confirmTitle: AppCopy.quitWithSheetQuit,
            destructive: true)
        prompts.confirm(question, on: sheet) { answer($0 == .confirmed) }
    }

    /// The app's own prompts, beginning their sheets through AppKit.
    private let prompts = SheetPrompts(windows: PromptWindows(screen: WindowScreenPlacement(environment: [:], screens: { [] })))
}

/// A view that presents a Settings sheet (`FormSheet`) as SwiftUI presents it, attached to its window.
struct SettingsSheetHost: View {
    /// Whether the sheet shows.
    @State private var shown = true

    var body: some View {
        Color.clear.frame(width: 480, height: 360).sheet(isPresented: $shown) {
            FormSheet("Add Contact", close: { shown = false }) {
                Text("someone@example.org")
            } footer: {
                EmptyView()
            }
        }
    }
}

/// The question Quit asks over an open sheet, found by its Quit button.
@MainActor
enum QuitQuestionOverSheet {
    /// The Quit button of the question attached on top of a sheet, if one shows.
    static func find(in windows: [NSWindow]) -> NSButton? {
        for window in windows where window.sheetParent != nil && isQuestion(window) {
            if let button = button(titled: AppCopy.quitWithSheetQuit, in: window.contentView) {
                return button
            }
        }
        return nil
    }

    /// Whether `window` is the question: the app's confirm dialog takes its title as the window's (`PromptSheet`).
    private static func isQuestion(_ window: NSWindow) -> Bool {
        window.title == AppCopy.quitWithSheetTitle
    }

    /// The button titled `title` under `view`.
    private static func button(titled title: String, in view: NSView?) -> NSButton? {
        guard let view else {
            return nil
        }
        if let button = view as? NSButton, button.title == title {
            return button
        }
        for subview in view.subviews {
            if let found = button(titled: title, in: subview) {
                return found
            }
        }
        return nil
    }
}

/// Runs the main run loop, which AppKit's sheets, menus and Apple events need, for a bounded number of short turns.
@MainActor
enum RunLoopPump {
    /// Turns the run loop until `done` holds, at most 200 turns of 25 ms.
    static func until(_ done: () -> Bool) {
        var turns = 0
        while !done(), turns < 200 {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
            turns += 1
        }
    }

    /// Turns the run loop 20 more times, so animations and queued sheets settle.
    static func settle() {
        for _ in 0..<20 {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
        }
    }
}

/// A window AppKit leaves where it was put: a titled window is otherwise moved onto a screen when it is made and
/// when it is ordered in, so the child's window would show on the person's display.
final class OffscreenWindow: NSWindow {
    /// Where every child window sits: far beyond any display.
    static let origin = NSPoint(x: -30_000, y: -30_000)

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
