package import FabricCore
internal import FabricComponents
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
    /// An account whose store's report could not be read.
    package static let unmeasured = "Fabric couldn't measure this account's storage."

    /// The encrypted share of an account's space.
    package static func encryptedShare(_ bytes: Int64) -> String {
        "Encrypted conversations use \(Self.bytes(bytes)) of it."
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

    /// Figures of their parts.
    package init(account: SettingsAccount, store: StorageStoreReading) {
        self.account = account
        self.store = store
    }

    /// The bytes its store uses, from the store's own report; nil until read.
    package var used: Int64? {
        retention?.usedBytes
    }

    /// What its store says of its space, once read.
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

/// One account store's own report (3.24.11): the space it uses (`StorageReport`'s live pages) and the bytes its
/// encrypted conversations' events take. Fabric keeps every message on this Mac (owner 2026-11-23), so there is no
/// budget and no choice of what to keep.
nonisolated package struct StorageRetentionFacts: Sendable, Equatable {
    /// The bytes the store uses: its pages that hold data.
    package let usedBytes: Int64
    /// The bytes of the encrypted conversations' stored events.
    package let encryptedBytes: Int64

    /// Facts of their parts.
    package init(usedBytes: Int64, encryptedBytes: Int64) {
        self.usedBytes = usedBytes
        self.encryptedBytes = encryptedBytes
    }
}

/// Settings › Storage (3.24.11): the space each account uses on this Mac, then the damaged interface data, drawn only
/// while a damaged file is kept, an outcome is shown or an operation runs on a file.
///
/// ```swift
/// StoragePane(model: storage, accounts: figures)
/// ```
@MainActor
struct StoragePane {
    /// The damaged files' model.
    let model: StorageSettingsModel
    /// The accounts' figures, in the pane list's order.
    let accounts: [StorageAccountFigures]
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
    /// Stable section identities survive account updates, retries and reordering.
    enum Section: Hashable {
        /// The space used by each account.
        case accounts
        /// Retained interface files and their available remedies.
        case damaged
    }

    /// The main window and Preferences expose the same repair for the same problem.
    var warningAction: StateAction? {
        guard let button = warning?.buttons.first, let bannerActions else { return nil }
        return StateAction(title: BannerCopy.label(of: button)) { bannerActions.perform(button) }
    }

    /// The feature supplies content and actions. Only the destination renderer can mount or size these sections.
    var sections: [SettingsListSectionContent<Section>] {
        let stores = accounts.map { figures in
            let (photo, avatars) = picture(figures.account.key)
            return PrefsListItem(.account(figures, photo: photo, avatars: avatars, remeasure: { remeasure(figures.account.key) }))
        }
        let accounts = SettingsListSectionContent(id: Section.accounts, title: StorageCopy.onThisMac,
            list: stores.isEmpty ? nil : PrefsList(items: stores, empty: SettingsCopy.signInFirst),
            feedback: stores.isEmpty ? .description(SettingsCopy.signInFirst) : nil)
        guard showsDamaged else { return [accounts] }
        return [accounts, SettingsListSectionContent(id: .damaged, title: StorageCopy.damagedTitle, description: StorageCopy.damagedExplanation,
                                                    list: damagedFiles, feedback: damagedFeedback)]
    }

    /// A failed read is retried in place. Other operation outcomes stay beside the affected list.
    private var damagedFeedback: SettingsSectionFeedback? {
        if model.state.activity == .loading { return .status(StorageCopy.loading, nil) }
        guard let notice = model.state.notice else { return nil }
        if model.state.listingFailed {
            return .status(StorageCopy.notice(notice), PrefsButton(StorageCopy.tryAgain) { model.load() })
        }
        return .help(StorageCopy.notice(notice))
    }

    /// Whether the damaged section is drawn: while a file is kept, an outcome is shown, or an operation runs on a file.
    /// Reading the list shows nothing new. On the first visit the section would otherwise flash, with its explanation
    /// that damaged data was found, before the read finds there is none (Lens's round-3 recording, 2026-12-04).
    private var showsDamaged: Bool {
        if !model.state.files.isEmpty || model.state.notice != nil {
            return true
        }
        switch model.state.activity {
        case .idle, .loading: return false
        case .recovering, .confirmingRemoval, .removing: return true
        }
    }

    /// The list remains mounted during recovery and the removal question. Its renderer keeps focus by filename.
    private var damagedFiles: PrefsList? {
        guard model.state.activity != .loading, !model.state.listingFailed else { return nil }
        let items = model.state.files.map { file in
            PrefsListItem(.file(file, progress: Self.progress(of: model.state.activity, on: file),
                                recover: { model.recoverDrafts(from: file) }, remove: { model.askToRemove(file, confirm: confirm) }))
        }
        return PrefsList(items: items, empty: StorageCopy.nothingKept, enabled: model.state.activity == .idle,
                         focusedFileChanged: { model.focusedFile.value = $0 })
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
/// the store was read, the encrypted share.
struct StorageAccountRow: View {
    /// The figures.
    let figures: StorageAccountFigures
    /// Measures the store again.
    let remeasure: () -> Void
    /// The account profile's photo address, if loaded.
    let photo: MxcUri?
    /// The media source for this account.
    let avatars: (any RoomAvatarImages)?

    /// The account identity, usage and any local recovery stay together when the text wraps.
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsListCardMetrics.inlineGap) {
            FormStatusAction(placement: .trailingWhenFits, action: usage) {
                SettingsInlineIdentity {
                    SettingsPersonAvatar(user: figures.account.userId, photo: photo, avatars: avatars)
                } name: {
                    PrefsText(SettingsCopy.name(of: figures.account), role: .prefsLabel, colour: .fixed(.bodyText))
                } id: {
                    PrefsText(SettingsCopy.detail(of: figures.account), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
            }
            if figures.store == .unavailable {
                PrefsText(SettingsCopy.accountUnavailable, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            } else if figures.store == .unmeasured {
                PrefsErrorLine(StorageCopy.unmeasured, retry: remeasure)
            } else if let retention = figures.retention {
                PrefsText(StorageCopy.encryptedShare(retention.encryptedBytes), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The byte count or pending measurement, absent if the store could not report.
    private var usage: (some View)? {
        let label = figures.used.map(StorageCopy.bytes) ?? (figures.store == .measuring ? StorageCopy.measuring : nil)
        return label.map { PrefsText($0, role: .prefsBody, colour: .fixed(figures.used == nil ? .metaText : .bodyText)).monospacedDigit() }
    }
}
