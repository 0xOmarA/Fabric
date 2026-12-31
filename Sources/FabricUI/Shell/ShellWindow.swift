package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// The main window (DESIGN.md 3.3.1): full-size content through the titlebar, a hidden title, the compact
/// unified toolbar with no separator, so the field shows through the 40 pt band and the window takes the compact
/// toolbar's 20 pt corners.
///
/// Key equivalents first go to `keyEquivalents`, so a key whose item is hidden still gets its answer (⌥⌘M for a guest,
/// 3.29). The shortcut registry routes focus commands, while an input method keeps the keys during marked text.
/// The key-view loop is Fabric's own (`KeyViewLoop`): the toolbar, then the regions
/// `keyViewRegions` names in 3.32.5's order (the rail, the list pane, the cards), each in reading order, then whatever
/// else the window draws. The window links it after layout settles and again before every Tab and ⇧Tab, so the
/// `nextKeyView` chain Full Keyboard Access and the key-view audits read is the one Tab walks, and a Tab no view used
/// moves along it.
///
/// ```swift
/// let window = ShellWindow(size: NSSize(width: 1_280, height: 800))
/// window.keyEquivalents = { event in controller.answerHiddenKey(event) }
/// window.keyViewRegions = { [[rail], [listPane], [card, composer.textView, composerBox]] }
/// ```
package final class ShellWindow: NSWindow, ShortcutWindowDispatching {
    /// Scoped commands installed by the window's action owners.
    package let shortcuts: ShortcutDispatcher

    /// Answers key equivalents before the menus do.
    package var keyEquivalents: (NSEvent) -> KeyEquivalentAnswer = { _ in .notHandled }
    /// Takes a printable key typed while nothing that takes text has the keyboard (the room list, the timeline, the rail,
    /// nothing at all): the shown conversation's composer takes the keyboard and the character, as in Slack, so no letter
    /// picks a conversation by name or is lost. `.handled` when the composer took it.
    package var typing: (NSEvent) -> KeyEquivalentAnswer = { _ in .notHandled }
    /// A keyboard destination can appear under a stationary pointer. Let the next
    /// deliberate move choose the actions there, even if the list was rebuilt.
    private var keyboardPointer: CGPoint?
    package var keyboardInputBegan: () -> Void = {}

    /// Tracking areas can report movement before the window gets a mouse-moved event.
    /// Once the pointer leaves, returning to the same spot is a fresh hover.
    func pointerIsParked(at point: CGPoint) -> Bool {
        guard let keyboardPointer else { return false }
        if keyboardPointer == point { return true }
        self.keyboardPointer = nil
        return false
    }

    private func takeKeyboardInput() {
        let point = mouseLocationOutsideOfEventStream
        guard keyboardPointer != point else { return }
        keyboardPointer = point
        TimelineHoverPreview.shared.pause(in: self)
        keyboardInputBegan()
    }
    /// A local navigation or a thread click can precede its destination editor by several keys.
    package var returningComposer: ReturningComposer?
    /// A list can open over an outgoing editor once its first local read finishes.
    package weak var openingList: OpeningSelection?

    /// A later window must never inherit the pending reply or submit it when focus returns.
    override package func resignKey() {
        openingList = nil
        returningComposer?.finishTypingBeforeLeaving()
        returningComposer = nil
        super.resignKey()
    }

    /// Dismisses a transient conversation pane when Escape has no text composition to cancel.
    package var paneEscape: () -> Bool = { false }
    /// A transient reaction list can leave the keyboard in the composer behind it.
    weak var reactionList: CardPopover?
    /// The regions of the key-view loop after the toolbar, in 3.32.5's order, each as its parts (`KeyViewLoop.stops`).
    package var keyViewRegions: () -> [[NSView]] = { [] }
    /// The stops the loop linked last, so a view that stops being one leaves the loop.
    private var linkedStops: [WeakKeyView] = []
    /// The next turn will link the final geometry of this group of layouts.
    private var keyWalkPending = false
    /// Relinks the loop once the window settles at the end of the drag.
    private var liveResizeEnd: NotificationObservation?
    private var scrollStart: NotificationObservation?
    private var scrollEnd: NotificationObservation?
    private weak var scrolling: NSScrollView?
    /// Whether Keyboard Navigation (System Settings > Keyboard) is on for the window's controls, read each time a control
    /// is asked whether it takes keyboard focus: the Mac's setting in the running app, a test's value otherwise, so the
    /// key-view loop and F6's stops never depend on the Mac a test runs on (3.0, 3.32.5).
    package var keyboardNavigation: @MainActor () -> Bool = { NSApp.isFullKeyboardAccessEnabled }
    /// The toolbar's own content (the band), which follows the window's Keyboard Navigation setting in either mode.
    package weak var toolbarContent: NSView?
    /// Whether the window's sheet holder shows a sheet: the window's controller hands over where its sheets begin
    /// (AppKit's own attached sheet in the running app, a test's stand-in queue otherwise).
    package var holdsSheet: @MainActor () -> Bool = { false }

    /// The conversation picture currently covering interactive controls.
    package weak var conversationCover: ConversationTransitionCover?

    /// The switcher and sidebar can take focus before history records which
    /// of two visible editors the person was using.
    package private(set) weak var lastComposer: ComposerTextView?

    /// Defers focus into the incoming conversation until its controls can be seen.
    @discardableResult
    override package func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard conversationCover?.deferFocus(responder) != true else { return false }
        if responder !== firstResponder {
            openingList = nil
            returningComposer?.finishTypingBeforeLeaving()
        }
        let accepted = super.makeFirstResponder(responder)
        if let editor = firstResponder as? ComposerTextView { lastComposer = editor }
        return accepted
    }

    /// Whether `view` was refused the keyboard only for now: it lies under the picture of the conversation shown before
    /// and takes the keyboard when the picture lifts.
    package func defersFocus(to view: NSView) -> Bool {
        conversationCover?.defers(view) == true
    }

    /// Whether a sheet or alert is up on the window (DESIGN.md 3.29.2's "Under a sheet"): the window's views then answer
    /// no menu item, since the sheet is what the person works in.
    package var isUnderSheet: Bool {
        attachedSheet != nil || holdsSheet()
    }

    /// The window's frame view: the content, the title bar and the toolbar band together, which a dim over the whole
    /// window covers as AppKit's sheet dim does.
    package var frameView: NSView? {
        guard let content = contentView, let close = standardWindowButton(.closeButton) else {
            return nil
        }
        return content.ancestorShared(with: close)
    }

    /// The sheet shown over the window as its child in one frame (`SheetWindow.presentsAtOnce`: the details panel), if
    /// one shows.
    package var presentedSheet: SheetWindow? {
        childWindows?.lazy.compactMap { $0 as? SheetWindow }.first { $0.presentedOver === self }
    }

    /// AppKit's attached sheet, else the sheet shown at once over the window: every question of a sheet up on the window
    /// (menus answering nothing, shortcuts, hover, prompts that queue behind it) holds for it as for AppKit's.
    override package var attachedSheet: NSWindow? {
        super.attachedSheet ?? presentedSheet
    }

    /// AppKit's sheets, and the sheet shown at once over the window.
    override package var sheets: [NSWindow] {
        super.sheets + (presentedSheet.map { [$0] } ?? [])
    }

    /// A custom attachment owns Accessibility while it blocks input to the window behind it.
    override package func accessibilityChildren() -> [Any]? {
        if let sheet = attachedSheet, sheet.alphaValue == 0 {
            return [SheetWindow.exposedDialog(sheet)]
        }
        if let sheet = presentedSheet { return [sheet] }
        return super.accessibilityChildren()
    }

    /// Ends `sheet` with AppKit's default response.
    override package func endSheet(_ sheet: NSWindow) {
        endSheet(sheet, returnCode: .stop)
    }

    /// Ends `sheet`: the sheet shown at once leaves in this turn, AppKit's own as AppKit ends it.
    override package func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        if let shown = presentedSheet, shown === sheet {
            shown.dismissPresented(returnCode)
            return
        }
        super.endSheet(sheet, returnCode: returnCode)
    }

    /// Whether `event` is a press, drag, scroll or key the window must not take while a sheet shown at once is up, as
    /// AppKit's sheets keep them from their window.
    private func isHeldByPresentedSheet(_ event: NSEvent) -> Bool {
        guard presentedSheet != nil else {
            return false
        }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown,
            .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .magnify, .swipe, .rotate:
            return true
        default:
            return false
        }
    }

    /// Whether Keyboard Navigation is on for `view`: its main window's setting, or the Mac's for a view elsewhere.
    package static func keyboardNavigation(for view: NSView) -> Bool {
        holding(view)?.keyboardNavigation() ?? NSApp.isFullKeyboardAccessEnabled
    }

    /// The main window whose content holds `view`, if any: found among the app's windows, since a view's own `window`
    /// is an unowned reference the strict memory checks refuse.
    package static func holding(_ view: NSView) -> ShellWindow? {
        NSApp?.windows.lazy.compactMap { $0 as? ShellWindow }.first { window in
            [window.contentView, window.toolbarContent].contains { root in root.map { view.isDescendant(of: $0) } ?? false }
        }
    }

    /// The style mask of the main window.
    package static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    /// The smallest content size: the rail, which holds the spaces, and the conversation card at its minimum; a narrower window
    /// first shows an open right card in the conversation card's place, then collapses the list pane (3.3.3).
    package static let minimumSize = NSSize(width: 470, height: 480)

    /// A pane exchange must finish in the window's current allocation.
    private var keepsFrameDuringLayout = false

    /// A window of content size `size`, with 3.3.1's chrome.
    package init(size: NSSize, shortcuts: ShortcutDispatcher = ShortcutDispatcher()) {
        self.shortcuts = shortcuts
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: Self.style, backing: .buffered, defer: false)
        titleVisibility = .hidden
        toolbarStyle = .unifiedCompact
        titlebarSeparatorStyle = .none
        contentMinSize = Self.minimumSize
        title = L10n.menuFabricWindow()
        autorecalculatesKeyViewLoop = false
        liveResizeEnd = NotificationObservation(
            center: .default, names: [NSWindow.didEndLiveResizeNotification], object: self, delivery: .duringPost
        ) { [weak self] in
            self?.recalculateKeyViewLoop()
        }
        scrollStart = NotificationObservation(center: .default, duringPostOf: [NSScrollView.willStartLiveScrollNotification]) { [weak self] object in
            guard let view = object as? NSScrollView, let content = self?.contentView, view.isDescendant(of: content) else { return }
            self?.scrolling = view
        }
        scrollEnd = NotificationObservation(center: .default, duringPostOf: [NSScrollView.didEndLiveScrollNotification]) { [weak self] object in
            guard let self, let scrolling, scrolling === object else { return }
            self.scrolling = nil
            recalculateKeyViewLoop()
        }
    }

    /// Keep AppKit from resizing the window as panes are exchanged.
    override package func setFrame(_ frameRect: NSRect, display flag: Bool) {
        guard !keepsFrameDuringLayout || frameRect == frame else { return }
        super.setFrame(frameRect, display: flag)
    }

    override package func setFrame(_ frameRect: NSRect, display flag: Bool, animate animateFlag: Bool) {
        guard !keepsFrameDuringLayout || frameRect == frame else { return }
        super.setFrame(frameRect, display: flag, animate: animateFlag)
    }

    /// Keeps the field visible through the titlebar while AppKit owns the drag. Enabling titlebar click-through can
    /// bypass AppKit's move-begin event, so crossing a display may restore a previous frame in the middle of the drag.
    func showFieldThroughTitlebar() {
        guard let content = contentView, let frameView else { return }
        let background = frameView.subviews.lazy.filter { $0 !== content }.flatMap(\.subviews)
            .first { NSStringFromClass(type(of: $0)) == "NSTitlebarBackgroundView" }
        // AppKit changes the background's hidden state when the leading
        // scroll view changes. Keep the field behind the controls visible.
        background?.alphaValue = 0
    }

    /// Allocates space inside this window when a split item asks AppKit to resize its host during a layout change.
    func keepingFrameDuringLayout(_ change: () -> Void) {
        let alreadyKeepingFrame = keepsFrameDuringLayout
        keepsFrameDuringLayout = true
        defer { keepsFrameDuringLayout = alreadyKeepingFrame }
        change()
    }

    /// A refused frame still left AppKit's current-size constraints at the size it asked for, and they hold the content
    /// view at that size (B-63: the title bar laid out 724 pt wide in a 472 pt window, Help outside it). They return to
    /// the window's own size, and the window's views are laid out for it at once, so the shell fits its panes to it.
    func keepContentAtFrameSize() {
        guard let content = contentView, let close = standardWindowButton(.closeButton),
            let frameView = content.ancestorShared(with: close) else { return }
        for constraint in frameView.constraints {
            switch constraint.identifier {
            case "NSWindow-current-width" where constraint.constant != frame.width: constraint.constant = frame.width
            case "NSWindow-current-height" where constraint.constant != frame.height: constraint.constant = frame.height
            default: break
            }
        }
        content.needsLayout = true
        frameView.layoutSubtreeIfNeeded()
    }

    /// Links the key-view loop in 3.32.5's order over the views the window draws now: the toolbar's items, the regions
    /// of `keyViewRegions`, then every other stop of the content view (`KeyViewLoop`).
    override package func recalculateKeyViewLoop() {
        keyWalkPending = false
        guard let content = contentView else {
            super.recalculateKeyViewLoop()
            return
        }
        if let viewer = MediaViewer.showing(in: self) {
            let stops = viewer.view.keyButtons
            KeyViewLoop.link(stops, replacing: linkedStops.compactMap(\.view))
            linkedStops = stops.map(WeakKeyView.init)
            return
        }
        let items: [NSView]
        if let toolbarContent, toolbarContent.isDescendant(of: content) {
            items = [toolbarContent]
        } else {
            items = toolbar?.items.compactMap(\.view) ?? []
        }
        let chain = KeyViewLoop.chain(toolbar: items, regions: keyViewRegions(), rest: content)
        KeyViewLoop.link(chain, replacing: linkedStops.compactMap(\.view))
        linkedStops = chain.stops.map(WeakKeyView.init)
    }

    /// AppKit can ask for layout several times per display pass. Build the initial
    /// loop immediately, then walk the final frames once. Tab and explicit relinks
    /// always read the current geometry, even within the same turn.
    override package func layoutIfNeeded() {
        super.layoutIfNeeded()
        guard !keyWalkPending, !defersKeyWalkForGesture else { return }
        // The viewer links only its own buttons. A transfer failure can add Retry
        // during layout, so keep that short, self-contained loop synchronous.
        if linkedStops.isEmpty || MediaViewer.showing(in: self) != nil {
            recalculateKeyViewLoop()
            return
        }
        keyWalkPending = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.keyWalkPending else { return }
                self.keyWalkPending = false
                if !self.defersKeyWalkForGesture { self.recalculateKeyViewLoop() }
            }
        }
    }

    /// A table is a single keyboard stop. During a scroll or resize, leave the walk
    /// to Tab or the end of the gesture. A detached scroll view no longer counts.
    private var defersKeyWalkForGesture: Bool {
        if inLiveResize { return true }
        guard let scrolling, let contentView else { return false }
        return scrolling.isDescendant(of: contentView)
    }

    /// Tab: the loop is recalculated from the views' places first, so it holds the views the window shows now.
    override package func selectKeyView(following view: NSView) {
        recalculateKeyViewLoop()
        super.selectKeyView(following: view)
    }

    /// ⇧Tab: the loop is recalculated from the views' places first.
    override package func selectKeyView(preceding view: NSView) {
        recalculateKeyViewLoop()
        super.selectKeyView(preceding: view)
    }

    /// The next key view (the composer's Tab): the loop is recalculated from the views' places first.
    override package func selectNextKeyView(_ sender: Any?) {
        recalculateKeyViewLoop()
        super.selectNextKeyView(sender)
    }

    /// The previous key view (the composer's ⇧Tab): the loop is recalculated from the views' places first.
    override package func selectPreviousKeyView(_ sender: Any?) {
        recalculateKeyViewLoop()
        super.selectPreviousKeyView(sender)
    }

    /// A Tab or ⇧Tab no view took (a custom control such as the list header's scope button passes keys it does not use up
    /// the responder chain) moves along the key-view loop from the focused view, so no control is a dead end (3.0). An
    /// Escape no view took is the cancel action of the focused view's responder chain, as AppKit's key window sends it,
    /// so Escape in the right card closes it whatever control there has focus (3.3.6).
    override package func keyDown(with event: NSEvent) {
        if Self.isEscape(event), let focused = firstResponder, focused.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: self) {
            return
        }
        guard let direction = Self.tabDirection(of: event), let focused = firstResponder as? NSView else {
            super.keyDown(with: event)
            return
        }
        switch direction {
        case .forward: selectKeyView(following: focused)
        case .backward: selectKeyView(preceding: focused)
        }
    }

    /// Whether `event` is a key-down of Escape with no modifier.
    package static func isEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown && (event.keyCode == 53 || event.charactersIgnoringModifiers == "\u{1b}")
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// The direction Tab (forward) or ⇧Tab (backward) moves in, for a key-down of Tab with no modifier but Shift; nil
    /// for any other event (⌃Tab and ⌃⇧Tab are the Conversation menu's, ⌥Tab the composer's).
    package static func tabDirection(of event: NSEvent) -> FocusDirection? {
        guard event.type == .keyDown, event.keyCode == 48 || event.charactersIgnoringModifiers == "\t" || event.charactersIgnoringModifiers == "\u{19}" else {
            return nil
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch modifiers {
        case []: return event.characters == "\u{19}" ? .backward : .forward
        case [.shift]: return .backward
        default: return nil
        }
    }

    /// Offers each event to registered commands before AppKit sends it to the focused view.
    override package func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown: takeKeyboardInput()
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            openingList = nil
            keyboardPointer = nil
        case .mouseMoved where event.locationInWindow != keyboardPointer: keyboardPointer = nil
        default: break
        }
        if returningComposer != nil {
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                if let pending = returningComposer, pending.hasInput, pending.openEditor != nil {
                    // Finishing the handoff may replace a whole panel. A press on
                    // the outgoing view must never reach a different control.
                    let point = event.locationInWindow
                    let target = contentView?.hitTest(point)
                    pending.finishTypingBeforeLeaving()
                    guard contentView?.hitTest(point) === target else { return }
                }
                returningComposer = nil
            case .keyDown:
                if returningComposer?.take(event, in: self) == true { return }
                returningComposer?.finishTypingBeforeLeaving()
                if returningComposer?.switchingAccounts != true { returningComposer = nil }
            default: break
            }
        }
        if isHeldByPresentedSheet(event) {
            presentedSheet?.makeKey()
            return
        }
        // An open menu card has the keyboard wherever the window's first responder is, as Slack's menus do.
        if let card = MenuCard.showing(in: self), card.takeKey(event) {
            return
        }
        // Handle in-window dialogs before the room's shortcuts, even when a key is delivered directly to the window.
        if event.type == .keyDown {
            if let modal = DeleteMessageModal.showing(in: self), modal.card.key(event) { return }
            if let modal = ForwardMessageModal.showing(in: self), modal.card.key(event) { return }
            if let openingList, !isComposing, !isUnderSheet, openingList.take(event) { return }
            focusDraftAfterEdit(for: event)
        }
        if Self.isEscape(event), !isComposing, !isUnderSheet {
            if let reactionList, !reactionList.isClosed {
                reactionList.close()
                return
            }
            if paneEscape() { return }
        }
        if handleRegisteredShortcut(event) == .handled { return }
        if takesTypingForTheComposer(event), typing(event) == .handled {
            return
        }
        // A native field editor can follow nextKeyView itself, before AppKit asks
        // the window to select a key view. Include a field just added by typing.
        if Self.tabDirection(of: event) != nil, (firstResponder as? NSTextView)?.isFieldEditor == true {
            super.layoutIfNeeded()
            recalculateKeyViewLoop()
        }
        super.sendEvent(event)
    }

    /// The saved row can keep its read-only editor for another frame. New input
    /// belongs to the exact draft that opened that editor. Move focus before native
    /// event dispatch so the original key, pasteboard or input method is used once.
    private func focusDraftAfterEdit(for event: NSEvent) {
        guard let field = firstResponder as? ComposerTextView, !field.isEditable,
            let editor = field.actions as? ComposerController, editor.holdsSave,
            let draft = editor.editOrigin, draft.draftKey == editor.draftKey,
            TypingForward.isTyping(event) || DraftInputShortcut(event, for: draft.textView) != nil,
            !isComposing, !isUnderSheet, MenuCard.showing(in: self) == nil, MediaViewer.showing(in: self) == nil,
            DeleteMessageModal.showing(in: self) == nil, ForwardMessageModal.showing(in: self) == nil,
            draft.textView.isEditable, !draft.textView.isHiddenOrHasHiddenAncestor,
            FormKit.window(of: draft.textView) === self else { return }
        makeFirstResponder(draft.textView)
    }

    /// Whether `event` is typing the composer should take: a printable key with no Command or Control (key equivalents
    /// and shortcuts are not typing), with no sheet up on the window and nothing that takes text holding the keyboard (the
    /// composer itself, an edit in place, the search field's editor and every other text input keep their keys).
    /// The destination decides whether Space is text or an action on the focused view.
    package func takesTypingForTheComposer(_ event: NSEvent) -> Bool {
        guard TypingForward.isTyping(event), !isUnderSheet else {
            return false
        }
        return !(firstResponder is any NSTextInputClient)
    }

    /// Whether the focused view holds an input method's marked text. While it does, F6 and ⇧F6 go to the focused view
    /// and through it to the input method, which may use them (the Japanese one converts with F6): no command runs while
    /// text is marked (3.29.8, C103).
    package var isComposing: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// Offers the event to commands owned by this window's current focus.
    private func handleRegisteredShortcut(_ event: NSEvent) -> KeyEquivalentAnswer {
        if !isComposing, !isUnderSheet, let viewer = MediaViewer.showing(in: self) {
            if viewer.focusedButtonTakesSpace(event) { return .notHandled }
            if viewer.key(event) { return .handled }
        }
        return shortcuts.handle(
            event, textHasFocus: firstResponder is any NSTextInputClient,
            hasMarkedText: isComposing, windowUnderSheet: isUnderSheet)
    }

    /// Gives scoped commands the first answer before the window's older menu callbacks.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown { takeKeyboardInput() }
        if returningComposer?.takeShortcut(event, in: self) == true { return true }
        focusDraftAfterEdit(for: event)
        if isComposing {
            // AppKit considers the main menu next if the window declines a key equivalent.
            firstResponder?.keyDown(with: event)
            return true
        }
        if handleRegisteredShortcut(event) == .handled { return true }
        switch keyEquivalents(event) {
        case .handled: return true
        case .notHandled: return super.performKeyEquivalent(with: event)
        }
    }
}

