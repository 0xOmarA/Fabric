internal import AppKit
internal import FabricComponents
package import FabricPresentation
package import SwiftUI

/// The health line for a verification request from another of the user's own devices (DESIGN.md 3.14.8), in [C36]'s
/// anatomy: 28 pt, the device's glyph at 13 pt hierarchical in `listMeta` centred in the row glyph column (x 16 to 34),
/// the sentence from x 42 in 12.5 pt `listText`, and one small push button whose trailing edge is 16 pt from the pane's
/// edge, its appearance the list pane's tone ([C32]'s rule), so it reads on light mode's dark aubergine too. Only the
/// device name truncates, in the middle and inside its quotes; "wants to verify." never does, and the tooltip and
/// VoiceOver hold the whole sentence. The line is never wider than its pane: when the name does not fit it goes, the
/// unsupported form takes its shorter sentences, then the glyph goes so the sentence starts at the glyph's 16 pt edge,
/// and only past that, below any width the pane allows, does the sentence's tail truncate; the button always stays
/// whole, 16 pt from the edge.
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
    package static let height = DeviceRequestMetrics.height
    /// The glyph column's leading edge.
    package static let glyphLeading = DeviceRequestMetrics.margin
    /// The glyph column's width (x 16 to 34).
    package static let glyphColumn = DeviceRequestMetrics.glyphColumn
    /// The text's leading edge.
    package static let textLeading = DeviceRequestMetrics.textLeading
    /// The button's trailing inset from the pane's edge.
    package static let buttonTrailing = DeviceRequestMetrics.margin
    /// The glyph's size.
    package static let glyphSize = DeviceRequestMetrics.glyphSize
    /// The least space between the sentence and the button.
    package static let buttonGap = DeviceRequestMetrics.actionGap
    /// The text's size ([C36]'s `healthLine`).
    package static let textSize = DeviceRequestMetrics.textSize

    /// The component fits the widest sentence the health area can display.
    package var body: some View {
        let ink = FabricColor.color(.theme(.listMeta), contrast: contrast)
        let glyph = SymbolUse(line.glyph.symbolName, Self.glyphSize, rendering: .hierarchical)
        DeviceRequestLayout(
            name: line.name, subject: line.quotedName, endings: line.namedRests, shortForms: line.namelessForms, sentence: line.sentence,
            help: line.help, glyph: FabricSymbol.image(glyph, hierarchicalColour: ink), font: Font(FabricFont.font(.healthLine)),
            ink: Color(nsColor: FabricColor.color(.theme(.listText), contrast: contrast))
        ) {
            button
        }
    }

    /// The line's one small button, in the list pane's tone.
    private var button: some View {
        Button(line.action.title) { perform(line.action) }.controlSize(.small).fixedSize().accessibilityLabel(line.action.title)
            .environment(\.colorScheme, buttonScheme)
            .accessibilityHint(line.help)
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
