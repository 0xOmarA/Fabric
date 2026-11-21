internal import FabricCore
internal import FabricStrings
package import Foundation
package import SwiftUI
internal import AppKit

/// The sheets of the security pane that collect input before an action starts.
package enum SecurityInputSheet: Identifiable, Equatable {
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

    /// The sheet's title, in sentence case as Slack titles its dialogs.
    static func title(of sheet: SecurityInputSheet) -> String {
        switch sheet {
        case .setUpRecovery: SecurityPaneCopy.setUpRecoveryTitle
        case .changeRecoveryKey: SecurityPaneCopy.changeRecoveryKeyTitle
        case .enterRecovery, .repair: SecurityPaneCopy.enterRecoveryTitle
        case .exportKeys: SecurityPaneCopy.exportKeysTitle
        case .importKeys: SecurityPaneCopy.importKeysTitle
        case .resetBackup: SecurityPaneCopy.resetBackupTitle
        }
    }

    /// One sheet per case.
    package var id: String {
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
/// closes, so the typed progress and result appear in the pane's status strip, never in the sheet. Slack's dialog
/// (`FormSheet`, C67): a sentence-case title with the close ×, Slack's radios (`PrefsRadioGroup`), labelled fields in
/// Slack's input chrome (`PrefsSecureInput`), the file as a bordered button with its name, and Cancel and Continue
/// in Slack's buttons; never the system's radio group, secure field or push button.
///
/// ```swift
/// SecurityInputSheetView(sheet: .enterRecovery, actions: actions, chooser: chooser) { dismiss() }
/// ```
package struct SecurityInputSheetView: View {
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
    /// The passphrase typed again, where one is made (recovery with a passphrase, a key export): one typo would make the
    /// recovery or the file unopenable, so the action waits until both fields hold the same text.
    @State private var repeated = ""
    /// Whether a random key is wanted instead of a passphrase.
    @State private var randomKey = true
    /// The file chosen for a key export or import.
    @State private var file: URL?
    /// The window the sheet is in, which the file's panel is a sheet on.
    @State private var host = HostWindow()
    /// What the recovery key field last refused (an exported keys file, a paste far longer than a key), said under it.
    @State private var refused: RefusedEntry?

    /// The sheet `sheet`, starting its action through `actions`, choosing files with `chooser`, closed by `close`.
    package init(sheet: SecurityInputSheet, actions: SecurityActionModel, chooser: any FileChoosing, close: @escaping () -> Void) {
        self.sheet = sheet
        self.actions = actions
        self.chooser = chooser
        self.close = close
    }

    /// The sheet.
    package var body: some View {
        FormSheet(SecurityInputSheet.title(of: sheet), close: close, shortcuts: shortcutActions) {
            switch sheet {
            case .setUpRecovery, .changeRecoveryKey: recoveryChoice
            case .enterRecovery: recoveryEntry
            case .resetBackup: resetEntry
            case .repair(let offer): repairEntry(offer)
            case .exportKeys, .importKeys: transfer
            }
        } footer: {
            Button(SecurityCopy.decline) { close() }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(SecurityCopy.decline)
            if sheet == .resetBackup {
                Button(SecurityCopy.resetWithoutKey) { start(withoutKey: true) }.buttonStyle(PrefsButtonStyle()).firstClick(.others).fixedSize()
                    .accessibilityLabel(SecurityCopy.resetWithoutKey).disabled(actions.isBusy)
            }
            Button(SecurityCopy.confirm) { start() }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(SecurityCopy.confirm).disabled(!canStart)
        }
    }

    /// Commands matching the controls this page offers.
    private var shortcutActions: [SheetShortcutAction] {
        let confirmation: ShortcutCommand
        switch sheet {
        case .setUpRecovery: confirmation = SearchCallFileShortcuts.setUpRecoveryKey
        case .changeRecoveryKey: confirmation = SearchCallFileShortcuts.changeRecoveryKey
        case .enterRecovery: confirmation = SearchCallFileShortcuts.submitRecoveryKey
        case .repair: confirmation = SearchCallFileShortcuts.continueRecoveryRepair
        case .resetBackup: confirmation = SearchCallFileShortcuts.resetBackupWithKey
        case .exportKeys: confirmation = SearchCallFileShortcuts.exportMessageKeys
        case .importKeys: confirmation = SearchCallFileShortcuts.importMessageKeys
        }
        let common = [
            SheetShortcutAction(SearchCallFileShortcuts.cancelSecurityInput, perform: close),
            SheetShortcutAction(confirmation, enabled: canStart) { start() },
        ]
        switch sheet {
        case .setUpRecovery, .changeRecoveryKey:
            return common + [
                SheetShortcutAction(SearchCallFileShortcuts.chooseRandomRecovery) { randomKey = true },
                SheetShortcutAction(SearchCallFileShortcuts.chooseRecoveryPassphrase) { randomKey = false },
            ]
        case .exportKeys:
            return common + [SheetShortcutAction(SearchCallFileShortcuts.chooseKeyExportFile, perform: pickFile)]
        case .importKeys:
            return common + [SheetShortcutAction(SearchCallFileShortcuts.chooseKeyImportFile, perform: pickFile)]
        case .resetBackup:
            return common + [SheetShortcutAction(SearchCallFileShortcuts.resetBackupWithoutKey, enabled: !actions.isBusy) {
                start(withoutKey: true)
            }]
        case .enterRecovery, .repair:
            return common
        }
    }

    /// Random key or passphrase, as Slack's radios, with the passphrase's field under them once it is chosen.
    private var recoveryChoice: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsRadioGroup(
                options: [PrefsRadioOption(SecurityCopy.randomKeyChoice), PrefsRadioOption(SecurityCopy.passphraseChoice)],
                selection: Binding(get: { randomKey ? 0 : 1 }, set: { randomKey = $0 == 0 }))
            if !randomKey {
                field(SecurityCopy.passphraseField, $secret, content: .newPassword)
                repeatField
            }
        }
    }

    /// The recovery key or passphrase field, at most `EntryLimit.recoveryCharacters` long; on Enter Recovery Key what a
    /// recovery key looks like and what an exported keys file is above it, and what it refused under it.
    private var recoveryEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            if sheet == .enterRecovery {
                PrefsText(L10n.firstRunRecoveryBody(), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
            VStack(alignment: .leading, spacing: 6) {
                PrefsText(SecurityCopy.recoveryKeyField, role: .prefsLabel, colour: .fixed(.bodyText))
                PrefsSecureInput(
                    SecurityCopy.recoveryKeyField, text: $secret, content: .password,
                    limit: EntryLimit(characters: EntryLimit.recoveryCharacters) { entry in refused = entry })
            }
            if let shown = Self.refusal(refused, secret: secret) {
                PrefsText(shown, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
        }
    }

    /// What the recovery key field says under it: the entry it refused, or that what it holds is an exported keys file;
    /// nil otherwise.
    package static func refusal(_ refused: RefusedEntry?, secret: String) -> String? {
        if let keys = ExportedKeysText(secret) {
            return RecoveryEntryWords.refusal(.exportedKeys(keys))
        }
        return refused.map(RecoveryEntryWords.refusal)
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
        recoveryEntry
        if case .reencryptUnderDefault = offer {
            field(SecurityCopy.olderRecoveryKeyField, $older, content: .password)
            PrefsText(SecurityCopy.olderRecoveryKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// The file and passphrase of a key transfer: the file as Slack's bordered button holding its name, then the
    /// passphrase.
    private var transfer: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                PrefsText(SecurityPaneCopy.fileLabel, role: .prefsLabel, colour: .fixed(.bodyText))
                Button(file?.lastPathComponent ?? SecurityPaneCopy.chooseFile) { pickFile() }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .accessibilityLabel(file?.lastPathComponent ?? SecurityPaneCopy.chooseFile)
                    .background(HostWindowReader(host: host))
            }
            field(SecurityCopy.passphraseField, $secret, content: sheet == .exportKeys ? .newPassword : .password)
            if sheet == .exportKeys {
                repeatField
            }
        }
    }

    /// The passphrase typed again, with the mismatch said under it while the two differ.
    private var repeatField: some View {
        VStack(alignment: .leading, spacing: 0) {
            field(SecurityCopy.repeatPassphraseField, $repeated, content: .newPassword)
            if let differs = Self.mismatch(of: sheet, secret: secret, repeated: repeated, randomKey: randomKey) {
                PrefsErrorLine(differs, retry: nil).padding(.top, 4)
            }
        }
    }

    /// What the repeat field says under it: that the two passphrases differ, once something was typed in it, where the
    /// sheet makes a passphrase; nil otherwise.
    package static func mismatch(of sheet: SecurityInputSheet, secret: String, repeated: String, randomKey: Bool) -> String? {
        guard makesPassphrase(sheet, randomKey: randomKey), !repeated.isEmpty, repeated != secret else {
            return nil
        }
        return SecurityCopy.passphrasesDiffer
    }

    /// Whether the sheet makes a passphrase, which is typed twice: recovery with a passphrase, a key export. One that
    /// unlocks or imports is typed once.
    static func makesPassphrase(_ sheet: SecurityInputSheet, randomKey: Bool) -> Bool {
        switch sheet {
        case .setUpRecovery, .changeRecoveryKey: !randomKey
        case .exportKeys: true
        case .enterRecovery, .repair, .importKeys, .resetBackup: false
        }
    }

    /// A labelled secure field in Slack's input chrome (C69's field row): the label in `prefsLabel`, 6 pt, the field.
    private func field(_ label: String, _ text: Binding<String>, content: NSTextContentType) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            PrefsSecureInput(label, text: text, content: content)
        }
    }

    /// Whether the sheet has what its action needs and the model takes an action now (`begin` ignores one while another
    /// runs or waits for its confirmation, which would drop what the user typed).
    private var canStart: Bool {
        !actions.isBusy && Self.action(of: sheet, secret: secret, repeated: repeated, older: older, randomKey: randomKey, file: file) != nil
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
        let chosen: SecurityAction? =
            withoutKey ? .resetBackup(nil) : Self.action(of: sheet, secret: secret, repeated: repeated, older: older, randomKey: randomKey, file: file)
        if let action = chosen {
            actions.begin(action)
        }
        close()
    }

    /// The action `sheet` starts with what the user typed and chose, or nil while it lacks what the action needs: a
    /// passphrase it makes must be typed the same twice (`repeated`). A repair
    /// runs the action its offer names for the entry (`SecurityRepairOffer.actions`), so the verdict's own repair runs,
    /// never a stand-in: the held secrets written under the default key, or the older key's secrets re-encrypted under it.
    static func action(of sheet: SecurityInputSheet, secret: String, repeated: String, older: String, randomKey: Bool, file: URL?) -> SecurityAction? {
        if makesPassphrase(sheet, randomKey: randomKey), repeated != secret {
            return nil
        }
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
    private static func entry(_ text: String) -> RecoveryEntry? {
        guard ExportedKeysText(text) == nil else {
            return nil
        }
        let compact = text.filter { !$0.isWhitespace }
        let looksLikeKey = compact.count >= 48 && compact.allSatisfy { $0.isLetter || $0.isNumber }
        return looksLikeKey ? .recoveryKey(RecoveryKeyText(text)) : .passphrase(Passphrase(text))
    }
}
