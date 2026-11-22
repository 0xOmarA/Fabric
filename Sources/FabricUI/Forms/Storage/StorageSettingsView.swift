package import FabricCore
internal import Foundation
package import FabricPresentation
internal import SwiftUI

/// The sentences of Settings → Storage.
nonisolated package enum StorageCopy {
    /// Title of the damaged-data section.
    package static let damagedTitle = "Damaged interface data"
    /// Explanation of the section.
    package static let damagedExplanation = "Fabric found its interface data damaged and started with fresh data. Your messages and keys are not affected, and notifications behave as you set them. The damaged file is kept here until you remove it."
    /// Shown when nothing is kept.
    package static let nothingKept = "No damaged interface data is kept."
    /// The recover button.
    package static let recover = "Recover Drafts"
    /// The remove button.
    package static let remove = "Remove…"
    /// The confirmation's button.
    package static let confirmRemove = "Remove Damaged Interface Data"
    /// The confirmation's cancel button.
    package static let cancel = "Cancel"
    /// Progress text while reading drafts.
    package static let recovering = "Recovering drafts…"
    /// Progress text while removing.
    package static let removing = "Removing…"
    /// Progress text while listing.
    package static let loading = "Looking for damaged interface data…"
    /// Lists the damaged interface data again after a failed list.
    package static let tryAgain = "Try Again"
    /// The account section's title.
    package static let onThisMac = "On this Mac"
    /// A figure being measured.
    package static let measuring = "Measuring…"
    /// The checkbox of DC 16's retention.
    package static let keepAllEncryptedHistory = "Keep all encrypted history on this Mac"
    /// An account whose store's report could not be read.
    package static let unmeasured = "Fabric couldn't measure this account's storage."
    /// A retention choice that could not be recorded.
    package static let keepFailed = "Fabric couldn't save this choice. The checkbox shows what is kept now."

    /// The server part of a user ID ("example.org" of "@ava:example.org").
    package static func server(of userID: String) -> String {
        guard let colon = userID.firstIndex(of: ":") else {
            return userID
        }
        return String(userID[userID.index(after: colon)...])
    }

    /// The encrypted share of an account's space.
    package static func encryptedShare(_ bytes: Int64) -> String {
        "Encrypted conversations use \(Self.bytes(bytes)) of it."
    }

    /// DC 16's rule in the account's words: past `budget`, older messages of conversations not opened for 30 days may
    /// be removed and load again from `server`.
    package static func keepAllHelp(budget: Int64, server: String) -> String {
        "When Fabric's storage passes \(Self.bytes(budget)), it may remove older messages of conversations you haven't opened for 30 days; they load again from \(server) when you scroll back. Turn this on to keep every message of encrypted conversations on this Mac."
    }

    /// A number of bytes in the system's file style, in figures also when there are none ("0 bytes", never "Zero kB").
    package static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    /// What removing the file loses.
    package static func removalWarning(_ file: DamagedUIFile) -> String {
        "\(file.name) will be deleted. Drafts you did not recover from it are lost; nothing else is."
    }

    /// The default-safe confirmation before discarding unrecovered drafts.
    static func removalQuestion(_ file: DamagedUIFile) -> PromptQuestion {
        PromptQuestion(title: "Remove damaged interface data?", detail: removalWarning(file),
                       confirm: confirmRemove, cancel: cancel, destructive: true, defaultButton: .cancel, reach: .onlyHere)
    }

    /// The size of a file in words.
    package static func size(_ file: DamagedUIFile) -> String {
        file.byteCount.formatted(.byteCount(style: .file))
    }

    /// What an action ended with.
    package static func notice(_ notice: StorageNotice) -> String {
        switch notice {
        case .recovered(let name, let report):
            var text = "Recovered \(report.restored) drafts from \(name)."
            let lost = report.couldNotUnseal + report.couldNotStore + report.skippedRows
            if lost > 0 {
                text += " \(lost) could not be recovered."
            }
            if !report.readToTheEnd {
                text += " Damage stopped the read before the end."
            }
            return text
        case .removed(let name): return "Removed \(name)."
        case .failed(.cannotList): return "The folder could not be read."
        case .failed(.notADatabase): return "That file is too damaged to read. It is kept."
        case .failed(.cannotRead): return "That file could not be read. It is kept."
        case .failed(.cannotRemove): return "That file could not be removed. It is kept."
        case .timedOut(.listing): return "Looking for damaged interface data took too long."
        case .timedOut(.recovering(let name)):
            return "Recovering drafts from \(name) is taking too long. Drafts it already recovered are back; it may still finish."
        }
    }
}

