package import AppKit
internal import FabricStrings

/// The main window (DESIGN.md 3.3.1): full-size content under a transparent titlebar, a hidden title, the compact
/// unified toolbar with no separator, so the field shows through the 40 pt band and the window takes the compact
/// toolbar's 20 pt corners.
///
/// Key equivalents first go to `keyEquivalents`, so a key whose item is hidden still gets its answer (⌥⌘M for a guest,
/// 3.29). F6 and ⇧F6 go to `regionKeys` before any view sees them, since no menu owns them and the focused text view
/// would otherwise take them (3.0, 3.29.8), except while an input method has marked text there: then they are the
/// input method's (C103). The key-view loop is Fabric's own (`KeyViewLoop`): the toolbar, then the regions
/// `keyViewRegions` names in 3.32.5's order (the rail, the list pane, the cards), each in reading order, then whatever
/// else the window draws. The window links it after every layout and again before every Tab and ⇧Tab, so the
/// `nextKeyView` chain Full Keyboard Access and the key-view audits read is the one Tab walks, and a Tab no view used
/// moves along it.
///
/// ```swift
/// let window = ShellWindow(size: NSSize(width: 1_280, height: 800))
/// window.keyEquivalents = { event in controller.answerHiddenKey(event) }
/// window.regionKeys = { direction in controller.cycleRegions(direction) }
/// window.keyViewRegions = { [[rail], [listPane], [card, composer.textView, composerBox]] }
/// ```
package final class ShellWindow: NSWindow {
    /// Answers key equivalents before the menus do.
    package var keyEquivalents: (NSEvent) -> KeyEquivalentAnswer = { _ in .notHandled }
    /// Moves focus to the next or previous region (F6, ⇧F6).
    package var regionKeys: (FocusDirection) -> KeyEquivalentAnswer = { _ in .notHandled }
    /// The regions of the key-view loop after the toolbar, in 3.32.5's order, each as its parts (`KeyViewLoop.stops`).
    package var keyViewRegions: () -> [[NSView]] = { [] }
    /// The stops the loop linked last, so a view that stops being one leaves the loop.
    private var linkedStops: [WeakKeyView] = []

    /// The style mask of the main window.
    package static let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    /// The smallest content size (3.3.1, `minimumWindowIs760By480`).
    package static let minimumSize = NSSize(width: MetricToken.windowMinimum.numbers[0], height: MetricToken.windowMinimum.numbers[1])

    /// A window of content size `size`, with 3.3.1's chrome.
    package init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: Self.style, backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        toolbarStyle = .unifiedCompact
        titlebarSeparatorStyle = .none
        contentMinSize = Self.minimumSize
        title = L10n.menuFabricWindow()
        autorecalculatesKeyViewLoop = false
    }

    /// Links the key-view loop in 3.32.5's order over the views the window draws now: the toolbar's items, the regions
    /// of `keyViewRegions`, then every other stop of the content view (`KeyViewLoop`).
    override package func recalculateKeyViewLoop() {
        guard let content = contentView else {
            super.recalculateKeyViewLoop()
            return
        }
        let items = toolbar?.items.compactMap(\.view).filter { $0.window === self } ?? []
        let stops = KeyViewLoop.stops(toolbar: items, regions: keyViewRegions(), rest: content)
        KeyViewLoop.link(stops, replacing: linkedStops.compactMap(\.view))
        linkedStops = stops.map(WeakKeyView.init)
    }

    /// Lays the window out, then links the key-view loop over the views as they are now placed, so the chain follows
    /// the shell whenever it changes (3.32.5).
    override package func layoutIfNeeded() {
        super.layoutIfNeeded()
        recalculateKeyViewLoop()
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
    /// the responder chain) moves along the key-view loop from the focused view, so no control is a dead end (3.0).
    override package func keyDown(with event: NSEvent) {
        guard let direction = Self.tabDirection(of: event), let focused = firstResponder as? NSView else {
            super.keyDown(with: event)
            return
        }
        switch direction {
        case .forward: selectKeyView(following: focused)
        case .backward: selectKeyView(preceding: focused)
        }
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

    /// Hands F6 and ⇧F6 to `regionKeys` unless an input method is composing; every other event goes on as AppKit sends
    /// it.
    override package func sendEvent(_ event: NSEvent) {
        if let direction = Self.regionDirection(of: event), !isComposing, regionKeys(direction) == .handled {
            return
        }
        super.sendEvent(event)
    }

    /// Whether the focused view holds an input method's marked text. While it does, F6 and ⇧F6 go to the focused view
    /// and through it to the input method, which may use them (the Japanese one converts with F6): no command runs while
    /// text is marked (3.29.8, C103).
    package var isComposing: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// The direction F6 (forward) or ⇧F6 (backward) moves in, for a key-down of F6 with no other modifier; nil for any
    /// other event.
    package static func regionDirection(of event: NSEvent) -> FocusDirection? {
        guard event.type == .keyDown, event.specialKey == .f6 else {
            return nil
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch modifiers {
        case []: return .forward
        case [.shift]: return .backward
        default: return nil
        }
    }

    /// Gives `keyEquivalents` the first answer.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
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
    /// The rail.
    package static let rail = NSUserInterfaceItemIdentifier("fabric.design.rail")
    /// The list pane.
    package static let listPane = NSUserInterfaceItemIdentifier("fabric.design.list-pane")
    /// The conversation card.
    package static let conversationCard = NSUserInterfaceItemIdentifier("fabric.design.card")
    /// The right card.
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
    /// The space column left of the rail, Slack's workspace switcher: no region of its own (its tiles name the rail's).
    package static let spaceColumn = NSUserInterfaceItemIdentifier("fabric.shell.space-column")
}
