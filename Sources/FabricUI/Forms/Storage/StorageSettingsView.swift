internal import Foundation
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

/// Settings → Storage: the damaged interface files with Recover Drafts and a confirmed Remove (ES 1.8.14).
///
/// ```swift
/// StorageSettingsView(model: storage)
/// ```
struct StorageSettingsView: View {
    /// The model whose state is shown.
    let model: StorageSettingsModel

    /// The pane.
    var body: some View {
        Form {
            Section {
                Text(StorageCopy.damagedExplanation)
                    .fixedSize(horizontal: false, vertical: true)
                content
                if let notice = model.state.notice {
                    noticeRow(notice)
                }
            } header: {
                Text(StorageCopy.damagedTitle)
            }
        }
        .formStyle(.grouped)
    }

    /// The list, or the progress of the running action, or the confirmation.
    @ViewBuilder private var content: some View {
        switch model.state.activity {
        case .loading:
            BusyRow(text: StorageCopy.loading, cancelLabel: nil) {}
        case .recovering:
            BusyRow(text: StorageCopy.recovering, cancelLabel: nil) {}
        case .removing:
            BusyRow(text: StorageCopy.removing, cancelLabel: nil) {}
        case .confirmingRemoval(let file):
            confirmation(file)
        case .idle:
            if model.state.files.isEmpty {
                Text(StorageCopy.nothingKept)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.state.files, id: \.name) { file in
                row(file)
            }
        }
    }

    /// One kept file with its two buttons.
    private func row(_ file: DamagedUIFile) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(file.name)
                Text(StorageCopy.size(file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.recoverDrafts(from: file)
            } label: {
                Text(StorageCopy.recover)
            }
            Button {
                model.requestRemoval(of: file)
            } label: {
                Text(StorageCopy.remove)
            }
        }
    }

    /// The confirmation that names what removing loses.
    private func confirmation(_ file: DamagedUIFile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NoticeRow(text: StorageCopy.removalWarning(file))
            HStack {
                Button {
                    model.cancelRemoval()
                } label: {
                    Text(StorageCopy.cancel)
                }
                Spacer()
                Button {
                    model.confirmRemoval()
                } label: {
                    Text(StorageCopy.confirmRemove)
                }
            }
        }
    }

    /// The result of the last action.
    @ViewBuilder private func noticeRow(_ notice: StorageNotice) -> some View {
        if case .failed = notice {
            NoticeRow(text: StorageCopy.notice(notice))
        } else {
            SuccessRow(text: StorageCopy.notice(notice))
        }
    }
}
