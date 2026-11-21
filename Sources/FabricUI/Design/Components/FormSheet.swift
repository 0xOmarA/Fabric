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
    /// Cancels or dismisses the current state.
    private let close: () -> Void
    /// Commands for the current sheet controls.
    private let shortcuts: [SheetShortcutAction]
    /// The sheet content for the current state.
    private let content: Content
    /// The actions in reading order.
    private let footer: Footer
    /// The appearance override used by Settings and its offscreen renders.
    @Environment(\.fabricContrast) private var contrast

    /// Supplies the content and allowed actions to a fitted sheet.
    package init(
        _ title: String, size: SheetShellSize = .standard, leading: AnyView? = nil, close: @escaping () -> Void,
        shortcuts: [SheetShortcutAction] = [], @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.size = size
        self.leading = leading
        self.close = close
        self.shortcuts = shortcuts
        self.content = content()
        self.footer = footer()
    }

    /// The name and help of the dialog's close control.
    private static var closeLabel: String { "Close" }

    /// The close symbol at the measured dialog size.
    private static var closeSymbol: SymbolUse { SymbolUse(.xmark, 15, .medium) }

    /// The shared shell hosted with the application's native controls.
    package var body: some View {
        SheetShell(title, size: size, surface: colour(.cardBackground), leading: leading) {
            PrefsText(title, role: .sheetTitle, colour: .fixed(.bodyText))
        } close: {
            Button(action: close) {
                Image(nsImage: FabricSymbol.image(Self.closeSymbol) ?? NSImage()).renderingMode(.template)
                    .foregroundStyle(colour(.metaText))
                    .frame(width: SheetShellMetrics.closeTarget, height: SheetShellMetrics.closeTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PrefsPlainButtonStyle())
            .accessibilityLabel(Self.closeLabel)
            .help(Self.closeLabel)
        } content: {
            content
        } footer: {
            footer
        }
        .background {
            if !shortcuts.isEmpty { FormSheetShortcutHost(actions: shortcuts).frame(width: 0, height: 0) }
        }
    }

    /// Resolves the dialog's existing colour roles at its display contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