/// One signed-in account's block of Storage › On this Mac (3.24.11): what its store reports of itself, the space it uses
/// on this Mac and the encrypted conversations' share of it, or that it is still being read or cannot be opened.
nonisolated package struct StorageAccountFigures: Sendable, Equatable {
    /// The account.
    package let account: SettingsAccount
    /// Its store's report.
    package let store: StorageStoreReading
    /// Whether the last "Keep all encrypted history" choice could not be recorded.
    package let keepFailed: Bool

    /// Figures of their parts.
    package init(account: SettingsAccount, store: StorageStoreReading, keepFailed: Bool = false) {
        self.account = account
        self.store = store
        self.keepFailed = keepFailed
    }

    /// The bytes its store uses, from the store's own report; nil until read.
    package var used: Int64? {
        retention?.usedBytes
    }

    /// What its store says of its space and encrypted history, once read.
    package var retention: StorageRetentionFacts? {
        if case .measured(let facts) = store {
            return facts
        }
        return nil
    }
}

/// Where Storage stands on one account's store.
nonisolated package enum StorageStoreReading: Sendable, Equatable {
    /// The report is being read: "Measuring…".
    case measuring
    /// The store's report.
    case measured(StorageRetentionFacts)
    /// The account's store cannot be opened on this Mac, so it reports nothing.
    case unavailable
    /// The store's report could not be read: said, with Try Again, never left "Measuring…".
    case unmeasured
}

/// One account store's own report (DC 16, 3.24.11): the space it uses (`StorageReport`'s live pages, the figure its
/// budget is held to), the bytes its encrypted conversations' events take, whether "Keep all encrypted history on this
/// Mac" is on, and the budget past which older messages may be removed.
nonisolated package struct StorageRetentionFacts: Sendable, Equatable {
    /// The bytes the store uses: its pages that hold data.
    package let usedBytes: Int64
    /// The bytes of the encrypted conversations' stored events.
    package let encryptedBytes: Int64
    /// Whether every message of encrypted conversations is kept (`keptAll`).
    package let keepsAll: Bool
    /// The store budget.
    package let budgetBytes: Int64

    /// Facts of their parts.
    package init(usedBytes: Int64, encryptedBytes: Int64, keepsAll: Bool, budgetBytes: Int64) {
        self.usedBytes = usedBytes
        self.encryptedBytes = encryptedBytes
        self.keepsAll = keepsAll
        self.budgetBytes = budgetBytes
    }

    /// The same facts with the checkbox at `keep`.
    package func keeping(_ keep: Bool) -> StorageRetentionFacts {
        StorageRetentionFacts(usedBytes: usedBytes, encryptedBytes: encryptedBytes, keepsAll: keep, budgetBytes: budgetBytes)
    }
}

