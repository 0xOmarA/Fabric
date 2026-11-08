internal import AppKit
package import FabricPresentation
package import SwiftUI

/// The health line for a verification request from another of the user's own devices (DESIGN.md 3.14.8), in [C36]'s
/// anatomy: 28 pt, the device's glyph at 13 pt hierarchical in `listMeta` centred in the row glyph column (x 16 to 34),
/// the sentence from x 42 in 12.5 pt `listText`, and one small push button whose trailing edge is 16 pt from the pane's
/// edge, its appearance the list pane's tone ([C32]'s rule), so it reads on light mode's dark aubergine too. Only the
/// device name truncates, in the middle and inside its quotes; "wants to verify." never does, and the tooltip and
/// VoiceOver hold the whole sentence.
///
/// W14.13's health area places the line among the account's tier-2 lines; until its `HealthLine` view lands this view
/// draws the line itself in the same anatomy.
///
/// ```swift
/// OwnDeviceRequestLineView(line: OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .supported)) { action in … }
/// ```
package struct OwnDeviceRequestLineView: View {
    /// The line's words and action.
    let line: OwnDeviceRequestLine
    /// Carries the button out.
    let perform: (OwnDeviceRequestAction) -> Void
    /// The window's appearance, which decides the list pane's tone.
    @Environment(\.colorScheme) private var scheme
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A line for `line`.
    package init(line: OwnDeviceRequestLine, perform: @escaping (OwnDeviceRequestAction) -> Void) {
        self.line = line
        self.perform = perform
    }

    /// The line's height ([C36]).
    package static let height: CGFloat = 28
    /// The glyph column's leading edge.
    package static let glyphLeading: CGFloat = 16
    /// The glyph column's width (x 16 to 34).
    package static let glyphColumn: CGFloat = 18
    /// The text's leading edge.
    package static let textLeading: CGFloat = 42
    /// The button's trailing inset from the pane's edge.
    package static let buttonTrailing: CGFloat = 16
    /// The glyph's size.
    package static let glyphSize: CGFloat = 13
    /// The text's size ([C36]'s `healthLine`).
    package static let textSize: CGFloat = 12.5

    /// The line.
    package var body: some View {
        HStack(spacing: 0) {
            glyph.frame(width: Self.glyphColumn).padding(.leading, Self.glyphLeading)
            sentence.padding(.leading, Self.textLeading - Self.glyphLeading - Self.glyphColumn)
            Spacer(minLength: 6)
            Button(line.action.title) { perform(line.action) }.controlSize(.small).fixedSize()
                .environment(\.colorScheme, buttonScheme)
                .accessibilityHint(line.help)
                .padding(.trailing, Self.buttonTrailing)
        }
        .frame(height: Self.height)
        .help(line.help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.sentence)
    }

    /// The device glyph in `listMeta`.
    private var glyph: some View {
        let ink = FabricColor.color(.theme(.listMeta), contrast: contrast)
        let use = SymbolUse(DeviceListCard.symbolName(line.glyph), Self.glyphSize, rendering: .hierarchical)
        return Image(nsImage: FabricSymbol.image(use, hierarchicalColour: ink) ?? NSImage()).accessibilityHidden(true)
    }

    /// The sentence: the quoted name, which alone truncates, then the rest, which never does.
    private var sentence: some View {
        HStack(spacing: 0) {
            if let name = line.name {
                text("“")
                text(name).truncationMode(.middle)
                text("”")
            } else {
                text(line.quotedName).truncationMode(.middle)
            }
            text(line.rest).fixedSize().layoutPriority(1)
        }
        .accessibilityHidden(true)
    }

    /// `string` in the line's type and `listText`.
    private func text(_ string: String) -> some View {
        Text(string).font(Font(FabricFont.font(.healthLine))).foregroundStyle(Color(nsColor: FabricColor.color(.theme(.listText), contrast: contrast)))
            .lineLimit(1)
    }

    /// The button's colour scheme: the list pane's tone in this appearance ([C32]).
    private var buttonScheme: ColorScheme {
        let base: DesignAppearance = scheme == .dark ? .dark : .light
        let appearance = contrast == .increased ? base.highContrast : base
        switch PaneTone.listPane(in: appearance) {
        case .dark: return .dark
        case .light: return .light
        }
    }
}
