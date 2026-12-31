package import AppKit

/// The in-app driver's `keys` command: key presses handed to the test copy's own window in process, as AppKit hands it a
/// person's keys, for the real-app rows of the message box (lists continued and left by keyboard, Slack's format keys).
/// Nothing is posted to the session: no CGEvent, no other process, no other window of the copy, the pointer and the
/// focus of the Mac untouched, so the copy need not come forward and nothing the person types elsewhere is affected.
///
/// A key with Command among its modifiers is a key equivalent, delivered as the application delivers one to its key
/// window: first to the window's views (`performKeyEquivalent`), then to the enabled item of the copy's own menu bar with
/// that key, whose action goes up the responder chain from the window's first responder (`tryToPerform`), the way a
/// Format item reaches the box (no menu is shown or tracked). The item is not validated against this window: AppKit
/// validates against the key window, which a test copy's window is not; the row judges what the action did. Every other key is a key-down sent to the window
/// (`sendEvent`), which reaches the first responder's `keyDown` and the text system's key bindings.
@MainActor
package enum SuiteKeys {
    /// One key press.
    package struct Key: Equatable {
        /// The characters it types.
        package let characters: String
        /// Its virtual key code.
        package let keyCode: UInt16
        package let modifiers: NSEvent.ModifierFlags
    }

    /// The modifiers a token may name before its key, joined by "+": `shift+return`, `opt+shift+cmd+c`.
    static let modifierNames: [String: NSEvent.ModifierFlags] = ["shift": .shift, "cmd": .command, "opt": .option, "ctrl": .control]

    /// The keys a token may name, with their characters and key codes.
    static let named: [String: (characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags)] = [
        "return": ("\r", 36, []), "tab": ("\t", 48, []), "backspace": ("\u{7F}", 51, []), "escape": ("\u{1B}", 53, []),
        "space": (" ", 49, []), "left": (function(NSLeftArrowFunctionKey), 123, [.numericPad, .function]),
        "right": (function(NSRightArrowFunctionKey), 124, [.numericPad, .function]),
        "down": (function(NSDownArrowFunctionKey), 125, [.numericPad, .function]),
        "up": (function(NSUpArrowFunctionKey), 126, [.numericPad, .function]),
        "home": (function(NSHomeFunctionKey), 115, [.function]), "end": (function(NSEndFunctionKey), 119, [.function]),
        "pageup": (function(NSPageUpFunctionKey), 116, [.function]), "pagedown": (function(NSPageDownFunctionKey), 121, [.function]),
    ]

    /// The key codes of the US layout's characters, for a key equivalent's event.
    static let codes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    /// The modifiers a key equivalent is matched on.
    static let equivalentMask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// The characters of a function key.
    private static func function(_ code: Int) -> String {
        String(Character(UnicodeScalar(UInt32(code)) ?? " "))
    }

    /// The presses `token` stands for: `text:<characters>` types each character; otherwise `[modifier+]...key`, the key a
    /// name of `named` or one character. Nil for a token it cannot read.
    package static func keys(_ token: String) -> [Key]? {
        if token.hasPrefix("text:") {
            let text = token.dropFirst(5)
            return text.isEmpty ? nil : text.map { Key(characters: String($0), keyCode: codes[$0.lowercased().first ?? $0] ?? 0, modifiers: []) }
        }
        var parts = token.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // A "+" key itself: "cmd++".
        if token.hasSuffix("++") {
            parts = Array(parts.dropLast(2)) + ["+"]
        }
        guard let last = parts.last, !last.isEmpty else {
            return nil
        }
        var modifiers: NSEvent.ModifierFlags = []
        for name in parts.dropLast() {
            guard let flag = modifierNames[name] else {
                return nil
            }
            modifiers.insert(flag)
        }
        if let key = named[last] {
            let characters = last == "tab" && modifiers.contains(.shift) ? "\u{19}" : key.characters
            return [Key(characters: characters, keyCode: key.keyCode, modifiers: modifiers.union(key.flags))]
        }
        guard last.count == 1, let character = last.first else {
            return nil
        }
        return [Key(characters: last, keyCode: codes[character] ?? 0, modifiers: modifiers)]
    }

    /// `keys <pid> <query> <token>...`: makes `view` the first responder of `window`, the window it is in, then presses
    /// each token's keys in order; one line per token saying what took it. A window target uses its current first responder. Fails (4) at the first key equivalent nothing
    /// takes, and (64) on a token it cannot read, before any key is pressed.
    static func press(_ tokens: [String], into view: NSView? = nil, in window: NSWindow?) -> SuiteDriverCommands.Answer {
        var presses: [(String, [Key])] = []
        for token in tokens where token != "focus-only" {
            guard let keys = keys(token) else {
                return .failed(64, "keys: cannot read the key “\(token)” (text:<characters>, or [shift+][cmd+][opt+][ctrl+] and return, tab, backspace, escape, space, left, right, up, down, home, end, pageup, pagedown or one character)")
            }
            presses.append((token, keys))
        }
        guard let window else {
            return .failed(4, "keys: the element's view is in no window")
        }
        if let view {
            let activeEditor = (view as? NSControl)?.currentEditor()
            let alreadyFocused = window.firstResponder === view || (activeEditor != nil && window.firstResponder === activeEditor)
            guard alreadyFocused || window.makeFirstResponder(view) else {
                return .failed(4, "keys: the window would not give the keyboard to the element's view")
            }
        }
        var lines: [String] = []
        for (token, keys) in presses {
            var taken = "typed"
            for key in keys {
                guard let event = event(key, in: window) else {
                    return .failed(4, (lines + ["\(token): AppKit made no event of it"]).joined(separator: "\n"))
                }
                if key.modifiers.contains(.command) {
                    guard let by = equivalent(event, key, in: window) else {
                        return .failed(4, (lines + ["\(token): no view of the window and no enabled item of the menu bar takes it"]).joined(separator: "\n"))
                    }
                    taken = by
                } else {
                    window.sendEvent(event)
                    if let release = Self.event(key, in: window, type: .keyUp) {
                        window.sendEvent(release)
                    }
                }
            }
            lines.append("\(token): \(taken)")
        }
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        return .done((lines + ["keyboard: \(responder)"]).joined(separator: "\n") + "\n")
    }

    /// A key event for the isolated window.
    static func event(_ key: Key, in window: NSWindow, type: NSEvent.EventType = .keyDown) -> NSEvent? {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: key.modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
            isARepeat: false, keyCode: key.keyCode)
    }

    /// Delivers the key equivalent `event` as the application would to its key window; says what took it, nil when
    /// nothing did.
    private static func equivalent(_ event: NSEvent, _ key: Key, in window: NSWindow) -> String? {
        if window.performKeyEquivalent(with: event) {
            return "taken by the window's views"
        }
        guard let bar = NSApplication.shared.mainMenu else {
            return nil
        }
        for (item, path) in items(of: bar, path: []) where matches(item, key) {
            guard let action = item.action, item.isEnabled else {
                continue
            }
            let name = "the menu item \((path + [item.title]).joined(separator: " › "))"
            if let own = item.target {
                if own.responds(to: action), NSApplication.shared.sendAction(action, to: own, from: item) {
                    return name
                }
                continue
            }
            // AppKit walks the responder chain from the window's first responder, then the application and its
            // delegate (`tryToPerform`), as the menu bar's item sends its action to the key window's chain.
            if window.firstResponder?.tryToPerform(action, with: item) == true || NSApplication.shared.tryToPerform(action, with: item) {
                return name
            }
        }
        return nil
    }

    /// Whether `item`'s key equivalent is `key`: the same character, an upper-case one standing for Shift, and the same
    /// modifiers.
    static func matches(_ item: NSMenuItem, _ key: Key) -> Bool {
        var character = item.keyEquivalent
        var modifiers = item.keyEquivalentModifierMask.intersection(equivalentMask)
        guard character.count == 1 else {
            return false
        }
        if character != character.lowercased() {
            character = character.lowercased()
            modifiers.insert(.shift)
        }
        return character == key.characters.lowercased() && modifiers == key.modifiers.intersection(equivalentMask)
    }

    /// Every item of `menu` and its submenus, in menu bar order, each with the titles of the menus above it.
    private static func items(of menu: NSMenu, path: [String]) -> [(NSMenuItem, [String])] {
        menu.items.flatMap { item in
            [(item, path)] + (item.submenu.map { items(of: $0, path: path + [item.title]) } ?? [])
        }
    }
}
