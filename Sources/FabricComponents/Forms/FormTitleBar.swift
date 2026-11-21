package import SwiftUI

/// The shipped title placements for C67 dialogs and the 3.24 Settings window.
nonisolated package enum FormTitleBarStyle: Equatable, Sendable {
    /// The title inside a padded, content-fitted sheet.
    case sheet
    /// The fixed-height title across the Settings window.
    case settings

    /// The shared square close target.
    package static let closeTarget: CGFloat = 28
    /// The sheet close target inset from the outside edge.
    package static let sheetCloseInset: CGFloat = 22
    /// The Settings title's leading inset.
    package static let settingsTitleInset: CGFloat = 28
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

    /// Arranges the title and the supplied close action within the named placement.
    package init(style: FormTitleBarStyle, @ViewBuilder heading: () -> Heading, @ViewBuilder close: () -> Close) {
        self.style = style
        self.heading = heading()
        self.close = close()
    }

    /// The label and the close target keep their measured position as the content changes.
    package var body: some View {
        HStack(spacing: FormTitleBarStyle.titleGap) {
            heading.accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            close.padding(.trailing, style == .sheet ? FormTitleBarStyle.sheetCloseInset - SheetShellMetrics.padding : 0)
        }
        .padding(.leading, style == .settings ? FormTitleBarStyle.settingsTitleInset : 0)
        .padding(.trailing, style == .settings ? FormTitleBarStyle.settingsCloseCentre - FormTitleBarStyle.closeTarget / 2 : 0)
        .frame(height: style == .settings ? FormTitleBarStyle.settingsHeight : nil)
    }
}
