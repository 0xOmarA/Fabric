internal import FabricCore
internal import Foundation
internal import SwiftUI

/// The sheets of the security pane that collect input before an action starts.
enum SecurityInputSheet: Identifiable, Equatable {
    /// Choose how a new recovery key is made.
    case setUpRecovery
    /// Choose how the replacement recovery key is made.
    case changeRecoveryKey
    /// Type the recovery key or passphrase.
    case enterRecovery
    /// Type the recovery key or passphrase that the key storage verdict's repair needs (and, for secrets stored under an
    /// older key, that key), then run the repair the offer names.
    case repair(SecurityRepairOffer)
    /// Choose a file and a passphrase to write the room keys to.
    case exportKeys
    /// Choose a file and the passphrase to read the room keys from.
    case importKeys
    /// Type the recovery key or passphrase the new backup key is stored under before the backup is reset, or go on
    /// without it.
    case resetBackup

    /// One sheet per case.
    var id: String {
        switch self {
        case .setUpRecovery: "setUpRecovery"
        case .changeRecoveryKey: "changeRecoveryKey"
        case .enterRecovery: "enterRecovery"
        case .repair: "repair"
        case .exportKeys: "exportKeys"
        case .importKeys: "importKeys"
        case .resetBackup: "resetBackup"
        }
    }
}

/// The input sheet of one security action: it collects what the action needs, starts it through the model and
/// closes, so the typed progress and result appear in the pane's status strip, never in the sheet.
///
/// ```swift
/// SecurityInputSheetView(sheet: .enterRecovery, actions: actions, chooser: chooser) { dismiss() }
/// ```
struct SecurityInputSheetView: View {
    /// Which sheet this is.
    let sheet: SecurityInputSheet
    /// The model that runs the action.
    let actions: SecurityActionModel
    /// Picks files.
    let chooser: any FileChoosing
    /// Closes the sheet.
    let close: () -> Void
    /// The secret typed or the recovery key pasted.
    @State private var secret = ""
    /// The older recovery key or passphrase, for a repair that may need it.
    @State private var older = ""
    /// Whether a random key is wanted instead of a passphrase.
    @State private var randomKey = true
    /// The file chosen for a key export or import.
    @State private var file: URL?
    /// The window the sheet is in, which the file's panel is a sheet on.
    @State private var host = HostWindow()

