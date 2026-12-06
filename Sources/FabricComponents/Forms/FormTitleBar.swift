package import AppKit
package import SwiftUI

/// The shipped title placements for C67 dialogs and the 3.24 Settings window.
nonisolated package enum FormTitleBarStyle: Equatable, Sendable {
    /// The title inside a padded, content-fitted sheet.
    case sheet
    /// The fixed-height title across the Settings window.
    case settings

    /// The shared square close target: the icon button's header side.
    package static let closeTarget = IconButtonShape.header.side
    /// The sheet close target inset from the outside edge.
    package static let sheetCloseInset: CGFloat = 22
    /// The Settings title's leading inset.
    package static let settingsTitleInset: CGFloat = 28
    /// The Settings close target's side: Slack's modal close button.
    package static let settingsCloseTarget: CGFloat = 36
    /// The Settings close target's centre from its trailing edge.
    package static let settingsCloseCentre: CGFloat = 38
    /// The Settings header height before its separator.
    package static let settingsHeight: CGFloat = 76
    /// Minimum space between the heading and the close control.
    fileprivate static let titleGap: CGFloat = 12
}

/// A window's visible heading and trailing close control. The caller supplies the working action and appearance.
package struct FormTitleBar<Heading: View, Close: View>: View {
    /// The placement and size of the title row.
    private let style: FormTitleBarStyle
    /// The styled window heading.
    private let heading: Heading
    /// The existing close control.
    private let close: Close
    /// The Settings window gives its title row an opaque background.
    private let surface: Color?
    /// Separates the fixed title from the panes beneath it.
    private let separator: Color?

    /// Arranges the title and the supplied close action within the named placement.
    package init(style: FormTitleBarStyle, surface: Color? = nil, separator: Color? = nil,
                 @ViewBuilder heading: () -> Heading, @ViewBuilder close: () -> Close) {
        self.style = style
        self.heading = heading()
        self.close = close()
        self.surface = surface
        self.separator = separator
    }

    /// The label and the close target keep their measured position as the content changes.
    @ViewBuilder package var body: some View {
        if let surface {
            VStack(spacing: 0) {
                titleRow
                if let separator {
                    Rectangle().fill(separator).frame(height: SettingsWindowMetrics.hairline)
                }
            }
            .background(surface)
            .ignoresSafeArea()
        } else {
            titleRow
        }
    }

    /// Places the name and the same-sized close action within the sheet or window title.
    private var titleRow: some View {
        HStack(spacing: FormTitleBarStyle.titleGap) {
            heading.accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            close.padding(.trailing, style == .sheet ? FormTitleBarStyle.sheetCloseInset - SheetShellMetrics.padding : 0)
        }
        .padding(.leading, style == .settings ? FormTitleBarStyle.settingsTitleInset : 0)
        .padding(.trailing, style == .settings ? FormTitleBarStyle.settingsCloseCentre - FormTitleBarStyle.settingsCloseTarget / 2 : 0)
        .frame(height: style == .settings ? FormTitleBarStyle.settingsHeight : nil)
    }
}

/// A form title's close action keeps the full square target around its visible symbol.
package struct FormTitleCloseButton<Style: ButtonStyle>: View {
    /// The localised accessible name and help.
    private let label: String
    /// The title placement's own symbol size and weight.
    private let glyph: NSImage
    /// The title's close symbol ink; nil leaves the ink to the button style.
    private let ink: Color?
    /// The caller's shared button style.
    private let style: Style
    /// Dismisses this sheet or window.
    private let close: () -> Void
    /// The square target's side.
    private let side: CGFloat

    /// Uses the existing close glyph, button states and dismissal policy of the window.
    package init(_ label: String, glyph: NSImage, ink: Color?, style: Style, side: CGFloat = FormTitleBarStyle.closeTarget, close: @escaping () -> Void) {
        self.side = side
        self.label = label
        self.glyph = glyph
        self.ink = ink
        self.style = style
        self.close = close
    }

    /// The glyph sits inside the native button with a full 28 pt hit target.
    package var body: some View {
        Button(action: close) {
            Group {
                if let ink {
                    Image(nsImage: glyph).renderingMode(.template).foregroundStyle(ink)
                } else {
                    Image(nsImage: glyph).renderingMode(.template)
                }
            }
                .frame(width: side, height: side)
                .contentShape(Rectangle())
        }
        .buttonStyle(style)
        .accessibilityLabel(label)
        .help(label)
    }
}
