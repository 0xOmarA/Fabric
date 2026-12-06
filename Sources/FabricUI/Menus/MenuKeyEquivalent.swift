package import AppKit

/// A menu item's key equivalent: a character and modifiers, normalised so equal shortcuts compare equal (an upper-case
/// letter means Shift; ES 1.8.8, DESKTOP-04).
///
/// Every command is an `NSMenuItem` with a character key equivalent, which AppKit matches by character, so it is
/// layout independent and shows in the menu; no `keyDown` handler intercepts keys.
nonisolated package struct MenuKeyEquivalent: Sendable, Hashable, Codable, CustomStringConvertible {
    /// The key: a lower-case character or a function-key character.
    package let key: String
    /// The modifiers, Shift included when the key implies it.
    package let modifiers: MenuModifiers

    /// A key equivalent of `key` with `modifiers`; an upper-case letter adds Shift.
    package init(_ key: String, _ modifiers: MenuModifiers) {
        let lowered = key.lowercased()
        self.key = lowered
        self.modifiers = lowered == key ? modifiers : modifiers.union(.shift)
    }

    /// The key equivalent of a built menu item, or `nil` when it has none.
    package init?(of item: NSMenuItem) {
        guard !item.keyEquivalent.isEmpty else {
            return nil
        }
        self.init(item.keyEquivalent, MenuModifiers(item.keyEquivalentModifierMask))
    }

    /// Whether an event carries this shortcut on the current keyboard layout.
    package func matches(_ event: NSEvent) -> Bool {
        guard MenuModifiers(event.modifierFlags) == modifiers else { return false }
        if key == "\t", event.keyCode == 48 { return true }
        let ignoring = event.charactersIgnoringModifiers?.lowercased()
        if key == "\r", ignoring == "\u{3}" || event.characters(byApplyingModifiers: []) == "\u{3}" { return true }
        if ignoring == key { return true }
        guard modifiers.contains(.shift), let ignoring else { return false }
        // Shift can turn a number into punctuation. These are the Mac number-row positions.
        let digits: [UInt16: String] = [29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9"]
        if digits[event.keyCode] == key { return true }
        // The recorder stores the base character. Use the key code only when it accounts for the character AppKit delivered.
        guard event.characters(byApplyingModifiers: [.shift])?.lowercased() == ignoring else { return false }
        return event.characters(byApplyingModifiers: [])?.lowercased() == key
    }

    /// The shortcut as menus print it, for test failures.
    package var description: String {
        let glyphs: [(MenuModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return glyphs.filter { modifiers.contains($0.0) }.map(\.1).joined() + key
    }

    /// The key as a readable, menu-style label in the panel or Settings.
    package var display: String {
        let keyLabel: String
        switch key {
        case "\t": keyLabel = "Tab"
        case "\r": keyLabel = "Return"
        case "\u{3}": keyLabel = "Enter"
        case "\u{1b}": keyLabel = "Esc"
        case "\u{7f}": keyLabel = "Delete"
        case " ": keyLabel = "Space"
        case Self.upArrow: keyLabel = "↑"
        case Self.downArrow: keyLabel = "↓"
        case Self.pageUp: keyLabel = "Page Up"
        case Self.leftArrow: keyLabel = "←"
        case Self.rightArrow: keyLabel = "→"
        case Self.pageDown: keyLabel = "Page Down"
        default:
            if let raw = key.unicodeScalars.first?.value, (UInt32(NSF1FunctionKey)...UInt32(NSF35FunctionKey)).contains(raw) {
                keyLabel = "F\(raw - UInt32(NSF1FunctionKey) + 1)"
            } else {
                keyLabel = key.uppercased()
            }
        }
        return String(description.dropLast(key.count)) + keyLabel
    }

    /// The keys as Slack's tooltip caps them, one cap each: ⌘ first, then the other modifiers by name, then the key.
    package var caps: [String] {
        var caps: [String] = modifiers.contains(.command) ? ["⌘"] : []
        if modifiers.contains(.control) { caps.append("Ctrl") }
        if modifiers.contains(.option) { caps.append("Option") }
        if modifiers.contains(.shift) { caps.append("Shift") }
        let glyphs = description.prefix { "⌃⌥⇧⌘".contains($0) }.count
        return caps + [String(display.dropFirst(glyphs))]
    }

    /// Whether a search matches the key glyphs or typed names such as Command or Ctrl.
    package func matchesSearch(_ query: String) -> Bool {
        if display.localizedCaseInsensitiveContains(query) { return true }
        let held: [String: MenuModifiers] = [
            "command": .command, "cmd": .command, "control": .control, "ctrl": .control,
            "option": .option, "opt": .option, "alt": .option, "shift": .shift,
        ]
        let words = query.lowercased().split { $0.isWhitespace || $0 == "+" }
        guard !words.isEmpty else { return false }
        let keyName = display.drop { "⌃⌥⇧⌘".contains($0) }.lowercased()
        return words.allSatisfy { word in
            if let modifier = held[String(word)] { return modifiers.contains(modifier) }
            return keyName == word
        }
    }

    /// The up arrow's key character.
    package static let upArrow = String(UnicodeScalar(UInt32(NSUpArrowFunctionKey)).map(Character.init) ?? " ")
    /// The down arrow's key character.
    package static let downArrow = String(UnicodeScalar(UInt32(NSDownArrowFunctionKey)).map(Character.init) ?? " ")
    /// The left arrow's key character.
    package static let leftArrow = String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey)).map(Character.init) ?? " ")
    /// The right arrow's key character.
    package static let rightArrow = String(UnicodeScalar(UInt32(NSRightArrowFunctionKey)).map(Character.init) ?? " ")
    /// The Page Down key character.
    package static let pageDown = String(UnicodeScalar(UInt32(NSPageDownFunctionKey)).map(Character.init) ?? " ")
    /// The Page Up key character.
    package static let pageUp = String(UnicodeScalar(UInt32(NSPageUpFunctionKey)).map(Character.init) ?? " ")
}

