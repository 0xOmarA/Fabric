package import AppKit
internal import FabricPlatform
internal import FabricUI

/// The app role's application object (PN 1.10.4; DESIGN.md 3.30.4): Quit always does something the person can see.
///
/// AppKit's `terminate:` refuses outright while a sheet is attached to a window: it plays the alert sound, logs "App
/// termination blocked by modal sheet" and stops before it asks the delegate. Every route to quitting passes through it
/// (⌘Q and Fabric › Quit Fabric, the Dock's Quit, a quit Apple event, and log out, restart and shut down, whose quit
/// AppKit cancels so that the Mac's log out stalls), so while the first-run pages or any other sheet showed, quitting did
/// nothing (the owner's work Mac, rows L3 and B19, 2026-11-13). This object decides before AppKit's own `terminate:`:
///
/// | Request | What it does |
/// |---|---|
/// | The session ends | Every sheet is ended as Cancel ends it and AppKit terminates: nothing may hold the session's end up. |
/// | Quit, the quit question shows | The question comes to the front; nothing else happens. |
/// | Quit, an act the person confirmed is still being saved | The interface asks first (`QuitPreparing.askToQuitLosingActs(answer:)`): quitting now may lose it; Quit goes on as below, Cancel leaves everything as it was. |
/// | Quit, sheets that lose nothing | The interface takes them down (`QuitPreparing.takeDownForQuit(everything:)`): the first-run pages and their wait for another device, the conversation's details, informing messages, menus, cards and suggestions; then AppKit terminates. |
/// | Quit, a sheet holding work remains | Fabric comes to the front and the interface asks once, attached on top of that sheet, in its own confirm dialog (`QuitPreparing.askToQuit(over:answer:)`), whether to quit and lose what is in it; Quit ends every sheet and terminates, Cancel leaves everything as it was. |
///
/// AppKit's own `terminate:` therefore runs only once no sheet is attached, so it never refuses and never sounds. A quit
/// Apple event (the Dock's Quit, a script, loginwindow at a log out) does not reach `terminate:` through AppKit's own
/// handler, which refuses it first while a sheet is attached; so once AppKit installed its handlers this object answers
/// the quit event itself, through `terminate:`, while the event is the current one, so its log-out reason still reads
/// (`TerminationRequest.current()`). The
/// object is the shared application only when `AppRole.run()` names it first (`FabricApplication.shared`); the bundle's
/// `NSPrincipalClass` stays `NSApplication`, which AppKit reads only when it starts the app itself.
///
/// ```swift
/// let application = FabricApplication.shared
/// (application as? FabricApplication)?.quitPreparation = composition
/// ```
package final class FabricApplication: NSApplication {
    /// The app's Accessibility children without a sheet shown at once over the main window, which is read as that
    /// window's sheet (`ShellWindow.accessibilityChildren()`), as AppKit's sheets are.
    override package func accessibilityChildren() -> [Any]? {
        super.accessibilityChildren()?.filter { !SheetWindow.isPresentedSheet($0) }
    }

    /// The app's windows for Accessibility, without a sheet shown at once over the main window.
    override package func accessibilityWindows() -> [Any]? {
        super.accessibilityWindows()?.filter { !SheetWindow.isPresentedSheet($0) }
    }

    /// What the interface takes down or brings forward for a quit; set once the interface runs.
    package weak var quitPreparation: (any QuitPreparing)?
    /// Brings Fabric to the front for its question about an open sheet (the running app activates itself; a test
    /// process never takes the focus).
    package var bringForward: @MainActor () -> Void = { NSApplication.shared.activate() }
    /// The sheet the question about an open sheet is attached to, while it shows; nil once either is gone.
    private weak var askingOver: NSWindow?
    /// Whether the person chose to quit over acts still being saved: the quit that follows asks no more about them.
    private var actsAsked = false
    /// Whether the question about acts still being saved shows.
    private var askingAboutActs = false

    /// Gives composing text and hosted sheet controls the first chance at their keys.
    override package func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let responder = keyWindow?.firstResponder,
           (responder as? any NSTextInputClient)?.hasMarkedText() == true {
            responder.keyDown(with: event)
            return
        }
        if event.type == .keyDown, let key = keyWindow, key.sheetParent != nil, key.takeHostedFormShortcut(event) {
            return
        }
        super.sendEvent(event)
    }

    /// Find Next and Find Previous step the results page while it is open in the key window, or, while Fabric has no key
    /// window (never brought forward, an assistive application choosing the menu item), in the main window or else the
    /// one window that has it open (`FindStepTarget`), for the menu's enabling as for the choice; every other action finds
    /// its target as AppKit finds it.
    override package func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        if target == nil, let stepping = FindStepTarget.target(for: action, from: sender, in: findWindow(for: sender)) {
            return stepping
        }
        return super.target(forAction: action, to: target, from: sender)
    }

    /// Sends Find Next and Find Previous to `FindStepTarget` while the results page is open in the key window; every
    /// other action as AppKit sends it.
    override package func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if target == nil, let stepping = FindStepTarget.target(for: action, from: sender, in: findWindow(for: sender)) {
            return super.sendAction(action, to: stepping, from: sender)
        }
        return super.sendAction(action, to: target, from: sender)
    }

    /// The window a Find Next or Find Previous from `sender` acts in: the key window, else the main window, else the one
    /// window whose results page is open.
    private func findWindow(for sender: Any?) -> NSWindow? {
        keyWindow ?? mainWindow ?? FindStepTarget.steppingWindow(among: windows, from: sender)
    }

    /// Takes the next event as AppKit does; a test copy whose in-app driver listens counts the mouse buttons' presses
    /// and releases here, where every one the process receives passes, a control's tracking loop's too (`SuiteClicks`).
    override package func nextEvent(
        matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue deqFlag: Bool
    ) -> NSEvent? {
        let event = super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
        if deqFlag, let event {
            SuiteClicks.count(event)
        }
        return event
    }

    /// Launches as AppKit does, then answers the quit Apple event itself.
    override package func finishLaunching() {
        super.finishLaunching()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(quitEvent(_:withReplyEvent:)), forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEQuitApplication))
    }

    /// A quit Apple event: the quit as the table above says, by its reason.
    @objc private func quitEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        terminate(nil)
    }

    /// Finishes AppKit termination after the rehearsal has drained the runtime.
    func completeRehearsalQuit() { super.terminate(nil) }

    /// Deals with the attached sheets as the table above says, then terminates as AppKit does when nothing is attached.
    override package func terminate(_ sender: Any?) {
        switch TerminationRequest.current() {
        case .sessionEnds:
            quitPreparation?.takeDownForQuit(everything: true)
            endEverySheet()
            super.terminate(sender)
        case .quitFabric:
            if quitPreparation?.bringQuitQuestionForward() == true {
                return
            }
            if let askingOver {
                bringForward()
                (askingOver.attachedSheet ?? askingOver).makeKeyAndOrderFront(nil)
                return
            }
            if let quitPreparation, !actsAsked, quitPreparation.confirmedActsBeingSaved() > 0 {
                askAboutActs(of: quitPreparation, sender: sender)
                return
            }
            actsAsked = false
            quitPreparation?.takeDownForQuit(everything: false)
            guard let open = SheetsAtQuit.innermostAttached(in: windows) else {
                super.terminate(sender)
                return
            }
            guard let quitPreparation else {
                endEverySheet()
                super.terminate(sender)
                return
            }
            ask(over: open, of: quitPreparation, sender: sender)
        }
    }

    /// Has `preparation` ask whether to quit while an act the person confirmed is still being saved; Quit goes on with the
    /// quit, Cancel leaves everything as it was. A second Quit while it shows does nothing more.
    private func askAboutActs(of preparation: any QuitPreparing, sender: Any?) {
        guard !askingAboutActs else {
            return
        }
        askingAboutActs = true
        bringForward()
        preparation.askToQuitLosingActs { [weak self] quit in
            guard let self else {
                return
            }
            self.askingAboutActs = false
            guard quit else {
                return
            }
            self.actsAsked = true
            self.terminate(sender)
        }
    }

    /// Has `preparation` ask, attached on top of `sheet`, whether to quit and lose what it holds.
    private func ask(over sheet: NSWindow, of preparation: any QuitPreparing, sender: Any?) {
        askingOver = sheet
        bringForward()
        preparation.askToQuit(over: sheet) { [weak self] quit in
            guard let self else {
                return
            }
            self.askingOver = nil
            guard quit else {
                return
            }
            self.quitPreparation?.takeDownForQuit(everything: true)
            self.endEverySheet()
            self.terminate(sender)
        }
    }

    /// Ends every sheet of every window, the innermost first, as Cancel ends it.
    private func endEverySheet() {
        for window in windows where window.sheetParent == nil {
            SheetsAtQuit.end(sheetsOf: window)
        }
    }
}