/// Settings › Storage (3.24.11): the space each account uses on this Mac, then the damaged interface data, drawn only
/// while a damaged file is kept or the list is being read.
///
/// ```swift
/// StoragePane(model: storage, accounts: figures)
/// ```
struct StoragePane: View {
    /// The damaged files' model.
    let model: StorageSettingsModel
    /// The accounts' figures, in the pane list's order.
    let accounts: [StorageAccountFigures]
    /// Turns "Keep all encrypted history on this Mac" on or off for an account.
    let keepAll: (AccountKey, Bool) -> Void
    /// Measures an account's store again (Try Again under a report that could not be read).
    let remeasure: (AccountKey) -> Void
    /// The exact C37 card projected by the main window.
    var warning: HealthCard? = nil
    /// Carries out the same storage remedy as the main window.
    var bannerActions: (any BannerActions)? = nil
    /// Presents the C68 question above this pane.
    var confirm: PresentSettingsConfirmation = { _, answer in answer(false) }
    /// The photo address and media source, scoped to each account.
    var picture: (AccountKey) -> (MxcUri?, (any RoomAvatarImages)?) = { _ in (nil, nil) }
    /// The damaged-file button taking the keyboard, if any.
    @FocusState private var focusedButton: FileButton?

    /// The two controls on a damaged file's row.
    private enum FileButton: Hashable {
        /// The file whose drafts can be recovered.
        case recover(String)
        /// The file whose removal can be proposed.
        case remove(String)

        /// The file's displayed name.
        var file: String {
            switch self {
            case .recover(let name), .remove(let name): return name
            }
        }
    }

