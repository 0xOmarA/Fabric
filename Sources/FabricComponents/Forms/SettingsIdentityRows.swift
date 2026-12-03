package import SwiftUI

/// An inline Settings identity keeps the portrait beside the name and canonical address.
package struct SettingsInlineIdentity<Portrait: View, Name: View, ID: View>: View {
    /// The decorative person picture.
    private let portrait: Portrait
    /// The display name, or the account ID when there is no name.
    private let name: Name
    /// The optional secondary account ID.
    private let id: ID

    /// Places the same identity fields used elsewhere in Settings.
    package init(@ViewBuilder portrait: () -> Portrait, @ViewBuilder name: () -> Name, @ViewBuilder id: () -> ID) {
        self.portrait = portrait()
        self.name = name()
        self.id = id()
    }

    /// Separation between the identity's adjacent parts.
    private static var gap: CGFloat { 10 }

    /// VoiceOver reads the visible identity once.
    package var body: some View {
        HStack(alignment: .top, spacing: Self.gap) {
            portrait.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ProfileIdentityLines.compactLabelGap) {
                name
                id.textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A formatted line in the Settings example message.
package struct MessageExampleText {
    /// The supplied copy for this row.
    let string: String
    /// The live placement's font at the chosen transcript scale.
    let font: Font
    /// The placement's resolved ink.
    let ink: Color

    /// Supplies the text and its resolved roles.
    package init(_ string: String, font: Font, ink: Color) {
        self.string = string
        self.font = font
        self.ink = ink
    }

    /// The text retains its natural height when the form narrows.
    var view: some View {
        Text(string).font(font).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
    }
}

/// The C40 message shown as a preview of the selected text size.
package struct MessageExampleRow<Portrait: View>: View {
    /// The sample person's picture, using the transcript's avatar size.
    private let portrait: Portrait
    /// The author above the message.
    private let sender: MessageExampleText
    /// The time beside the name.
    private let time: MessageExampleText
    /// The sample one-line or wrapped message.
    private let message: MessageExampleText
    /// The timeline's spacing from avatar to text.
    private let avatarGap: CGFloat

    /// Uses the same C40 roles as a displayed message.
    package init(
        sender: MessageExampleText, time: MessageExampleText, message: MessageExampleText, avatarGap: CGFloat, @ViewBuilder portrait: () -> Portrait
    ) {
        self.sender = sender
        self.time = time
        self.message = message
        self.avatarGap = avatarGap
        self.portrait = portrait()
    }

    /// The small gap after the header.
    private static var bodyGap: CGFloat { 2 }
    /// The time sits on the sender's baseline.
    private static var timeGap: CGFloat { 6 }

    /// Gives the time its full width before the sender truncates.
    package var body: some View {
        HStack(alignment: .top, spacing: avatarGap) {
            portrait.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Self.bodyGap) {
                HStack(alignment: .firstTextBaseline, spacing: Self.timeGap) {
                    sender.view.lineLimit(1)
                    time.view.lineLimit(1).fixedSize()
                }
                message.view
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