/// What the interface does for a quit before AppKit's own `terminate:` (`FabricApplication`).
@MainActor
package protocol QuitPreparing: AnyObject {
    /// Brings the quit question to the front when it shows; whether it does.
    func bringQuitQuestionForward() -> Bool
    /// Takes down the interface's sheets, forms and menus that lose nothing, or with `everything` all of them.
    func takeDownForQuit(everything: Bool)
    /// Asks once, attached on top of `sheet`, whether to quit and lose what it holds ("Quit Fabric?", what is lost in the
    /// sheet's own words where the interface knows them, Cancel and Quit); `answer` hears whether the person chose Quit.
    func askToQuit(over sheet: NSWindow, answer: @escaping @MainActor (Bool) -> Void)
    /// How many acts the person confirmed are still being recorded into their account's queue
    /// (`AccountUIScope.record(_:then:)`); none where the interface records nothing.
    func confirmedActsBeingSaved() -> Int
    /// Asks whether to quit while an act the person confirmed is still being saved, which quitting now may lose;
    /// `answer` hears whether the person chose Quit.
    func askToQuitLosingActs(answer: @escaping @MainActor (Bool) -> Void)
}

extension QuitPreparing {
    /// None: an interface that records no confirmed act.
    package func confirmedActsBeingSaved() -> Int {
        0
    }

    /// Quits: nothing is being saved.
    package func askToQuitLosingActs(answer: @escaping @MainActor (Bool) -> Void) {
        answer(true)
    }
}

/// The windows' sheets at a quit.
@MainActor
package enum SheetsAtQuit {
    /// The innermost sheet attached to any of `windows`. A permitted sheet must be alone on its root window.
    package static func innermostAttached(in windows: [NSWindow], ignoring permitted: NSWindow? = nil) -> NSWindow? {
        for window in windows where window.sheetParent == nil {
            var sheet = window.attachedSheet
            if let sheet, sheet === permitted, sheet.attachedSheet == nil {
                continue
            }
            while let inner = sheet?.attachedSheet {
                sheet = inner
            }
            if let sheet {
                return sheet
            }
        }
        return nil
    }

    /// Ends `window`'s sheets, each sheet's own sheets first, as Cancel ends them; a sheet AppKit does not end stops the
    /// loop rather than spinning on it.
    package static func end(sheetsOf window: NSWindow) {
        while let sheet = window.attachedSheet {
            end(sheetsOf: sheet)
            window.endSheet(sheet, returnCode: .cancel)
            if window.attachedSheet === sheet {
                sheet.orderOut(nil)
                return
            }
        }
    }
}
