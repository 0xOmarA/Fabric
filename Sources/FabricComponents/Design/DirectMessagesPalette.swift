package import AppKit

/// Foreground, backing and interactive colors for the neutral Direct Messages pane.
nonisolated package enum DirectMessagesInk: Sendable, CaseIterable {
    /// The opaque pane behind the header and list.
    case surface
    /// A read conversation and ordinary header controls.
    case text
    /// Unread names and emphasized controls.
    case unread
    /// Times, context and secondary controls.
    case metadata
    /// The hover fill beneath an unselected row or header control.
    case hover
    /// The selected row in the key window.
    case selected
    /// The selected row in an inactive window.
    case inactiveSelection
    /// Ink over a selected row in the key window.
    case selectedInk
    /// Ink over a selected row in an inactive window.
    case inactiveSelectionInk
    /// The row's keyboard focus edge.
    case focus
    /// A separator between direct conversations.
    case separator
    /// A backing for a room glyph and other passive marks.
    case tile
    /// The find field's fill, a step lighter than the pane.
    case field
    /// The presence dot on a read or inactive row.
    case presence
    /// The presence dot over the selected fill.
    case selectedPresence
    /// The status of a message that could not be sent.
    case failure
}

/// A neutral sidebar palette scoped to the Direct Messages destination (DESIGN 3.5.5, C34).
nonisolated package enum DirectMessagesPalette {
    /// Paints the opaque backing in the caller's graphics context and clip.
    package static func drawSurface(in context: CGContext, rect: CGRect, dark: Bool, increasedContrast: Bool) {
        context.setFillColor(color(.surface, dark: dark, increasedContrast: increasedContrast).cgColor)
        context.fill(rect)
    }

    /// Resolves the role for the current light or dark appearance and contrast preference.
    package static func color(_ role: DirectMessagesInk, dark: Bool, increasedContrast: Bool) -> NSColor {
        let table = values(role)
        let hex = dark ? (increasedContrast ? table.darkHigh : table.dark) : (increasedContrast ? table.lightHigh : table.light)
        return NSColor(
            srgbRed: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255, alpha: 1)
    }

    /// The four appearances maintain label, selected-ink, and focus contrast against their own surface.
    private static func values(_ role: DirectMessagesInk) -> (light: UInt32, dark: UInt32, lightHigh: UInt32, darkHigh: UInt32) {
        switch role {
        case .surface: (0xf6f7f9, 0x20242b, 0xffffff, 0x15181c)
        case .text: (0x27323f, 0xdee5ef, 0x16212b, 0xffffff)
        case .unread: (0x142338, 0xf3f7fd, 0x101820, 0xffffff)
        case .metadata: (0x505e6e, 0xb1bdcb, 0x303e4d, 0xdce5ef)
        case .hover: (0xe7ecf3, 0x303946, 0xe1e6ed, 0x394654)
        case .selected: (0x365a76, 0x37536d, 0x26465d, 0x1d4260)
        case .inactiveSelection: (0xdce5ef, 0x2d3b4b, 0xd0deec, 0x2c4257)
        case .selectedInk: (0xffffff, 0xffffff, 0xffffff, 0xffffff)
        case .inactiveSelectionInk: (0x27323f, 0xdee5ef, 0x16212b, 0xffffff)
        case .focus: (0x235e91, 0x9ccfff, 0x123f68, 0xc6e5ff)
        case .separator: (0xd2dae2, 0x414a56, 0x9daab8, 0x778698)
        case .tile: (0xe4e9ef, 0x343f4b, 0xd6dee7, 0x3a4655)
        case .field: (0xffffff, 0x15181c, 0xffffff, 0x101214)
        case .presence: (0x21784f, 0x71dfa6, 0x0c5c38, 0xa9f7ca)
        case .selectedPresence: (0xacffd7, 0xacffd7, 0xc5ffdf, 0xc5ffdf)
        case .failure: (0xa52c35, 0xf5adb0, 0x851721, 0xffc4c6)
        }
    }
}