    /// The pane.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let warning {
                let action = warning.buttons.first.flatMap { button in
                    bannerActions.map { actions in StateAction(title: BannerCopy.label(of: button)) { actions.perform(button) } }
                }
                PrefsBannerRow(kind: warning.kind, text: BannerText(title: warning.title, body: warning.body), action: action)
                    .id(warning.title + warning.body)
            }
            PrefsSection(StorageCopy.onThisMac) {
                if accounts.isEmpty {
                    PrefsText(SettingsCopy.signInFirst, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                } else {
                    PrefsListCard(rows: accounts.map(\.account.key.rawValue), empty: SettingsCopy.signInFirst) { key in
                        if let figures = accounts.first(where: { $0.account.key.rawValue == key }) {
                            let (photo, source) = picture(figures.account.key)
                            StorageAccountRow(
                                figures: figures, keepAll: { keepAll(figures.account.key, $0) }, remeasure: { remeasure(figures.account.key) },
                                photo: photo, avatars: source)
                        }
                    }
                }
            }
            if showsDamaged {
                PrefsSectionDivider()
                PrefsSection(StorageCopy.damagedTitle, description: StorageCopy.damagedExplanation) {
                    damaged
                }
            }
        }
        .onChange(of: focusedButton) { _, button in model.focusedFile.value = button?.file }
        .onDisappear { model.focusedFile.value = nil }
    }

    /// Whether the damaged section is drawn: while a file is kept, the list is being read, or an outcome is shown.
    private var showsDamaged: Bool {
        !model.state.files.isEmpty || model.state.notice != nil || model.state.activity != .idle
    }

    /// The damaged files' card, its confirmation and its outcome.
    @ViewBuilder private var damaged: some View {
        switch model.state.activity {
        case .loading:
            PrefsStatusLine(StorageCopy.loading)
        case .recovering, .removing:
            // The list stays; the file being worked on shows its progress in its own row (C-271).
            damagedFiles.disabled(true)
        case .confirmingRemoval, .idle:
            if let notice = model.state.notice, model.state.listingFailed {
                // A failed list says so with a local Try Again, never "nothing kept" above it (C-272).
                PrefsStatusLine(StorageCopy.notice(notice), button: PrefsButton(StorageCopy.tryAgain) { model.load() })
            } else {
                damagedFiles.disabled(model.state.activity != .idle)
            }
        }
        if let notice = model.state.notice, !model.state.listingFailed {
            PrefsText(StorageCopy.notice(notice), role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 8)
        }
    }

    /// The same damaged-file list remains behind the removal sheet.
    private var damagedFiles: some View {
        PrefsListCard(rows: model.state.files.map(\.name), empty: StorageCopy.nothingKept) { name in
            if let file = model.state.files.first(where: { $0.name == name }) {
                HStack(spacing: 8) {
                    PrefsText(file.name, role: .prefsBody, colour: .fixed(.bodyText))
                    PrefsText(StorageCopy.size(file), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    Spacer(minLength: 8)
                    if let working = Self.progress(of: model.state.activity, on: file) {
                        SlackSpinner()
                        PrefsText(working, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    } else {
                        Button(StorageCopy.recover) { model.recoverDrafts(from: file) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(StorageCopy.recover)
                            .focused($focusedButton, equals: .recover(file.name))
                        Button(StorageCopy.remove) { model.askToRemove(file, confirm: confirm) }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(StorageCopy.remove)
                            .focused($focusedButton, equals: .remove(file.name))
                    }
                }
            }
        }
    }

    /// The progress words of `file`'s row while an operation runs on it; nil for every other row and while nothing runs.
    static func progress(of activity: StorageActivity, on file: DamagedUIFile) -> String? {
        switch activity {
        case .recovering(let running) where running == file: StorageCopy.recovering
        case .removing(let running) where running == file: StorageCopy.removing
        default: nil
        }
    }
}

extension StorageSettingsModel {
    /// Opens the same removal question from a pointer or a shortcut.
    package func askToRemove(_ file: DamagedUIFile, confirm: PresentSettingsConfirmation) {
        requestRemoval(of: file)
        guard state.activity == .confirmingRemoval(file) else { return }
        confirm(StorageCopy.removalQuestion(file)) { confirmed in
            if confirmed { self.confirmRemoval() } else { self.cancelRemoval() }
        }
    }
}

/// One account's block: the 28 pt monogram, the name over the user ID, and the space used trailing; under them, once
/// the store was read, the encrypted share and the "Keep all encrypted history on this Mac" checkbox with its help.
private struct StorageAccountRow: View {
    /// The figures.
    let figures: StorageAccountFigures
    /// Turns the checkbox on or off.
    let keepAll: (Bool) -> Void
    /// Measures the store again.
    let remeasure: () -> Void
    /// The account profile's photo address, if loaded.
    let photo: MxcUri?
    /// The media source for this account.
    let avatars: (any RoomAvatarImages)?

    /// The block.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            if figures.store == .unavailable {
                PrefsText(SettingsCopy.accountUnavailable, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    .padding(.leading, 38).padding(.bottom, 8)
            }
            if figures.store == .unmeasured {
                PrefsErrorLine(StorageCopy.unmeasured, retry: remeasure).padding(.leading, 38).padding(.bottom, 8)
            }
            if let retention = figures.retention {
                VStack(alignment: .leading, spacing: 8) {
                    PrefsText(StorageCopy.encryptedShare(retention.encryptedBytes), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    PrefsCheckboxRow(
                        StorageCopy.keepAllEncryptedHistory,
                        help: StorageCopy.keepAllHelp(budget: retention.budgetBytes, server: StorageCopy.server(of: figures.account.userId.rawValue)),
                        isOn: Binding(get: { retention.keepsAll }, set: { keepAll($0) }))
                    if figures.keepFailed {
                        PrefsErrorLine(StorageCopy.keepFailed)
                    }
                }
                .padding(.leading, 38).padding(.bottom, 8)
            }
        }
    }

    /// The monogram, the name over the user ID, and the space used.
    private var heading: some View {
        let account = figures.account
        return HStack(spacing: 10) {
            SettingsPersonAvatar(user: account.userId, photo: photo, avatars: avatars)
            VStack(alignment: .leading, spacing: 0) {
                PrefsText(SettingsCopy.name(of: account), role: .prefsLabel, colour: .fixed(.bodyText)).lineLimit(1)
                PrefsText(SettingsCopy.detail(of: account), role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if figures.store == .measuring || figures.used != nil {
                PrefsText(figures.used.map { StorageCopy.bytes($0) } ?? StorageCopy.measuring, role: .prefsBody, colour: .fixed(figures.used == nil ? .metaText : .bodyText))
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 8)
    }
}
