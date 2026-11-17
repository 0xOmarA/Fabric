internal import FabricCore
internal import FabricPresentation

/// What recovering the drafts of one damaged file achieved.
nonisolated package struct DraftRecoveryReport: Sendable, Equatable {
    /// Drafts back in their composers.
    package let restored: Int
    /// Drafts whose account key could not open them.
    package let couldNotUnseal: Int
    /// Drafts the new UI database could not take.
    package let couldNotStore: Int
    /// Rows that were not drafts Fabric understands.
    package let skippedRows: Int
    /// Whether the whole table was read; `false` when damage stopped the read.
    package let readToTheEnd: Bool

    /// A report of its parts.
    package init(restored: Int, couldNotUnseal: Int, couldNotStore: Int, skippedRows: Int, readToTheEnd: Bool) {
        self.restored = restored
        self.couldNotUnseal = couldNotUnseal
        self.couldNotStore = couldNotStore
        self.skippedRows = skippedRows
        self.readToTheEnd = readToTheEnd
    }
}

/// What the storage pane tells the user after an action.
nonisolated package enum StorageNotice: Sendable, Equatable {
    /// Drafts were recovered from the named file, which is kept.
    case recovered(file: String, DraftRecoveryReport)
    /// The named file was removed.
    case removed(file: String)
    /// The action failed; the file is untouched.
    case failed(DamagedStateFailure)
}

/// What the storage pane is doing.
nonisolated package enum StorageActivity: Sendable, Equatable {
    /// The first listing runs.
    case loading
    /// Nothing runs.
    case idle
    /// The drafts of this file are being read and restored.
    case recovering(DamagedUIFile)
    /// The user is asked to confirm removing this file.
    case confirmingRemoval(DamagedUIFile)
    /// This file is being removed.
    case removing(DamagedUIFile)
}

/// What the storage pane shows.
nonisolated package struct StorageState: Sendable, Equatable {
    /// The kept damaged files.
    package let files: [DamagedUIFile]
    /// What runs.
    package let activity: StorageActivity
    /// How the last action ended.
    package let notice: StorageNotice?

    /// A state of its parts.
    package init(files: [DamagedUIFile], activity: StorageActivity, notice: StorageNotice?) {
        self.files = files
        self.activity = activity
        self.notice = notice
    }
}

/// The model behind Settings → Storage → damaged interface data (ES 1.8.14, attack R1-IC-15): lists the kept
/// `ui.sqlite.corrupt-<n>` files, recovers their drafts and removes them on explicit confirmation.
///
/// Nothing here can change a behaviour setting: whether background delivery runs lives in the registry, never in the
/// UI database, so a damaged UI database changes drafts and layout and nothing else. Recovery reads the file read-only
/// and keeps it, so it can be repeated; removal is its own two-step flow, and its confirmation is the one place the
/// `DestructiveConsent` for damaged interface state is constructed (this file is on `scripts/consent-allowlist.txt`).
///
/// ```swift
/// let storage = StorageSettingsModel(access: access, drafts: composerStore)
/// storage.load()
/// storage.recoverDrafts(from: file)
/// ```
package final class StorageSettingsModel: StateModel<StorageState> {
    /// The files.
    private let access: any DamagedUIStateAccess
    /// Takes the drafts back.
    private let drafts: any DraftRestoring
    /// The task root.
    private let tasks = ModelTasks()

    /// A pane over `access`, restoring drafts through `drafts`.
    package init(access: any DamagedUIStateAccess, drafts: any DraftRestoring) {
        self.access = access
        self.drafts = drafts
        super.init(StorageState(files: [], activity: .loading, notice: nil))
        settles(on: tasks)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// Lists the kept files.
    package func load() {
        let access = access
        tasks.spawn { [weak self] in
            do throws(DamagedStateFailure) {
                self?.listed(try await access.damagedFiles(), notice: nil)
            } catch {
                self?.listed([], notice: .failed(error))
            }
        }
    }

    /// Reads the drafts out of `file` and restores each; the file stays.
    package func recoverDrafts(from file: DamagedUIFile) {
        guard case .idle = state.activity else {
            return
        }
        move(to: StorageState(files: state.files, activity: .recovering(file), notice: nil))
        let access = access
        let drafts = drafts
        tasks.spawn { [weak self] in
            do throws(DamagedStateFailure) {
                let salvage = try await access.salvageDrafts(from: file)
                var restored = 0
                var unsealed = 0
                var stored = 0
                for draft in salvage.drafts {
                    switch await drafts.restore(draft) {
                    case .restored: restored += 1
                    case .couldNotUnseal: unsealed += 1
                    case .couldNotStore: stored += 1
                    }
                }
                let report = DraftRecoveryReport(
                    restored: restored, couldNotUnseal: unsealed, couldNotStore: stored, skippedRows: salvage.skippedRows,
                    readToTheEnd: salvage.readToTheEnd)
                self?.finished(.recovered(file: file.name, report))
            } catch {
                self?.finished(.failed(error))
            }
        }
    }

    /// Asks the user to confirm removing `file`.
    package func requestRemoval(of file: DamagedUIFile) {
        guard case .idle = state.activity else {
            return
        }
        move(to: StorageState(files: state.files, activity: .confirmingRemoval(file), notice: nil))
    }

    /// Leaves the confirmation; nothing is removed.
    package func cancelRemoval() {
        guard case .confirmingRemoval = state.activity else {
            return
        }
        move(to: StorageState(files: state.files, activity: .idle, notice: nil))
    }

    /// The user confirmed: removes the file, then lists again. Once the file is gone the pane says it was removed and no
    /// longer lists it, also when the folder cannot be listed again (third audit ST3): the other files stay as last read.
    package func confirmRemoval() {
        guard case .confirmingRemoval(let file) = state.activity else {
            return
        }
        move(to: StorageState(files: state.files, activity: .removing(file), notice: nil))
        let access = access
        let consent = DestructiveConsent(confirming: .damagedInterfaceState)
        tasks.spawn { [weak self] in
            do throws(DamagedStateFailure) {
                try await access.remove(file, consent: consent)
            } catch {
                self?.finished(.failed(error))
                return
            }
            let removed = StorageNotice.removed(file: file.name)
            do throws(DamagedStateFailure) {
                self?.listed(try await access.damagedFiles(), notice: removed)
            } catch {
                guard let self else {
                    return
                }
                Log.ui.error("the damaged interface data could not be listed again after a removal: \(cases: error)")
                self.listed(self.state.files.filter { $0 != file }, notice: removed)
            }
        }
    }

    /// Shows a fresh listing.
    private func listed(_ files: [DamagedUIFile], notice: StorageNotice?) {
        move(to: StorageState(files: files, activity: .idle, notice: notice))
    }

    /// Returns to idle with `notice`, keeping the list.
    private func finished(_ notice: StorageNotice) {
        move(to: StorageState(files: state.files, activity: .idle, notice: notice))
    }
}