/// Modifier keys of a key equivalent, a `Sendable` value of AppKit's mask.
nonisolated package struct MenuModifiers: OptionSet, Sendable, Hashable, Codable {
    /// The bits.
    package let rawValue: Int
    /// ⌘.
    package static let command = MenuModifiers(rawValue: 1)
    /// ⇧.
    package static let shift = MenuModifiers(rawValue: 2)
    /// ⌥.
    package static let option = MenuModifiers(rawValue: 4)
    /// ⌃.
    package static let control = MenuModifiers(rawValue: 8)

    /// Modifiers from their bits.
    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// The modifiers of an AppKit mask.
    package init(_ mask: NSEvent.ModifierFlags) {
        var modifiers: MenuModifiers = []
        if mask.contains(.command) { modifiers.insert(.command) }
        if mask.contains(.shift) { modifiers.insert(.shift) }
        if mask.contains(.option) { modifiers.insert(.option) }
        if mask.contains(.control) { modifiers.insert(.control) }
        self = modifiers
    }

    /// The AppKit mask.
    package var mask: NSEvent.ModifierFlags {
        var mask: NSEvent.ModifierFlags = []
        if contains(.command) { mask.insert(.command) }
        if contains(.shift) { mask.insert(.shift) }
        if contains(.option) { mask.insert(.option) }
        if contains(.control) { mask.insert(.control) }
        return mask
    }
}

/// The macOS shortcuts Fabric must not reuse (ES 1.8.8): each is either absent from Fabric's menus or bound to the
/// one system action it stands for.
nonisolated package enum ReservedShortcuts {
    /// The one key two menu items share (DESIGN.md 3.29.8): ⇧⌘U, Slack's Add Link… in the message box, which takes it
    /// while it has the keyboard, and Conversation › Mark as Read and Mark as Unread everywhere else.
    package static let sharedWithTheMessageBox = MenuKeyEquivalent("u", [.command, .shift])

    /// A reserved shortcut and the only action it may be bound to, if any.
    package struct Entry: Sendable {
        /// The shortcut.
        package let shortcut: MenuKeyEquivalent
        /// The system action that may carry it, by selector name; `nil` when no menu item may use it.
        package let allowedAction: String?
    }

    /// System key combinations and the native menu actions that can keep their conventional equivalents.
    package static let all: [Entry] = [
        Entry(shortcut: MenuKeyEquivalent("`", [.command]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("`", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("\t", [.command]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent(" ", [.command]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent(" ", [.control]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent(" ", [.control, .option]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent(" ", [.control, .command]), allowedAction: "orderFrontCharacterPalette:"),
        Entry(shortcut: MenuKeyEquivalent("\t", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent(" ", [.command, .option]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("\u{1b}", [.command, .option]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("q", [.command, .control]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("q", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("q", [.command, .option, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("3", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("4", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("5", [.command, .shift]), allowedAction: nil),
        Entry(shortcut: MenuKeyEquivalent("q", [.command]), allowedAction: "terminate:"),
        Entry(shortcut: MenuKeyEquivalent("h", [.command]), allowedAction: "hide:"),
        Entry(shortcut: MenuKeyEquivalent("h", [.command, .option]), allowedAction: "hideOtherApplications:"),
        Entry(shortcut: MenuKeyEquivalent("m", [.command]), allowedAction: "performMiniaturize:"),
    ]

    /// The text system's standard shortcuts (⌘B, ⌘I, ⌘U, ⌘G, ⌘Z) and the standard action, with its tag, each must be bound
    /// to. ⌘F (Search) and ⌘E (Edit Last Message) are the two exceptions of CR-W14-6, as in Messages. ⌘B, ⌘I and ⌘U keep
    /// their meaning but are the message box's own toggles (the owner's report of 2026-11-18: the font manager's
    /// `addFontTrait:` left the box unchanged), since the box is the only rich text Fabric edits; each toggles its style on
    /// the selection, or as the typing state.
    package static let textSystem: [StandardBinding] = [
        StandardBinding(shortcut: MenuKeyEquivalent("b", [.command]), action: "toggleComposerBold:", tag: 0),
        StandardBinding(shortcut: MenuKeyEquivalent("i", [.command]), action: "toggleComposerItalic:", tag: 0),
        StandardBinding(shortcut: MenuKeyEquivalent("u", [.command]), action: "toggleComposerUnderline:", tag: 0),
        StandardBinding(shortcut: MenuKeyEquivalent("g", [.command]), action: "performTextFinderAction:", tag: NSTextFinder.Action.nextMatch.rawValue),
        StandardBinding(shortcut: MenuKeyEquivalent("z", [.command]), action: "undo:", tag: 0),
    ]

    /// A standard shortcut and its standard action.
    package struct StandardBinding: Sendable {
        /// The shortcut.
        package let shortcut: MenuKeyEquivalent
        /// The action's selector name.
        package let action: String
        /// The item's tag the action reads (a font trait, a finder action), 0 when it reads none.
        package let tag: Int
    }
}
