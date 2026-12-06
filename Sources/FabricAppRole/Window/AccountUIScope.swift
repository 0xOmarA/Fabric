package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricUI

/// Everything the window shows or acts on for one account, outside its main content (DESIGN.md 3.19): its windows
/// (View Source, the verification window), its sheets (the details and the forms on the main window, the
/// authentication dialogs on the window that asked), the right card's profile panel, its alerts and questions, the
/// containers that open windows of their own (the media viewers, the call window and ring mirror), and the work in
/// flight that ends in any of them (a store read, a server request).
///
/// Each account has one live scope in the window (`AccountScopes`), which its session takes as `AccountSession.ui` and
/// which Settings reaches for an account whose session is not open; nothing of the account reaches the screen except
/// through it: the window's presenters show through its methods, which register what they show, and lint L40 refuses
/// AppKit's presentation calls anywhere else in the app role and FabricUI unless `scripts/allow/L40.txt` names the
/// function and why it shows nothing of an account (the main window, Help, Export Logs) or which registered container
/// owns it (SwiftUI's sheets and alerts included).
///
/// When the account leaves (signed out or removed), `tearDown()` closes or dismisses everything registered, newest first,
/// and cancels the work in flight. The scope is dead from then on: a presentation that comes later (a read that ends
/// after the departure, a verification its relay still hands over, an answer to a dismissed question) is refused and
/// shows nothing, and the accounts that stay keep theirs.
///
/// ```swift
/// session.ui.spawn { ui in
///     let text = await read()
///     ui.open(SourceWindowController(event: id, text: text, account: key), as: .sourceWindow)
/// }
/// ```
@MainActor
package final class AccountUIScope {
    /// The account.
    package let account: AccountKey
    /// Whether the account is still signed in: false once `tearDown()` ran.
    package private(set) var isLive = true
    /// Asks the window's questions.
    private let prompts: any WindowPrompting
    /// Whether windows and sheets reach the screen.
    private let presentation: SurfacePresentation
    /// The display the run asks windows to open on (`WindowScreenPlacement`): each window is placed there before it
    /// shows.
    private let screen: WindowScreenPlacement
    /// The window's command work, which the work in flight runs in (so a test's `commandsSettled` waits for it).
    private let tasks: ModelTasks
    /// Where its sheets begin and which window holds them.
    private let sheets: any WindowSheets
    /// What brings an ordered-out window forward before a sheet begins on it (`PromptWindows`).
    private let windows: PromptWindows
    /// What shows now, by number.
    private var entries: [UInt64: AccountPresentation] = [:]
    /// The work in flight, by number.
    private var flights: [UInt64: ModelTask] = [:]
    /// The records of confirmed acts still being made (`record(_:then:)`): never cancelled by the quit, which waits for
    /// them (`recordsSettled()`).
    private var recordings: [UInt64: ModelTask] = [:]
    /// The waits for every record to be made (`recordsSettled()`), resumed once none is left.
    private var recordWaiters: [TrackedResumer<Void, Never>] = []
    /// The number of the last entry or flight.
    private var lastNumber: UInt64 = 0
    /// The presentations refused because the account had left, in order (tests and diagnostics).
    package private(set) var refusals: [AccountPresentationKind] = []

    /// The scope of `account`, asking through `prompts`, showing as `presentation` says on the display `screen` asks
    /// for, beginning its sheets through `sheets` once `windows` (the running app's over `screen` when nil) brought
    /// their window forward where it must, and running its work in `tasks`.
    package init(
        account: AccountKey, prompts: any WindowPrompting, presentation: SurfacePresentation, tasks: ModelTasks,
        sheets: any WindowSheets = AppKitSheets(), screen: WindowScreenPlacement = .process, windows: PromptWindows? = nil
    ) {
        self.account = account
        self.prompts = prompts
        self.presentation = presentation
        self.screen = screen
        self.tasks = tasks
        self.sheets = sheets
        self.windows = windows ?? .running(screen: screen)
    }

    /// What shows now, oldest first (tests and diagnostics).
    package var presented: [AccountPresentationKind] {
        entries.sorted { $0.key < $1.key }.map(\.value.kind)
    }

    /// The windows the account's sheets that show now were attached to (`attach`), oldest first (tests and diagnostics):
    /// where a sheet goes even where none is put on screen.
    package var sheetParents: [NSWindow] {
        entries.sorted { $0.key < $1.key }.compactMap(\.value.parent)
    }

    /// The work in flight (tests and diagnostics).
    package var inFlight: Int {
        flights.count
    }

    // MARK: Work in flight

    /// Runs `operation`, work that ends in something shown for the account (a read before a window opens, a request
    /// before a sheet), as a task of the window's command work; the account's departure cancels it, and whatever it
    /// shows through the scope after that is refused. Nothing runs once the account left.
    package func spawn(_ operation: sending @escaping @MainActor (AccountUIScope) async -> Void) {
        guard isLive else {
            refuse(.work)
            return
        }
        let number = next()
        // The task starts on a later turn of the main actor, so its handle is kept before it can end.
        flights[number] = tasks.spawnCancellable { [self] in
            await operation(self)
            flights[number] = nil
        }
    }

    /// Runs a confirmed act: `record` puts it into the account's queue (an inbox command, an owner intent) and is never
    /// cancelled by the quit, which waits for it before the account's owner stops (`recordsSettled()`), so an act the
    /// person confirmed in the instant before Quit is kept for the next owner to send; `follow` then runs with what was
    /// recorded as ordinary work in flight (following it to the server's answer, saying a refusal), which the quit
    /// cancels. The account's departure cancels both. `record` waits for the server only where the act cannot be
    /// recorded before the server answered (a new room address, which the room can name only once it is published):
    /// otherwise what waits belongs in `follow`. A record still being made is what Quit asks about first.
    package func record<Recorded: Sendable>(
        _ record: sending @escaping @MainActor () async -> Recorded, then follow: sending @escaping @MainActor (AccountUIScope, Recorded) async -> Void
    ) {
        guard isLive else {
            refuse(.work)
            return
        }
        let number = next()
        recordings[number] = tasks.spawnCancellable { [self] in
            let recorded = await record()
            recordings[number] = nil
            recordsMaybeSettled()
            spawn { ui in
                await follow(ui, recorded)
            }
        }
    }

    /// How many records of confirmed acts are still being made.
    package var recordsInProgress: Int {
        recordings.count
    }

    /// Returns once every record of a confirmed act begun so far is made.
    ///
    /// The wait is a tracked one (`TrackedContinuation`), which the record's own end resumes, so on a manual clock the
    /// quit's task parks there while the record waits for time rather than keeping the clock's activity busy; cancelling
    /// the waiting task ends it (the quit's bound passed).
    package func recordsSettled() async {
        while !recordings.isEmpty, !Task.isCancelled {
            await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
                recordWaiters.append(resumer)
            }
        }
    }

    /// Resumes the waits for records once none is left being made.
    private func recordsMaybeSettled() {
        guard recordings.isEmpty else {
            return
        }
        let waiters = recordWaiters
        recordWaiters = []
        waiters.forEach { $0.resume(returning: ()) }
    }

    // MARK: Windows and sheets

    /// Registers `kind`, which its owner shows and `close` takes down at the departure (the profile panel, the media
    /// viewers, the call surfaces, the composers' suggestions, an open menu, an open still reading); nil once the account
    /// left, and the owner shows nothing.
    @discardableResult
    package func own(_ kind: AccountPresentationKind, close: @escaping @MainActor () -> Void) -> AccountPresentation? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        return register(kind, takeDown: close)
    }

    /// Shows `controller`'s window for the account (on screen in the running app, placed first on the display the run
    /// asks for; off screen placed there too, never shown) and registers it: at the departure it closes, with any sheet on it, and `closed` runs. Nil once the
    /// account left: nothing shows.
    @discardableResult
    package func open(
        _ controller: NSWindowController, as kind: AccountPresentationKind, usesDefaultPlacement: Bool = true,
        closed: @escaping @MainActor () -> Void = {}
    ) -> AccountPresentation? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        let entry = register(kind) { [weak controller] in
            if let window = controller?.window {
                Self.close(window)
            }
            closed()
        }
        if case .onScreen = presentation {
            if usesDefaultPlacement {
                screen.showWindow(controller)
            } else {
                controller.showWindow(nil)
            }
        } else if usesDefaultPlacement, let window = controller.window {
            // Off screen it is placed all the same: its fields still take text, and what the system attaches to the
            // window for them (the text input bubble) opens where AppKit believes the window is.
            screen.place(window)
        }
        return entry
    }

    /// Brings forward `controller`'s window, one the scope already shows for the account (a gallery opened again),
    /// placed first on the display the run asks for; nothing once the account left.
    package func reopen(_ controller: NSWindowController) {
        guard isLive else {
            refuse(.work)
            return
        }
        if case .onScreen = presentation {
            screen.showWindow(controller)
        }
    }

    /// Puts `window` in the middle of the screen (moved onto the display the run asks for, also off screen) and in front
    /// for the account (the verification window) and registers it: at the departure it closes, with any sheet on it, and `closed` runs.
    /// Nil once the account left.
    @discardableResult
    package func open(_ window: NSWindow, as kind: AccountPresentationKind, closed: @escaping @MainActor () -> Void = {}) -> AccountPresentation? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        let entry = register(kind) { [weak window] in
            if let window {
                Self.close(window)
            }
            closed()
        }
        screen.placeCentred(window)
        if case .onScreen = presentation {
            window.makeKeyAndOrderFront(nil)
        }
        return entry
    }

    /// Begins `sheet` on `parent` for the account (its details sheet, a form, an authentication dialog), laid out off screen, and registers it: at the
    /// departure the sheets on it end, then it ends, and `ended` runs, also while it is still queued behind another sheet
    /// of `parent` (an alert that was up when it began), so it never shows after the account left. On screen, `parent`
    /// is brought forward first where it must be (`PromptWindows.bringForward(toAskOn:)`): the sheet begins after a
    /// read, and the window may have been closed meanwhile. Nil once the account left.
    /// With `trackDismissal`, closing the sheet directly also forgets the entry and reports its dismissal.
    @discardableResult
    package func attach(
        _ sheet: SheetWindow, to parent: NSWindow?, as kind: AccountPresentationKind, trackDismissal: Bool = false,
        ended: @escaping @MainActor () -> Void
    ) -> AccountPresentation? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        let sheets = sheets
        let entry = register(kind) { [weak sheet, weak parent] in
            if let sheet {
                Self.endSheets(on: sheet)
                for child in sheet.childWindows ?? [] {
                    child.close()
                }
                if let parent {
                    Self.end(sheet, on: sheets.holder(of: parent))
                }
            }
            ended()
        }
        entry.parent = parent
        guard case .onScreen = presentation, let parent else {
            sheet.layoutIfNeeded()
            return entry
        }
        windows.bringForward(toAskOn: parent)
        if trackDismissal {
            sheets.begin(sheet, on: parent) { [weak entry] _ in
                guard let entry, entry.isRegistered else { return }
                entry.end()
                ended()
            }
        } else {
            sheets.begin(sheet, on: parent)
        }
        return entry
    }

    /// Shows `card` at `placement` against `rect` of `view` for the account (a person's profile card) and registers it.
    /// `closed` is the one close path: it runs once, when the card closes itself (a click outside it or Escape, which
    /// the scope then forgets) or when the departure closes it. An owner that ends the entry first hears neither. Off
    /// screen it is registered and not shown. Nil once the account left: nothing shows.
    @discardableResult
    package func show(
        _ card: CardPopover, relativeTo rect: CGRect, of view: NSView?, placement: CardPopover.Placement, as kind: AccountPresentationKind,
        closed: @escaping @MainActor () -> Void = {}
    ) -> AccountPresentation? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        let entry = register(kind) { [weak card] in
            card?.onClose = nil
            card?.close()
            closed()
        }
        // Ending the entry, by the owner or here, stops the card's own closing from reaching it.
        card.onClose = { [weak entry] in
            guard let entry, entry.isRegistered else {
                return
            }
            entry.end()
            closed()
        }
        guard case .onScreen = presentation, let view else {
            return entry
        }
        card.show(relativeTo: rect, of: view, placement: placement)
        return entry
    }

    // MARK: Questions and messages

    /// Asks `question` on `window` for the account; `answer` hears the user's choice while the account is signed in. At
    /// the departure the question is dismissed and no answer comes; once the account left nothing is asked.
    @discardableResult
    package func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.confirm(question, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks `question` with `option`'s checkbox on `window` for the account (Remove Guest Account…'s "Leave
    /// conversations"); as `confirm`, with whether the box was checked.
    @discardableResult
    package func confirm(
        _ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.confirm(question, option: option, on: window) { choice, checked in
                answered { answer(choice, checked) }
            }
        }
    }

    /// Tells the user `message` on `window` for the account; dismissed at the departure, and never shown once the
    /// account left.
    @discardableResult
    package func inform(_ message: String, on window: NSWindow?) -> ShownPrompt? {
        return ask(.message) { [prompts] _ in
            prompts.inform(message, on: window)
        }
    }

    /// Tells the user `title` with `detail` under it on `window` for the account; as `inform`.
    @discardableResult
    package func inform(_ title: String, detail: String, on window: NSWindow?) -> ShownPrompt? {
        return ask(.message) { [prompts] _ in
            prompts.inform(title, detail: detail, on: window)
        }
    }

    /// Tells the user `message` on `window` with Try Again for the account and calls `answer` with the button pressed,
    /// while the account is signed in.
    package func informRetrying(_ message: String, on window: NSWindow?, answer: @escaping @MainActor (RetryAnswer) -> Void) {
        ask(.message) { [prompts] answered in
            prompts.informRetrying(message, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Shows the restriction alert `alert` on `window` for the account and calls `answer` with the button pressed, while
    /// the account is signed in.
    @discardableResult
    package func alert(_ alert: RestrictionAlert, on window: NSWindow?, answer: @escaping @MainActor (RestrictionAlertButton) -> Void) -> ShownPrompt? {
        return ask(.message) { [prompts] answered in
            prompts.alert(alert, on: window) { button in
                answered { answer(button) }
            }
        }
    }

    /// Offers the reactions of `choices` on `window` for the account; as `confirm`.
    @discardableResult
    package func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseReaction(from: choices, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Offers a reaction from `anchor` on `window` for the account (Slack's emoji picker); as `confirm`.
    @discardableResult
    package func chooseReaction(from choices: [String], anchor: NSView?, on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseReaction(from: choices, anchor: anchor, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for the account whether to delete the message `preview` shows (Slack's modal); as `confirm`.
    @discardableResult
    package func confirmDelete(_ preview: MessagePreview, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.confirmDelete(preview, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for the account whether to unpin the message `preview` shows (Slack's modal); as `confirm`.
    @discardableResult
    package func confirmUnpin(_ preview: MessagePreview, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.confirmUnpin(preview, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Offers the conversations of `choices` on `window` for the account (Forward…) under `message`; as `confirm`.
    @discardableResult
    package func chooseConversation(
        from choices: [ConversationChoice], about message: ForwardSubject?, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseConversation(from: choices, about: message, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks `question` with a reason field on `window` for the account (Remove…, Ban…, Report…); as `confirm`.
    @discardableResult
    package func askWithReason(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.askWithReason(question, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks `question` with `options` in a menu on `window` for the account (Room Settings' Permissions); as `confirm`.
    @discardableResult
    package func chooseOption(
        _ question: Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseOption(question, options: options, selected: selected, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks `question` with one text field on `window` for the account (a room address); as `confirm`.
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.askForText(question, placeholder: placeholder, initial: initial, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks for a room address or other validated text within the account's question lifetime.
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        validating validation: @escaping @MainActor (String) -> String?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt? {
        ask(.question) { [prompts] answered in
            prompts.askForText(question, placeholder: placeholder, initial: initial, on: window, validating: validation) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks for one eligible member within the account's question lifetime.
    @discardableResult
    package func chooseRoleMember(
        _ question: Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?, answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt? {
        ask(.question) { [prompts] answered in
            prompts.chooseRoleMember(question, picker: picker, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for a link to open for the account (File › Open Link…); as `confirm`.
    package func askForLinkToOpen(on window: NSWindow?, answer: @escaping @MainActor (OpenLinkAnswer) -> Void) {
        ask(.question) { [prompts] answered in
            prompts.askForLinkToOpen(on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for the day to jump to for the account (Jump to Date…); as `confirm`.
    @discardableResult
    package func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseDate(latest: latest, calendar: calendar, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for the days the results page searches for the account (Custom Range…); as `confirm`.
    @discardableResult
    package func chooseDateRange(
        initial: ClosedRange<Date>, latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateRangeAnswer) -> Void
    ) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.chooseDateRange(initial: initial, latest: latest, calendar: calendar, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Shows on `window` the position Location would send, for the account; as `confirm`.
    @discardableResult
    package func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.confirmLocation(position, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Asks on `window` for a link's words, starting as `text`, and its address for the account; as `confirm`.
    @discardableResult
    package func askForLink(text: String, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt? {
        return ask(.question) { [prompts] answered in
            prompts.askForLink(text: text, on: window) { choice in
                answered { answer(choice) }
            }
        }
    }

    /// Shows the prompt `show` makes and registers it until it is answered or gone; `show` hands its answer to the
    /// closure it receives, which drops it once the account left. Returns the prompt while it shows, so a caller can take
    /// it down (one that belongs to a conversation the window no longer shows); nil when nothing showed.
    @discardableResult
    private func ask(_ kind: AccountPresentationKind, _ show: (_ deliver: @escaping @MainActor (() -> Void) -> Void) -> ShownPrompt) -> ShownPrompt? {
        guard isLive else {
            refuse(kind)
            return nil
        }
        let slot = PromptSlot()
        let entry = register(kind) {
            slot.prompt?.dismiss()
        }
        let prompt = show { [weak self] deliver in
            entry.end()
            guard self?.isLive == true else {
                // Never quietly: an answer the person gave that is not acted on leaves a line in the log.
                Log.ui.notice("an answer the person gave arrived after its account left; not acted on")
                return
            }
            deliver()
        }
        guard prompt.isShown else {
            entry.end()
            return nil
        }
        slot.prompt = prompt
        prompt.whenGone {
            entry.end()
        }
        return prompt
    }

    // MARK: Departure

    /// The account left: everything registered closes or is dismissed, newest first, and the work in flight is
    /// cancelled; from now on nothing of the account is shown.
    package func tearDown() {
        guard isLive else {
            return
        }
        isLive = false
        let flying = Array(flights.values) + Array(recordings.values)
        flights = [:]
        recordings = [:]
        recordsMaybeSettled()
        flying.forEach { $0.cancel() }
        let shown = entries.sorted { $0.key > $1.key }.map(\.value)
        entries = [:]
        for entry in shown {
            entry.takeDown()
        }
    }

    /// The app quits (`AppComposition.quit`, once the person chose to): the work in flight (a read before a window or
    /// sheet shows, a change followed to the server's answer) is cancelled, its requests with it, so a request the server
    /// never answers does not outlive the quit by the network's own deadline. What such work already recorded stays in
    /// the account's inbox for the next owner. The scope stays live for what the quit still shows.
    package func cancelWorkForQuit() {
        let flying = flights.values
        flights = [:]
        flying.forEach { $0.cancel() }
    }

    /// The app is about to quit (DESIGN.md 3.30.4; `FabricApplication`): what the account shows on or over the main window
    /// that loses nothing when it goes (the first-run pages with their wait for another device, the details sheet, an
    /// informing message, an open menu, a profile card, the composers' suggestions) is taken down, newest first, as the
    /// departure takes it down; with `everything` also what holds work (a form, a question), once the person chose to
    /// quit over it or the session ends. The verification sheet is not taken down here: the window closes it through its
    /// own close first (`MainWindowController.clearForQuit(everything:)`), which cancels its flow at the other device. Its
    /// windows of their own stay (View Source, the media viewers, the call surfaces, Settings' panes and the
    /// profile panel), and the scope stays live, so the quit question
    /// registers with it and an answer of Cancel leaves the account as it was otherwise.
    package func closeForQuit(everything: Bool) {
        let kinds = everything ? Self.losesNothingAtQuit.union(Self.holdsWorkAtQuit) : Self.losesNothingAtQuit
        let closing = entries.filter { kinds.contains($0.value.kind) }.sorted { $0.key > $1.key }
        for (number, entry) in closing {
            entries[number] = nil
            entry.takeDown()
        }
    }

    /// What a quit takes down without asking.
    private static let losesNothingAtQuit: Set<AccountPresentationKind> = [
        .firstRun, .detailsSheet, .message, .menu, .profileCard, .composerSuggestions,
    ]
    /// What a quit takes down only once the person chose to quit over it, or the session ends.
    private static let holdsWorkAtQuit: Set<AccountPresentationKind> = [.form, .question]

    // MARK: Bookkeeping

    /// The next number of an entry or a flight.
    private func next() -> UInt64 {
        lastNumber &+= 1
        return lastNumber
    }

    /// Registers `kind`, which `takeDown` takes down.
    private func register(_ kind: AccountPresentationKind, takeDown: @escaping @MainActor () -> Void) -> AccountPresentation {
        let number = next()
        let entry = AccountPresentation(kind: kind, number: number, scope: self, takeDown: takeDown)
        entries[number] = entry
        return entry
    }

    /// Forgets `entry`, which ended on its own.
    fileprivate func forget(_ entry: AccountPresentation) {
        entries[entry.number] = nil
    }

    /// Notes that `kind` was refused because the account left.
    private func refuse(_ kind: AccountPresentationKind) {
        refusals.append(kind)
    }

    /// Closes `window` with the sheets on it and its child windows (a popover from one of its views).
    private static func close(_ window: NSWindow) {
        endSheets(on: window)
        for child in window.childWindows ?? [] {
            child.close()
        }
        window.close()
    }

    /// Ends `sheet` on `parent` as Cancel would, whether it is attached or still queued behind another of `parent`'s
    /// sheets (AppKit queues a sheet begun while one shows, and attaches it once that one ends); a sheet `parent` does
    /// not hold is left alone.
    package static func end(_ sheet: NSWindow, on parent: any SheetHolding) {
        guard parent.attachedSheet === sheet || parent.sheets.contains(where: { $0 === sheet }) else {
            return
        }
        parent.endSheet(sheet, returnCode: .cancel)
    }

    /// Ends the sheets on `window`, each with the sheets on it first.
    private static func endSheets(on window: NSWindow) {
        while let sheet = window.attachedSheet {
            endSheets(on: sheet)
            window.endSheet(sheet, returnCode: .cancel)
            guard window.attachedSheet !== sheet else {
                return
            }
        }
    }
}

/// One thing an `AccountUIScope` shows for its account.
@MainActor
package final class AccountPresentation {
    /// What it is.
    package let kind: AccountPresentationKind
    /// Its number in the scope.
    fileprivate let number: UInt64
    /// The scope it is registered with.
    private weak var scope: AccountUIScope?
    /// Takes it down at the departure, while it is registered.
    private var down: (@MainActor () -> Void)?
    /// The window a sheet was attached to (`AccountUIScope.attach`); nil for anything else.
    fileprivate(set) weak var parent: NSWindow?

    /// An entry of `scope` of `kind`, which `takeDown` takes down.
    fileprivate init(kind: AccountPresentationKind, number: UInt64, scope: AccountUIScope, takeDown: @escaping @MainActor () -> Void) {
        self.kind = kind
        self.number = number
        self.scope = scope
        down = takeDown
    }

    /// Whether the scope still holds it.
    package var isRegistered: Bool {
        down != nil
    }

    /// It ended on its own (closed by the user, its flow finished, replaced): the scope forgets it and the departure
    /// leaves it alone.
    package func end() {
        guard down != nil else {
            return
        }
        down = nil
        scope?.forget(self)
    }

    /// The departure takes it down.
    fileprivate func takeDown() {
        let taking = down
        down = nil
        taking?()
    }
}

/// The kinds of things an account's scope shows (tests and diagnostics name them).
nonisolated package enum AccountPresentationKind: Sendable, Hashable {
    /// The details sheet of a room, group or space on the main window.
    case detailsSheet
    /// The profile panel of a one-to-one conversation in the right card.
    case profilePanel
    /// A View Source window.
    case sourceWindow
    /// A detached Activity window or an anchored menu holding that account's filters.
    case activityInbox
    /// A form's sheet on the window: New Room, Join Room, Invite People, Report, Explore Space, an authentication
    /// stage and re-authentication (the last two as a sign-in page in a sheet on the window that asked).
    case form
    /// The verification window.
    case verification
    /// The Quick Look and player windows, which the account's `MediaViewing` opens.
    case mediaViewers
    /// The call window and ring mirror, which the account's call coordinator opens.
    case callSurfaces
    /// The autocomplete popups and emoji pickers of the account's composers (the shown room's, the thread card's and
    /// their edits in place); the popups name the account's people and rooms.
    case composerSuggestions
    /// A person's profile card, the popover a click on a person opens.
    case profileCard
    /// Poll Details, the popover listing who voted for each answer of a poll and who has not.
    case pollDetails
    /// A menu open over the window (a context menu, the hover bar's or the header's, the rail's account and profile
    /// menus), which names the account's conversations, people or user ID; its tracking ends at the departure.
    case menu
    /// Settings' panes of the account (Account, Notifications, Privacy & Security) with their sheets, and the session
    /// Settings opened for them.
    case settingsPanes
    /// The quit alert, while it names the account.
    case quitQuestion
    /// The first-run pages after the account's sign-in (`FirstRunCoordinator`), a sheet on its window.
    case firstRun
    /// A question on a window.
    case question
    /// A message on a window.
    case message
    /// Work in flight that ends in something shown.
    case work
}

/// Holds what a scope registered, for a closure made before the registration (a window's own close handler).
@MainActor
package final class PresentationSlot {
    /// The registration, once made.
    package var presentation: AccountPresentation?

    /// An empty slot.
    package init() {}
}

/// The prompt a question shows, once `WindowPrompting` returned it.
@MainActor
private final class PromptSlot {
    /// The prompt.
    var prompt: ShownPrompt?
}

/// The live scope of each account in one window (DESIGN.md 3.19): the session of an account takes its scope from here
/// (`AccountSession.ui`), and so does whatever acts for an account whose session is not open (Settings' Sign Out… of an
/// account whose store cannot be read, the quit alert). One account has one live scope at a time, and only an account the
/// window lists as signed in has one: the registry's rows as the window last read them (`list(_:)`), and an account whose
/// session just opened after the registry listed it (`admit(_:)`). Its departure tears the scope down and takes the account
/// off the list, so anything that asks for its scope later (a quit alert or a question prepared while it left, a holder
/// of the old scope) gets a dead one and shows nothing, until the registry lists the account again.
@MainActor
package final class AccountScopes {
    /// Asks the window's questions.
    private let prompts: any WindowPrompting
    /// Whether windows and sheets reach the screen.
    private let presentation: SurfacePresentation
    /// The window's command work.
    private let tasks: ModelTasks
    /// Where the scopes' sheets begin.
    private let sheets: any WindowSheets
    /// The display the scopes' windows are placed on before they show.
    private let screen: WindowScreenPlacement
    /// The live scopes, by account.
    private var live: [AccountKey: AccountUIScope] = [:]
    /// The accounts that may have a live scope: the ones the window lists as signed in, less the ones that left since.
    private var listed: Set<AccountKey> = []

    /// The scopes of a window asking through `prompts`, showing as `presentation` says on the display `screen` asks for,
    /// beginning their sheets through `sheets` and running their work in `tasks`.
    package init(
        prompts: any WindowPrompting, presentation: SurfacePresentation, tasks: ModelTasks, sheets: any WindowSheets = AppKitSheets(),
        screen: WindowScreenPlacement = .process
    ) {
        self.prompts = prompts
        self.presentation = presentation
        self.tasks = tasks
        self.sheets = sheets
        self.screen = screen
    }

    /// The live scope of `account`, made the first time it is asked for while the window lists the account as signed in;
    /// for an account it does not list (one that left, or one it never heard of) a dead scope, which refuses everything
    /// and is kept nowhere.
    package func scope(of account: AccountKey) -> AccountUIScope {
        if let scope = live[account], scope.isLive {
            return scope
        }
        let scope = AccountUIScope(account: account, prompts: prompts, presentation: presentation, tasks: tasks, sheets: sheets, screen: screen)
        guard listed.contains(account) else {
            scope.tearDown()
            return scope
        }
        live[account] = scope
        return scope
    }

    /// The live scope of `account`, whose session opens now because the registry has just listed it as signed in,
    /// whether or not the window's rows show it yet.
    package func admit(_ account: AccountKey) -> AccountUIScope {
        listed.insert(account)
        return scope(of: account)
    }

    /// The window read the registry's rows: `accounts` are signed in. An account's live scope stays until it departs
    /// (`depart(_:)`, `keep(only:)`); this only decides which accounts may have one made.
    package func list(_ accounts: Set<AccountKey>) {
        listed = accounts
    }

    /// Whether `scope(of:)` hands back a live scope for `account`: it has one, or the window lists it as signed in.
    package func admits(_ account: AccountKey) -> Bool {
        live[account]?.isLive == true || listed.contains(account)
    }

    /// The accounts with a live scope (tests and diagnostics).
    package var accounts: Set<AccountKey> {
        Set(live.filter(\.value.isLive).keys)
    }

    /// `account` left: its scope tears down and is forgotten, and none is made for it until it is listed again.
    package func depart(_ account: AccountKey) {
        listed.remove(account)
        live.removeValue(forKey: account)?.tearDown()
    }

    /// The registry lists `remaining` as signed in: the scope of every other account tears down, whether or not its
    /// session was open, and none is made for those accounts until they are listed again.
    package func keep(only remaining: Set<AccountKey>) {
        listed.formIntersection(remaining)
        for account in live.keys where !remaining.contains(account) {
            depart(account)
        }
    }
}
