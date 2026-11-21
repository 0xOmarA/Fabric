package import AppKit
package import SwiftUI

/// The measured slots in the account's own-device verification request (DESIGN 3.14.8).
nonisolated package enum DeviceRequestMetrics {
    /// Standard health line height.
    package static let height = HealthLineMetrics.height
    /// Leading and trailing inset of the health line.
    package static let margin = HealthLineMetrics.trailing
    /// Width reserved for the device symbol.
    package static let glyphColumn = 2 * (HealthLineMetrics.glyphCentre - margin)
    /// The text's leading edge when the glyph fits.
    package static let textLeading = HealthLineMetrics.textLeading
    /// The device glyph's point size.
    package static let glyphSize = HealthLineMetrics.glyphSize
    /// Minimum clearance before the action.
    package static let actionGap: CGFloat = 6
    /// The health line's font size.
    package static let textSize: CGFloat = 12.5
    /// Ideal width for a truncated, quoted name.
    static let shortName: CGFloat = 44
}

/// Keeps the action fully visible as an own-device request changes from its named to its shorter forms.
package struct DeviceRequestLayout<Action: View>: View {
    /// The request's name, where the peer device supplied one.
    private let name: String?
    /// The visible full subject, including the fallback for an unnamed device.
    private let subject: String
    /// Words after the name, in decreasing width.
    private let endings: [String]
    /// Shorter messages that omit the device name.
    private let shortForms: [String]
    /// The complete spoken line.
    private let sentence: String
    /// The line's tooltip and action hint.
    private let help: String
    /// The device's decorative glyph.
    private let glyph: NSImage?
    /// The theme-resolved message font and ink.
    private let font: Font
    /// The ink of the explanatory copy.
    private let ink: Color
    /// A review or dismissal control supplied by the account.
    private let action: Action

    /// Supplies real copy and the allowed action, ordered by how much of the name can fit.
    package init(
        name: String?, subject: String, endings: [String], shortForms: [String], sentence: String, help: String,
        glyph: NSImage?, font: Font, ink: Color, @ViewBuilder action: () -> Action
    ) {
        self.name = name
        self.subject = subject
        self.endings = endings
        self.shortForms = shortForms
        self.sentence = sentence
        self.help = help
        self.glyph = glyph
        self.font = font
        self.ink = ink
        self.action = action()
    }

    /// Removes the name first, then the decorative glyph, before truncating the shortest message.
    package var body: some View {
        let shortest = shortForms.last ?? sentence
        ViewThatFits(in: .horizontal) {
            ForEach(endings, id: \.self) { ending in
                row(glyph: true) { text(subject + ending).fixedSize() }
            }
            if let name, let ending = endings.last {
                row(glyph: true) { named(name, ending: ending) }
            }
            ForEach(shortForms, id: \.self) { form in
                row(glyph: true) { text(form).fixedSize() }
            }
            row(glyph: false) { text(shortest).fixedSize() }
            row(glyph: false) { text(shortest).truncationMode(.tail) }
        }
        .frame(height: DeviceRequestMetrics.height)
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sentence)
    }

    /// A measured request line, optionally using its leading glyph column.
    private func row<Words: View>(glyph shown: Bool, @ViewBuilder words: () -> Words) -> some View {
        HStack(spacing: 0) {
            if shown {
                Group {
                    if let glyph { Image(nsImage: glyph) }
                    else { Color.clear }
                }
                .frame(width: DeviceRequestMetrics.glyphColumn)
                .accessibilityHidden(true)
            }
            words()
                .accessibilityHidden(true)
                .padding(.leading, shown ? DeviceRequestMetrics.textLeading - DeviceRequestMetrics.margin - DeviceRequestMetrics.glyphColumn : 0)
                .layoutPriority(1)
            Spacer(minLength: DeviceRequestMetrics.actionGap)
            action
        }
        .padding(.horizontal, DeviceRequestMetrics.margin)
    }

    /// The name may truncate inside its quotation marks while the ending stays whole.
    private func named(_ name: String, ending: String) -> some View {
        HStack(spacing: 0) {
            text("“").fixedSize()
            text(name).truncationMode(.middle).frame(minWidth: 0, idealWidth: DeviceRequestMetrics.shortName, alignment: .leading)
            text("”").fixedSize()
            text(ending).fixedSize()
        }
    }

    /// Draws one line using the health area's theme.
    private func text(_ string: String) -> some View {
        Text(string).font(font).foregroundStyle(ink).lineLimit(1)
    }
}
