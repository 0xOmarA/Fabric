internal import FabricCore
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
    /// The account section's title.
    package static let onThisMac = "On this Mac"
    /// A figure being measured.
    package static let measuring = "Measuring…"

    /// A number of bytes in the system's file style.
    package static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file))
    }

    /// What removing the file loses.
    package static func removalWarning(_ file: DamagedUIFile) -> String {
        "\(file.name) will be deleted. Drafts you did not recover from it are lost; nothing else is."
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
        }
    }
}

/// One signed-in account's block of Storage › On this Mac (3.24.11): the space its store uses on this Mac and the
/// encrypted conversations' share of it, nil while they are measured.
nonisolated package struct StorageAccountFigures: Sendable, Equatable {
    /// The account.
    package let account: SettingsAccount
    /// The bytes its store uses.
    package let used: Int64?

    /// Figures of their parts.
    package init(account: SettingsAccount, used: Int64?) {
        self.account = account
        self.used = used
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

    /// The pane.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(StorageCopy.onThisMac) {
                if accounts.isEmpty {
                    PrefsText(SettingsCopy.signInFirst, role: .prefsDescription, colour: .fixed(.metaText))
                } else {
                    PrefsListCard(rows: accounts.map(\.account.key.rawValue), empty: SettingsCopy.signInFirst) { key in
                        if let figures = accounts.first(where: { $0.account.key.rawValue == key }) {
                            StorageAccountRow(figures: figures)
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
        case .recovering:
            PrefsStatusLine(StorageCopy.recovering)
        case .removing:
            PrefsStatusLine(StorageCopy.removing)
        case .confirmingRemoval(let file):
            PrefsStatusLine(StorageCopy.removalWarning(file))
            PrefsButtonRow([PrefsButton(StorageCopy.cancel) { model.cancelRemoval() }, PrefsButton(StorageCopy.confirmRemove) { model.confirmRemoval() }])
                .padding(.top, 8)
        case .idle:
            PrefsListCard(rows: model.state.files.map(\.name), empty: StorageCopy.nothingKept) { name in
                if let file = model.state.files.first(where: { $0.name == name }) {
                    HStack(spacing: 8) {
                        PrefsText(file.name, role: .prefsBody, colour: .fixed(.bodyText))
                        PrefsText(StorageCopy.size(file), role: .prefsDescription, colour: .fixed(.metaText))
                        Spacer(minLength: 8)
                        Button(StorageCopy.recover) { model.recoverDrafts(from: file) }.accessibilityLabel(StorageCopy.recover)
                        Button(StorageCopy.remove) { model.requestRemoval(of: file) }.accessibilityLabel(StorageCopy.remove)
                    }
                }
            }
        }
        if let notice = model.state.notice {
            PrefsText(StorageCopy.notice(notice), role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 8)
        }
    }
}

/// One account's block: the 28 pt monogram, the name over the user ID, and the space used trailing.
private struct StorageAccountRow: View {
    /// The figures.
    let figures: StorageAccountFigures

    /// The block.
    var body: some View {
        let account = figures.account
        HStack(spacing: 10) {
            Image(
                nsImage: MonogramRenderer.image(
                    MonogramInitials.person(name: account.displayName?.revealForDisplay(), userID: account.userId.rawValue, side: 28, locale: .current),
                    hue: MonogramPalette.hue(for: account.userId.rawValue), side: 28)
            )
            .resizable().frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: FabricMetric.avatarRadius(side: 28), style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                PrefsText(SettingsCopy.name(of: account), role: .prefsLabel, colour: .fixed(.bodyText)).lineLimit(1)
                PrefsText(SettingsCopy.detail(of: account), role: .prefsDescription, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            PrefsText(figures.used.map { StorageCopy.bytes($0) } ?? StorageCopy.measuring, role: .prefsBody, colour: .fixed(figures.used == nil ? .metaText : .bodyText))
                .monospacedDigit()
        }
        .padding(.vertical, 8)
    }
}
