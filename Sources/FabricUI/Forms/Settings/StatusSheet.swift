package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricSync
package import SwiftUI

/// Slack's Set a status dialog (⇧⌘Y, the profile menu's Update your status, a profile's Set a status): a 520 pt sheet
/// titled "Set a status" with its close ×, one field led by the emoji glyph that has the keyboard as the sheet opens, and
/// Cancel and Save, the default button, enabled once the text differs from the status set. Return saves, Escape cancels,
/// and saving an empty field clears the status. While Show when I'm online is off the field is disabled with Settings'
/// help line, and a status the server did not take keeps the sheet open with Settings' failure line.
struct StatusSheet: View {
    /// The status set now.
    let current: String
    /// Whether Show when I'm online is on, without which nobody sees a status.
    let enabled: Bool
    /// Writes the typed status and answers whether the server took it.
    let save: (String) async -> Bool
    /// Cancel, the close × and Escape.
    let cancel: () -> Void
    /// The typed status.
    @State private var typed: String
    /// Whether the field has the keyboard, for its focus edge.
    @State private var focused = false
    /// Whether a save is on its way.
    @State private var saving = false
    /// Whether the last save failed.
    @State private var failed = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A sheet over `current`.
    init(current: String, enabled: Bool, save: @escaping (String) async -> Bool, cancel: @escaping () -> Void) {
        self.current = current
        self.enabled = enabled
        self.save = save
        self.cancel = cancel
        _typed = State(initialValue: current)
    }

    /// The sheet.
    var body: some View {
        let status = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = status.count > PresenceStatusText.maximumCharacters
        let changed = status != current
        // Keep the field and actions still when a paste crosses the length limit.
        let warning = tooLong ? AccountFormCopy.statusTooLong : failed ? AccountFormCopy.statusFailed : nil
        let leading = warning.map { AnyView(PrefsText($0, role: .prefsHelp, colour: .fixed(.metaText))) }
        FormSheet(L10n.statusSheetTitle(), size: .standard, leading: leading, fitsWidth: true, close: cancel) {
            HStack(spacing: StatusSheetMetrics.glyphGap) {
                Image(nsImage: SlackComposerGlyph.emoji.image(side: StatusSheetMetrics.glyph))
                    .renderingMode(.template)
                    .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast)))
                    .accessibilityHidden(true)
                PrefsTextField(
                    label: L10n.statusSheetTitle(), placeholder: L10n.statusSheetPlaceholder(), text: $typed, focused: $focused,
                    takesFocus: enabled, large: true, submit: commit, exit: cancel)
            }
            .prefsField(focused: focused, large: true)
            .disabled(!enabled || saving)
            if !enabled {
                PrefsText(AccountFormCopy.statusNeedsOnline, role: .prefsHelp, colour: .fixed(.metaText))
            }
        } footer: {
            Button(L10n.statusSheetCancel(), action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.statusSheetCancel())
            Button(L10n.statusSheetSave(), action: commit).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.statusSheetSave()).disabled(!enabled || !changed || saving || tooLong)
        }
    }

    /// Saves the trimmed text; the window closes the sheet once the server took it.
    private func commit() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Return can arrive before SwiftUI redraws the Save button after typing or pasting.
        guard enabled, !saving, text != current, text.count <= PresenceStatusText.maximumCharacters else { return }
        saving = true
        failed = false
        Task { @MainActor in
            let took = await save(text)
            saving = false
            failed = !took
        }
    }
}

/// The emoji glyph leading the status field.
nonisolated enum StatusSheetMetrics {
    /// The glyph's side.
    static let glyph: CGFloat = 20
    /// Space between the glyph and the text.
    static let glyphGap: CGFloat = 10
}

/// The Set a status sheet for the window's form host.
@MainActor
extension FormHosting {
    /// Set a status over `current`, whose Save hands `save` the trimmed text and whose Cancel, close × and Escape run
    /// `cancel`.
    package static func setStatus(
        current: String, enabled: Bool, save: @escaping (String) async -> Bool, cancel: @escaping () -> Void
    ) -> NSViewController {
        FormSheetHostingController(
            rootView: StatusSheet(current: current, enabled: enabled, save: save, cancel: cancel),
            title: L10n.statusSheetTitle(), fittingWidth: SheetShellSize.standard.width)
    }
}
