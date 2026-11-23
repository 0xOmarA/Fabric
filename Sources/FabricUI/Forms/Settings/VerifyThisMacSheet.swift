internal import AppKit
internal import FabricComponents
internal import SwiftUI

/// The ways on Verify This Mac… offers (DESIGN 3.14.11): another of the account's devices that can verify this one, and
/// the recovery key while secret storage exists.
package struct VerifyThisMacChoices: Sendable, Hashable {
    /// Whether another own device can verify this Mac (`VerificationOptions`).
    package let anotherDevice: Bool
    /// Whether the account's secret storage exists, so the recovery key can verify this Mac.
    package let recoveryKey: Bool

    /// The choices of a Mac `anotherDevice` and `recoveryKey` can verify.
    package init(anotherDevice: Bool, recoveryKey: Bool) {
        self.anotherDevice = anotherDevice
        self.recoveryKey = recoveryKey
    }
}

/// What the person chose in Verify This Mac.
package enum VerifyThisMacChoice: Sendable, Hashable {
    /// Use Another Device: requests verification from the account's own devices.
    case anotherDevice
    /// Use Recovery Key: opens Enter Recovery Key.
    case recoveryKey
    /// Reset Identity…: the destructive consent.
    case resetIdentity
}

/// The words of Verify This Mac in Settings.
nonisolated package enum VerifyThisMacCopy {
    /// The sheet's title.
    package static let title = "Verify This Mac"
    /// The sentence under the title.
    package static let sentence = "Confirm it's you so this Mac can read your encrypted messages."
    /// Use Another Device's line.
    package static let anotherDeviceDetail = "Compare emoji with a device where you're already signed in."
    /// Use Recovery Key's line.
    package static let recoveryKeyDetail = "Enter the recovery key or passphrase you saved."
}

/// Verify This Mac (DESIGN 3.14.11) from Settings › Privacy & Security: the sentence, a card of the ways on (Use Another
/// Device, Use Recovery Key, each only where it can work), the quiet Reset Identity… link, and Cancel. Nothing reaches the
/// account's other devices until the person chooses Use Another Device (C-231).
struct VerifyThisMacSheet: View {
    /// The ways on offered.
    let choices: VerifyThisMacChoices
    /// Closes the sheet with nothing chosen.
    let close: () -> Void
    /// Runs the person's choice.
    let choose: (VerifyThisMacChoice) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The sheet.
    var body: some View {
        FormSheet(VerifyThisMacCopy.title, size: .standard, close: close) {
            VStack(alignment: .leading, spacing: MethodChoiceRowMetrics.gap) {
                PrefsText(VerifyThisMacCopy.sentence, role: .prefsHelp, colour: .fixed(.metaText))
                DeviceListFrame(fill: colour(.cardBackground), border: colour(.hairline)) {
                    if choices.anotherDevice {
                        VerifyMethodRow(symbol: .laptopcomputer, title: SetupCopy.useAnotherDevice, detail: VerifyThisMacCopy.anotherDeviceDetail) {
                            choose(.anotherDevice)
                        }
                    }
                    if choices.anotherDevice && choices.recoveryKey {
                        DeviceListFrame<EmptyView>.separator(colour(.hairline))
                    }
                    if choices.recoveryKey {
                        VerifyMethodRow(symbol: .keyFill, title: SetupCopy.useRecoveryKey, detail: VerifyThisMacCopy.recoveryKeyDetail) {
                            choose(.recoveryKey)
                        }
                    }
                }
                PrefsQuietLink(SecurityCopy.resetIdentity) { choose(.resetIdentity) }
            }
        } footer: {
            Button(AccountFormCopy.cancel, action: close).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(AccountFormCopy.cancel)
        }
    }

    /// `role` in the sheet's contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// One way on in Verify This Mac (3.14.9's choice row): its symbol, its title and the line under it, in a 60 pt row that
/// a click, or VoiceOver's press, chooses.
private struct VerifyMethodRow: View {
    /// The symbol.
    let symbol: SymbolName
    /// The title.
    let title: String
    /// The line under the title.
    let detail: String
    /// Chooses the way.
    let choose: () -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The row.
    var body: some View {
        HStack(spacing: MethodChoiceRowMetrics.gap) {
            glyph(symbol, size: MethodChoiceRowMetrics.symbolSize, role: .bodyText).frame(width: MethodChoiceRowMetrics.symbolColumn)
            VStack(alignment: .leading, spacing: MethodChoiceRowMetrics.lineGap) {
                PrefsText(title, role: .prefsBody, colour: .fixed(.bodyText))
                PrefsText(detail, role: .prefsHelp, colour: .fixed(.metaText))
            }
            Spacer(minLength: 0)
            glyph(.chevronRight, size: MethodChoiceRowMetrics.chevronSize, role: .metaText)
        }
        .padding(.horizontal, SettingsListCardMetrics.rowInset)
        .frame(maxWidth: .infinity, minHeight: MethodChoiceRowMetrics.height, alignment: .leading)
        .prefsCardRow(chosen: false)
        .onTapGesture(perform: choose)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, choose)
    }

    /// `name` at `size` in `role`.
    private func glyph(_ name: SymbolName, size: CGFloat, role: ColourRole) -> some View {
        Image(nsImage: FabricSymbol.image(SymbolUse(name, size)) ?? NSImage())
            .renderingMode(.template)
            .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast)))
            .accessibilityHidden(true)
    }
}
