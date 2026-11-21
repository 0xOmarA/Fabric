package import AppKit
internal import FabricStrings

/// Shortcut commands dispatched by the focused composer.
nonisolated package enum ComposerShortcuts {
    /// All composer format commands, including their menu actions.
    package static let commands = ComposerFormat.allCases.map(command)

    /// The command for a format control.
    package static func command(for format: ComposerFormat) -> ShortcutCommand {
        switch format {
        case .bold:
            formatCommand("bold", .menuBold, .toggleComposerBold, MenuKeyEquivalent("b", [.command]), slackRow: 66)
        case .italic:
            formatCommand("italic", .menuItalic, .toggleComposerItalic, MenuKeyEquivalent("i", [.command]), slackRow: 67)
        case .underline:
            formatCommand("underline", .menuUnderline, .toggleComposerUnderline, MenuKeyEquivalent("u", [.command]), slackRow: 68)
        case .strikethrough:
            formatCommand("strikethrough", .menuStrikethrough, .toggleComposerStrikethrough, MenuKeyEquivalent("x", [.command, .shift]), slackRow: 69)
        case .link:
            formatCommand("link", .menuAddLink, .insertComposerLink, MenuKeyEquivalent("u", [.command, .shift]), slackRow: 70)
        case .inlineCode:
            formatCommand("inlineCode", .menuInlineCode, .toggleComposerInlineCode, MenuKeyEquivalent("c", [.command, .shift]), slackRow: 72)
        case .quote:
            formatCommand("quote", .menuQuote, .toggleComposerQuote, MenuKeyEquivalent("9", [.command, .shift]), slackRow: 71)
        case .bulletedList:
            formatCommand("bulletedList", .menuBulletedList, .toggleComposerBulletedList, MenuKeyEquivalent("8", [.command, .shift]), slackRow: 74)
        case .numberedList:
            formatCommand("numberedList", .menuNumberedList, .toggleComposerNumberedList, MenuKeyEquivalent("7", [.command, .shift]), slackRow: 75)
        case .codeBlock:
            formatCommand("codeBlock", .menuCodeBlock, .toggleComposerCodeBlock, MenuKeyEquivalent("c", [.command, .option, .shift]), slackRow: 73)
        }
    }

    /// A formatting action sent to the composer in the responder chain.
    private static func formatCommand(
        _ id: String, _ title: L10nKey, _ action: FabricMenuAction, _ key: MenuKeyEquivalent, slackRow: Int
    ) -> ShortcutCommand {
        ShortcutCommand(
            "composer.\(id)", title: .key(title), keys: [key], scope: .composer, slackRows: [slackRow],
            action: .fabric(action, tag: 0), trace: .feature("Text, emote, notice messages"))
    }
}

/// The current formatting shortcuts used by the menu and composer.
extension ComposerFormat {
    /// The primary default, used by static audits of the shipped configuration.
    nonisolated package var keyEquivalent: MenuKeyEquivalent {
        ComposerShortcuts.command(for: self).defaultKeys.first ?? MenuKeyEquivalent("", [])
    }

    /// The focused composer's command matching the current assignment.
    @MainActor
    package init?(keyEvent: NSEvent) {
        guard let format = Self.allCases.first(where: { format in
            ShortcutBindings.shared.keys(for: ComposerShortcuts.command(for: format)).contains { $0.matches(keyEvent) }
        }) else { return nil }
        self = format
    }
}
