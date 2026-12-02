internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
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
    /// The action this sheet started and waits for, on a sheet that stays until it ends (`waitsForTheResult`).
    @State private var started: SecurityAction?
    /// Why that action refused what was typed or chosen, said in the sheet over the fields that keep it.
    @State private var startRefused: String?

    /// The sheet `sheet`, starting its action through `actions`, choosing files with `chooser`, closed by `close`.
    package init(sheet: SecurityInputSheet, actions: SecurityActionModel, chooser: any FileChoosing, close: @escaping () -> Void) {
        self.sheet = sheet
        self.actions = actions
        self.chooser = chooser
        self.close = close
    }

    /// These two forms can grow while the user changes the method or fixes a validation line.
    private var needsRefitting: Bool { sheet == .setUpRecovery || sheet == .changeRecoveryKey }

    /// The sheet.
    package var body: some View {
        FormSheet(
            SecurityInputSheet.title(of: sheet), bodyFit: needsRefitting ? .settingsReview : .fitted,
            fitsWidth: sheet == .exportKeys || sheet == .importKeys, close: close, shortcuts: shortcutActions
        ) {
            switch sheet {
            case .setUpRecovery, .changeRecoveryKey: recoveryChoice
            case .enterRecovery: recoveryEntry
            case .resetBackup: resetEntry
            case .repair(let offer): repairEntry(offer)
            case .exportKeys, .importKeys: transfer
            }
            if let startRefused {
                PrefsErrorLine(startRefused)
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
        .onChange(of: actions.state) { _, state in
            ended(state)
        }
    }

    /// Whether `sheet` stays open while its action runs, so that what the action refuses is said in the sheet, over the
    /// entry it keeps, rather than closing it before any answer and putting a refusal above the encryption card: Enter
    /// Recovery Key (C-232) and Import Keys, whose wrong passphrase or wrong file keeps the file chosen and the
    /// passphrase typed (C-238: it closed the form, so both had to be given again).
    package static func waitsForTheResult(_ sheet: SecurityInputSheet) -> Bool {
        sheet == .enterRecovery || sheet == .importKeys
    }

    /// Whether `result` refuses what the person typed or chose, which they can correct in the sheet.
    package static func refusesTheEntry(_ result: SecurityResult) -> Bool {
        switch result {
        case .refused(.recoveryInputWrong), .refused(.recoveryKeyMalformed), .refused(.keyFileRejected), .refused(.keyPassphraseWrong): true
        default: false
        }
    }

    /// The action this sheet waits for ended in `state`: a refusal of the entry stays in the sheet, with the pane's strip
    /// cleared; any other end closes the sheet and the strip says it.
    private func ended(_ state: SecurityActionState) {
        guard let started, case .finished(let action, let result) = state, action == started else {
            return
        }
        self.started = nil
        if Self.refusesTheEntry(result) {
            startRefused = SecurityCopy.result(result)
            actions.dismiss()
        } else {
            close()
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
        FormSectionBody(.sheetFields) {
            PrefsRadioGroup(
                options: [PrefsRadioOption(SecurityCopy.randomKeyChoice), PrefsRadioOption(SecurityCopy.passphraseChoice)],
                selection: Binding(get: { randomKey ? 0 : 1 }, set: { randomKey = $0 == 0 }))
            if !randomKey {
                LabeledSheetField(SecurityCopy.passphraseField, secure: $secret, content: .newPassword)
                repeatField
            }
        }
    }

    /// The recovery key or passphrase field, at most `EntryLimit.recoveryCharacters` long; on Enter Recovery Key what a
    /// recovery key looks like and what an exported keys file is above it, and what it refused under it.
    private var recoveryEntry: some View {
        FormSectionBody(.fieldNotes) {
            if sheet == .enterRecovery {
                PrefsText(L10n.firstRunRecoveryBody(), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
            LabeledSheetField(
                SecurityCopy.recoveryKeyField, secure: $secret, content: .password,
                limit: EntryLimit(characters: EntryLimit.recoveryCharacters) { entry in refused = entry },
                placeholder: SecurityCopy.recoveryKeyPlaceholder
            )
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
        FormSectionBody(.fieldNotes) {
            recoveryEntry
            PrefsText(SecurityCopy.resetBackupKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// The current recovery key or passphrase, and the older one when the repair moves keys stored under it.
    @ViewBuilder private func repairEntry(_ offer: SecurityRepairOffer) -> some View {
        recoveryEntry
        if case .reencryptUnderDefault = offer {
            LabeledSheetField(SecurityCopy.olderRecoveryKeyField, secure: $older, content: .password)
            PrefsText(SecurityCopy.olderRecoveryKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// The file and passphrase of a key transfer: the file as Slack's bordered button holding its name, then the
    /// passphrase.
    private var transfer: some View {
        FormSectionBody(.sheetFields, attachment: AnyView(HostWindowReader(host: host))) {
            LabeledSheetField(SecurityPaneCopy.fileLabel) {
                FormFileChoice(filename: file?.lastPathComponent, prompt: SecurityPaneCopy.chooseFile, style: PrefsButtonStyle()) { pickFile() }
            }
            LabeledSheetField(SecurityCopy.passphraseField, secure: $secret, content: sheet == .exportKeys ? .newPassword : .password)
            if sheet == .exportKeys {
                repeatField
            }
        }
    }

    /// The passphrase typed again, with the mismatch said under it while the two differ.
    private var repeatField: some View {
        LabeledSheetField(
            SecurityCopy.repeatPassphraseField, secure: $repeated, content: .newPassword,
            validation: Self.mismatch(of: sheet, secret: secret, repeated: repeated, randomKey: randomKey).map { PrefsErrorLine($0) }
        )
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

    /// Whether the sheet has what its action needs and the model takes an action now (`begin` ignores one while another
    /// runs or waits for its confirmation, which would drop what the user typed).
    private var canStart: Bool {
        !actions.isBusy && Self.action(of: sheet, secret: secret, repeated: repeated, older: older, randomKey: randomKey, file: file) != nil
    }

    /// Asks for the file the sheet's action uses with a panel that is a sheet on the sheet's window; a cancelled panel
    /// clears the file.
    private func pickFile() {
        let take: @MainActor (URL?) -> Void = { chosen in
            file = Self.file(after: chosen, keeping: file)
        }
        switch sheet {
        case .exportKeys: chooser.chooseExportDestination(suggestedName: SecurityPaneCopy.exportFileName, on: host.window, chosen: take)
        case .importKeys: chooser.chooseImportSource(on: host.window, chosen: take)
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .repair, .resetBackup: return
        }
    }

    /// The file after the chooser answered `chosen`: a new choice replaces `current`, and a cancelled chooser keeps it
    /// (C-237, DESIGN §3.30.4).
    static func file(after chosen: URL?, keeping current: URL?) -> URL? {
        chosen ?? current
    }

    /// Starts the sheet's action and closes the sheet, or, on a sheet that waits for the result, keeps it until the action
    /// ends; `withoutKey` resets the backup without the recovery key.
    private func start(withoutKey: Bool = false) {
        let chosen: SecurityAction? =
            withoutKey ? .resetBackup(nil) : Self.action(of: sheet, secret: secret, repeated: repeated, older: older, randomKey: randomKey, file: file)
        guard let action = chosen else {
            close()
            return
        }
        actions.begin(action)
        if Self.waitsForTheResult(sheet), case .running(action) = actions.state {
            startRefused = nil
            started = action
        } else {
            close()
        }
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
