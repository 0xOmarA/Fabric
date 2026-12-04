internal import AppKit
package import FabricComponents
package import SwiftUI

/// Supplies the app's dialog typography, palette and existing close control to the shared sheet shell.
package struct FormSheet<Content: View, Footer: View>: View {
    /// The visible and accessible title.
    private let title: String
    /// The measured sheet width.
    private let size: SheetShellSize
    /// The leading footer utility or progress.
    private let leading: AnyView?
    /// Whether the current step permits the user to close.
    private let allowsClose: Bool
    /// Fit of the section between the header and footer.
    private let bodyFit: SheetBodyFit
    /// Whether the host may give the dialog less than its preferred width.
    private let fitsWidth: Bool
    /// Cancels or dismisses the current state.
    private let close: () -> Void
    /// The name and help of the dialog's close control.
    private let closeLabel: String
    /// Commands for the current sheet controls.
    private let shortcuts: [SheetShortcutAction]
    /// The sheet content for the current state.
    private let content: Content
    /// The actions in reading order.
    private let footer: Footer
    /// The appearance override used by Settings and its offscreen renders.
    @Environment(\.fabricContrast) private var contrast
    /// Light or dark, for the width of the sheet's rim.
    @Environment(\.colorScheme) private var scheme

    /// Supplies the content and allowed actions to a fitted sheet.
    package init(
        _ title: String, size: SheetShellSize = .standard, leading: AnyView? = nil, closeLabel: String = "Close",
        allowsClose: Bool = true, bodyFit: SheetBodyFit = .fitted, fitsWidth: Bool = false, close: @escaping () -> Void,
        shortcuts: [SheetShortcutAction] = [], @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.size = size
        self.leading = leading
        self.closeLabel = closeLabel
        self.allowsClose = allowsClose
        self.bodyFit = bodyFit
        self.fitsWidth = fitsWidth
        self.close = close
        self.shortcuts = shortcuts
        self.content = content()
        self.footer = footer()
    }

    /// The close symbol at the measured dialog size.
    private static var closeSymbol: SymbolUse { SymbolUse(.xmark, 15, .medium) }

    /// The shared shell hosted with the application's native controls.
    package var body: some View {
        SheetShell(title, size: size, surface: colour(.cardBackground), leading: leading, bodyFit: bodyFit, fitsWidth: fitsWidth) {
            PrefsText(title, role: .sheetTitle, colour: .fixed(.bodyText))
        } close: {
            FormTitleCloseButton(closeLabel, glyph: FabricSymbol.image(Self.closeSymbol) ?? NSImage(),
                                 ink: colour(.quietIconGlyph), style: PrefsPlainButtonStyle(), close: close)
            .firstClick(size == .verification ? .others : .onlyHere)
            .keyboardShortcut(size == .verification ? .cancelAction : nil)
            .disabled(!allowsClose)
            // A step that cannot be left draws no close control: a live-looking × that does nothing is never shown. It
            // keeps its place, so the title does not move when the step ends (C-168).
            .opacity(allowsClose ? 1 : 0)
            .accessibilityHidden(!allowsClose)
        } content: {
            content
        } footer: {
            footer
        }
        .sheetEdge(colour(.cardRim), width: scheme == .dark ? 1 : 0.5)
        .interactiveDismissDisabled(!allowsClose)
        .background {
            if !shortcuts.isEmpty { FormSheetShortcutHost(actions: shortcuts).frame(width: 0, height: 0) }
        }
    }

    /// Resolves the dialog's existing colour roles at its display contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
