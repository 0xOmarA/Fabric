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
    /// Cancels or dismisses the current state.
    private let close: () -> Void
    /// The name and help of the dialog's close control.
    private let closeLabel: String
    /// The sheet content for the current state.
    private let content: Content
    /// The actions in reading order.
    private let footer: Footer
    /// The appearance override used by Settings and its offscreen renders.
    @Environment(\.fabricContrast) private var contrast

    /// Supplies the content and allowed actions to a fitted sheet.
    package init(
        _ title: String, size: SheetShellSize = .standard, leading: AnyView? = nil, closeLabel: String = "Close",
        allowsClose: Bool = true, bodyFit: SheetBodyFit = .fitted, close: @escaping () -> Void,
        @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.size = size
        self.leading = leading
        self.closeLabel = closeLabel
        self.allowsClose = allowsClose
        self.bodyFit = bodyFit
        self.close = close
        self.content = content()
        self.footer = footer()
    }

    /// The close symbol at the measured dialog size.
    private static var closeSymbol: SymbolUse { SymbolUse(.xmark, 15, .medium) }

    /// The shared shell hosted with the application's native controls.
    package var body: some View {
        SheetShell(title, size: size, surface: colour(.cardBackground), leading: leading, bodyFit: bodyFit) {
            PrefsText(title, role: .sheetTitle, colour: .fixed(.bodyText))
        } close: {
            Button(action: close) {
                Image(nsImage: FabricSymbol.image(Self.closeSymbol) ?? NSImage()).renderingMode(.template)
                    .foregroundStyle(colour(.metaText))
                    .frame(width: SheetShellMetrics.closeTarget, height: SheetShellMetrics.closeTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PrefsPlainButtonStyle())
            .accessibilityLabel(closeLabel)
            .help(closeLabel)
            .firstClick(size == .verification ? .others : .onlyHere)
            .keyboardShortcut(size == .verification ? .cancelAction : nil)
            .disabled(!allowsClose)
        } content: {
            content
        } footer: {
            footer
        }
        .interactiveDismissDisabled(!allowsClose)
    }

    /// Resolves the dialog's existing colour roles at its display contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