    /// The fields of the sheet.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch sheet {
            case .setUpRecovery, .changeRecoveryKey: recoveryChoice
            case .enterRecovery: recoveryEntry
            case .resetBackup: resetEntry
            case .repair(let offer): repairEntry(offer)
            case .exportKeys, .importKeys: transfer
            }
            HStack {
                Button {
                    close()
                } label: {
                    Text(SecurityCopy.decline)
                }
                Spacer()
                if sheet == .resetBackup {
                    Button {
                        start(withoutKey: true)
                    } label: {
                        Text(SecurityCopy.resetWithoutKey)
                    }
                    .disabled(actions.isBusy)
                }
                Button {
                    start()
                } label: {
                    Text(SecurityCopy.confirm)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canStart)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    /// Random key or passphrase.
    private var recoveryChoice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(selection: $randomKey) {
                Text(SecurityCopy.randomKeyChoice).tag(true)
                Text(SecurityCopy.passphraseChoice).tag(false)
            } label: {
                Text(SecurityCopy.setUpRecovery)
            }
            .pickerStyle(.radioGroup)
            if !randomKey {
                SecureField(SecurityCopy.passphraseField, text: $secret)
                    .accessibilityLabel(SecurityCopy.passphraseField)
            }
        }
    }

    /// The recovery key or passphrase field.
    private var recoveryEntry: some View {
        SecureField(SecurityCopy.recoveryKeyField, text: $secret)
            .accessibilityLabel(SecurityCopy.recoveryKeyField)
    }

    /// The recovery key or passphrase the new backup key is stored under, with what going on without it means.
    private var resetEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            recoveryEntry
            PrefsText(SecurityCopy.resetBackupKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// The current recovery key or passphrase, and the older one when the repair moves keys stored under it.
    @ViewBuilder private func repairEntry(_ offer: SecurityRepairOffer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            recoveryEntry
            if case .reencryptUnderDefault = offer {
                SecureField(SecurityCopy.olderRecoveryKeyField, text: $older)
                    .accessibilityLabel(SecurityCopy.olderRecoveryKeyField)
                PrefsText(SecurityCopy.olderRecoveryKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
        }
    }

    /// The file and passphrase of a key transfer.
    private var transfer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                pickFile()
            } label: {
                Text(file?.lastPathComponent ?? SecurityPaneCopy.chooseFile)
            }
            .background(HostWindowReader(host: host))
            SecureField(SecurityCopy.passphraseField, text: $secret)
                .accessibilityLabel(SecurityCopy.passphraseField)
        }
    }

    /// Whether the sheet has what its action needs and the model takes an action now (`begin` ignores one while another
    /// runs or waits for its confirmation, which would drop what the user typed).
    private var canStart: Bool {
        !actions.isBusy && Self.action(of: sheet, secret: secret, older: older, randomKey: randomKey, file: file) != nil
    }

    /// Asks for the file the sheet's action uses with a panel that is a sheet on the sheet's window; a cancelled panel
    /// clears the file.
    private func pickFile() {
        let take: @MainActor (URL?) -> Void = { chosen in
            file = chosen
        }
        switch sheet {
        case .exportKeys: chooser.chooseExportDestination(suggestedName: SecurityPaneCopy.exportFileName, on: host.window, chosen: take)
        case .importKeys: chooser.chooseImportSource(on: host.window, chosen: take)
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .repair, .resetBackup: return
        }
    }

    /// Starts the sheet's action and closes the sheet; `withoutKey` resets the backup without the recovery key.
    private func start(withoutKey: Bool = false) {
        let chosen: SecurityAction? = withoutKey ? .resetBackup(nil) : Self.action(of: sheet, secret: secret, older: older, randomKey: randomKey, file: file)
        if let action = chosen {
            actions.begin(action)
        }
        close()
    }

    /// The action `sheet` starts with what the user typed and chose, or nil while it lacks what the action needs. A repair
    /// runs the action its offer names for the entry (`SecurityRepairOffer.actions`), so the verdict's own repair runs,
    /// never a stand-in: the held secrets written under the default key, or the older key's secrets re-encrypted under it.
    static func action(of sheet: SecurityInputSheet, secret: String, older: String, randomKey: Bool, file: URL?) -> SecurityAction? {
        let choice: RecoverySecretChoice? = randomKey ? .randomKey : secret.isEmpty ? nil : .passphrase(Passphrase(secret))
        let entry = secret.isEmpty ? nil : Self.entry(secret)
        switch sheet {
        case .setUpRecovery: return choice.map { .setUpRecovery($0) }
        case .changeRecoveryKey: return choice.map { .changeRecoveryKey($0) }
        case .enterRecovery: return entry.map { .enterRecovery($0) }
        case .resetBackup: return entry.map { .resetBackup($0) }
        case .repair(let offer):
            guard let entry else {
                return nil
            }
            return offer.actions(recovery: entry, otherKey: older.isEmpty ? nil : Self.entry(older), choice: nil).first
        case .exportKeys:
            guard let file, !secret.isEmpty else {
                return nil
            }
            return .exportKeys(destination: file, passphrase: Passphrase(secret))
        case .importKeys:
            guard let file, !secret.isEmpty else {
                return nil
            }
            return .importKeys(source: file, passphrase: Passphrase(secret))
        }
    }

    /// A recovery key when the text looks like one (groups of letters and digits), otherwise a passphrase.
    private static func entry(_ text: String) -> RecoveryEntry {
        let compact = text.filter { !$0.isWhitespace }
        let looksLikeKey = compact.count >= 48 && compact.allSatisfy { $0.isLetter || $0.isNumber }
        return looksLikeKey ? .recoveryKey(RecoveryKeyText(text)) : .passphrase(Passphrase(text))
    }
}