/// A stop of the key-view loop, held weakly so the loop keeps no view the window let go of.
private struct WeakKeyView {
    /// The stop.
    weak var view: NSView?

    /// `view`, held weakly.
    init(_ view: NSView) {
        self.view = view
    }
}

/// Whether the shell answered a key equivalent itself.
nonisolated package enum KeyEquivalentAnswer: Sendable, Equatable {
    /// The shell answered it (with a sheet or a beep).
    case handled
    /// The menus and the views answer it.
    case notHandled
}

/// The identifiers through which the shell's views name their design region and geometry part for the render
/// harness (DESIGN.md 5.5: `fabric.design.<region>` and `fabric.part.<part>`, space-separated).
nonisolated package enum ShellIdentifier {
    /// The field.
    package static let field = NSUserInterfaceItemIdentifier("fabric.design.field")
    package static let rail = NSUserInterfaceItemIdentifier("fabric.design.rail")
    package static let listPane = NSUserInterfaceItemIdentifier("fabric.design.list-pane")
    package static let conversationCard = NSUserInterfaceItemIdentifier("fabric.design.card")
    package static let rightCard = NSUserInterfaceItemIdentifier("fabric.design.card fabric.part.right-card")
    /// The conversation header's title and tab rows.
    package static let conversationHeader = NSUserInterfaceItemIdentifier("fabric.design.conversation-header")
    /// The right card's own header.
    package static let sideCardHeader = NSUserInterfaceItemIdentifier("fabric.design.side-card-header")
    /// The header's hairline (a part only: the header's region is the header view's).
    package static let headerHairline = NSUserInterfaceItemIdentifier("fabric.part.header-hairline")
    /// A rail tab tile.
    package static let railTab = NSUserInterfaceItemIdentifier("fabric.design.rail fabric.part.rail-tab")
    /// A rail space tile.
    package static let railSpace = NSUserInterfaceItemIdentifier("fabric.design.rail fabric.part.rail-space")
    /// Another rail tile (the account tile and the own avatar).
    package static let railTile = NSUserInterfaceItemIdentifier("fabric.design.rail fabric.part.rail-tile")
    /// The + circle: in the rail, but a circle, not one of the 10 pt tiles.
    package static let railCreate = NSUserInterfaceItemIdentifier("fabric.design.rail")
    /// The rail's space region under its tabs: no region of its own (its tiles name the rail's).
    package static let spaceRegion = NSUserInterfaceItemIdentifier("fabric.shell.space-region")
}
