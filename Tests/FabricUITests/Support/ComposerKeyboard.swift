import AppKit
import FabricComponents
import FabricProtocol
import FabricRichText
import FabricTestViews
import FabricUI

/// A composer text view in a window of the test's own that is never ordered on screen, driven by key events posted to
/// that window in process, as AppKit delivers a person's keys: characters and editing keys through `sendEvent`, which
/// reaches the text view's `keyDown` and the text system's key bindings, and key equivalents through
/// `performKeyEquivalent`, which the application sends the key window before its menu bar. Nothing reaches the session,
/// another window or the real pointer; the general pasteboard is never touched.
///
/// Undo groups follow the posted events as `ComposerHarness`'s do: `EventUndoManager` opens an event's group at its first
/// registration and each key closes it, where the app's run loop would.
@MainActor
final class ComposerKeyboard {
    /// The window holding the view, never shown.
    let window: NSWindow
    /// The view under test.
    let view: ComposerTextView
    /// What the view asked of its controller.
    let actions = RecordingComposerActions()
    /// The view's undo manager.
    let undo = EventUndoManager()
    /// Hands the undo manager to the view.
    private let undoSource: KeyboardUndoSource
    /// The live menu using the keyboard's local assignments.
    private let menuBar: FabricMenuBar

    /// A composer 480 pt wide in light appearance, holding the keyboard focus of its window.
    init(returnSetting: ReturnKeySetting = .returnSends, bindings: ShortcutBindings = ShortcutBindings()) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view = ComposerTextView(typography: .standard)
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        view.appearance = NSAppearance(named: .aqua)
        // The message box draws no background of its own (`ComposerSurfaceView.bind`), so the marks are what is drawn.
        view.drawsBackground = false
        undoSource = KeyboardUndoSource(undo: undo)
        menuBar = MainMenuBuilder.build(bindings: bindings)
        view.shortcutBindings = bindings
        view.delegate = undoSource
        view.actions = actions
        view.returnSetting = returnSetting
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        content.addSubview(view)
        window.contentView = content
        window.makeFirstResponder(view)
    }

    /// Closes the window.
    func close() {
        window.close()
    }

    /// The keys a test presses.
    enum Key {
        /// Return.
        case returnKey
        /// Down arrow.
        case down
        /// Right arrow.
        case right
        /// Up arrow.
        case up
        /// Backspace.
        case backspace
        /// Tab.
        case tab
        /// Shift-Tab.
        case backtab
    }

    /// Types `text` one key at a time; a newline is Shift-Return, the new-line key of the default Return setting.
    func type(_ text: String) {
        for character in text {
            if character == "\n" {
                press(.returnKey, [.shift])
            } else {
                post(characters: String(character), keyCode: 0, modifiers: [])
            }
        }
    }

    /// Presses `key` with `modifiers`.
    func press(_ key: Key, _ modifiers: NSEvent.ModifierFlags = []) {
        let arrow = { (code: Int) in String(UnicodeScalar(UInt32(code)).map(Character.init) ?? " ") }
        switch key {
        case .returnKey: post(characters: "\r", keyCode: 36, modifiers: modifiers)
        case .down: post(characters: arrow(NSDownArrowFunctionKey), keyCode: 125, modifiers: modifiers.union([.numericPad, .function]))
        case .right: post(characters: arrow(NSRightArrowFunctionKey), keyCode: 124, modifiers: modifiers.union([.numericPad, .function]))
        case .up: post(characters: arrow(NSUpArrowFunctionKey), keyCode: 126, modifiers: modifiers.union([.numericPad, .function]))
        case .backspace: post(characters: "\u{7F}", keyCode: 51, modifiers: modifiers)
        case .tab: post(characters: "\t", keyCode: 48, modifiers: modifiers)
        case .backtab: post(characters: "\u{19}", keyCode: 48, modifiers: modifiers.union(.shift))
        }
    }

    /// Presses `count` Backspaces.
    func backspace(_ count: Int) {
        for _ in 0..<count {
            press(.backspace)
        }
    }

    /// A key equivalent: `character` on the key `keyCode` with `modifiers` (Command among them), handled as the
    /// application handles one for its key window: the window's views first (`performKeyEquivalent`), then the first
    /// enabled item of the menu bar the app builds with that key, whose action goes to the window's first responder, the
    /// way the responder chain carries a Format item to the box; whether anything took it.
    @discardableResult
    func shortcut(_ character: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)
        else {
            return false
        }
        defer { undo.endEvent() }
        if window.performKeyEquivalent(with: event) {
            return true
        }
        let wanted = MenuKeyEquivalent(character, MenuModifiers(modifiers))
        let responder = window.firstResponder
        for item in Self.items(of: menuBar.menu) where MenuKeyEquivalent(of: item) == wanted {
            guard let action = item.action, let responder, responder.responds(to: action),
                (responder as? any NSMenuItemValidation)?.validateMenuItem(item) ?? true
            else {
                continue
            }
            return NSApp.sendAction(action, to: responder, from: item)
        }
        return false
    }

    /// Every item of `menu` and its submenus, in menu bar order.
    private static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(of:)) ?? []) }
    }

    /// Slack's key for `format`, pressed.
    @discardableResult
    func shortcut(for format: ComposerFormat) -> Bool {
        let codes: [String: UInt16] = ["b": 11, "i": 34, "u": 32, "x": 7, "c": 8, "7": 26, "8": 28, "9": 25]
        let key = format.keyEquivalent
        var flags: NSEvent.ModifierFlags = []
        if key.modifiers.contains(.command) { flags.insert(.command) }
        if key.modifiers.contains(.shift) { flags.insert(.shift) }
        if key.modifiers.contains(.option) { flags.insert(.option) }
        if key.modifiers.contains(.control) { flags.insert(.control) }
        return shortcut(key.key, keyCode: codes[key.key] ?? 0, flags)
    }

    /// Posts one key-down to the window, then ends its event.
    private func post(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        else {
            return
        }
        window.sendEvent(event)
        undo.endEvent()
    }

    /// Selects `range` of the text, as a drag would.
    func select(_ range: NSRange) {
        view.setSelectedRange(range)
    }

    /// The caret at the end of the text.
    func caretToEnd() {
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    }

    /// The document the box would send.
    var document: RichDocument {
        view.document
    }

    /// What the box would send: the `body` and, when the message is formatted, its `formatted_body`, from the send path's
    /// own builder.
    var sent: (body: String, html: String?) {
        let outgoing = OutgoingText(draft: view.document, names: NoMentionNames())
        switch outgoing.format {
        case .html(let formatted): return (outgoing.body, formatted.body)
        case .plain: return (outgoing.body, nil)
        }
    }

    /// The marks drawn now: each kind with its rectangle.
    var marks: [ComposerDrawnMark] {
        view.currentMarks()
    }

    /// The markers drawn now, top to bottom.
    var markers: [String] {
        marks.compactMap { mark in
            if case .marker(let text) = mark.kind { text } else { nil }
        }
    }

    /// The view as drawn, at the renderer's scale.
    func pixels() throws -> PixelGrid {
        _ = view.currentMarks()
        return try PixelGrid(ComponentGallery.bitmap(of: view))
    }

    /// Whether `colour` is `role` as the light appearance draws it: its alpha within a rounding step, and both laid over
    /// white alike (the code fills are 4 percent ink, so their colour is read as it shows on a white card).
    static func looks(_ colour: SRGBValue, like role: ColourRole) -> Bool {
        var expected: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            expected = FabricColor.color(role).usingColorSpace(.sRGB)
        }
        guard let expected, abs(colour.alpha - expected.alphaComponent) < 0.03 else {
            return false
        }
        let overWhite = { (component: CGFloat, alpha: CGFloat) in component * alpha + (1 - alpha) }
        let close = { (lhs: CGFloat, rhs: CGFloat) in abs(overWhite(lhs, colour.alpha) - overWhite(rhs, expected.alphaComponent)) < 0.015 }
        return close(colour.red, expected.redComponent) && close(colour.green, expected.greenComponent) && close(colour.blue, expected.blueComponent)
    }

    /// How many pixels of `rect` (view points) are drawn at all (any ink, any alpha above a tenth).
    static func inked(_ grid: PixelGrid, in rect: CGRect) -> Int {
        var count = 0
        let scale = CGFloat(ComponentGallery.scale)
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) where grid[x: x, y: y].alpha > 0.1 {
                count += 1
            }
        }
        return count
    }
}

/// The text view's delegate in the keyboard tests: it only supplies the undo manager.
@MainActor
private final class KeyboardUndoSource: NSObject, NSTextViewDelegate {
    /// The manager.
    let undo: UndoManager

    /// A source of `undo`.
    init(undo: UndoManager) {
        self.undo = undo
    }

    /// The composer's undo manager.
    func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }
}
