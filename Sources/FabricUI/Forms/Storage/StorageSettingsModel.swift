package import FabricCore
package import FabricPresentation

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
    /// No answer in time: the listing or the named file's recovery took longer than its limit (third audit ST4).
    case timedOut(StorageWait)
}

/// What took longer than its limit.
nonisolated package enum StorageWait: Sendable, Equatable {
    /// Looking for the kept files.
    case listing
    /// Recovering the drafts of the named file; it may still finish.
    case recovering(file: String)
}

/// How one listing of the kept files ended.
nonisolated enum StorageListing: Sendable, Equatable {
    /// The files.
    case listed([DamagedUIFile])
    /// The folder could not be read.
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

    /// Whether the last listing failed or took too long: the pane shows the failure with Try Again in place of the list,
    /// never "nothing kept" (C-272).
    package var listingFailed: Bool {
        notice == .failed(.cannotList) || notice == .timedOut(.listing)
    }

    /// A state of its parts.
    package init(files: [DamagedUIFile], activity: StorageActivity, notice: StorageNotice?) {
        self.files = files
        self.activity = activity
        self.notice = notice
    }
}

/// The model behind Settings → Storage → damaged interface data (ES 1.8.14, attack R1-IC-15): lists the kept
/// `ui.sqlite.corrupt-<n>` files, recovers their drafts and removes them on explicit confirmation. The listing and a
/// recovery each have a limit (EI E7: no pane waits forever); past it the pane says so and takes presses again.
///
/// Nothing here can change a behaviour setting: whether background delivery runs lives in the registry, never in the
/// UI database, so a damaged UI database changes drafts and layout and nothing else. Recovery reads the file read-only
/// and keeps it, so it can be repeated; removal is its own two-step flow, and its confirmation is the one place the
/// `DestructiveConsent` for damaged interface state is constructed (this file is on `scripts/consent-allowlist.txt`).
///
/// ```swift
/// let storage = StorageSettingsModel(access: access, drafts: composerStore, time: time)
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
    /// Bounds the listing.
    private let listings: AttemptRunner<StorageListing>
    /// Bounds a recovery.
    private let recoveries: AttemptRunner<StorageNotice>
    /// The damaged file whose controls have keyboard focus.
    package let focusedFile = ObservedValue<String?>(nil)

    /// How long looking for the kept files may take before the pane says so.
    package static let listLimit = Duration.seconds(30)
    /// How long recovering one file's drafts may take before the pane says so.
    package static let recoveryLimit = Duration.seconds(120)

    /// A pane over `access`, restoring drafts through `drafts`, its limits measured on `time`.
    package init(access: any DamagedUIStateAccess, drafts: any DraftRestoring, time: TimeSource) {
        self.access = access
        self.drafts = drafts
        listings = AttemptRunner(time: time)
        recoveries = AttemptRunner(time: time)
        super.init(StorageState(files: [], activity: .loading, notice: nil))
        settles(on: tasks)
        settles(on: listings)
        settles(on: recoveries)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count + listings.runningTasks + recoveries.runningTasks
    }

    /// Lists the kept files; past `listLimit` the pane says so. A list asked for again (Try Again, or Storage opened
    /// again after a failed list) shows its progress in place of the failure.
    package func load() {
        guard state.activity == .idle || state.activity == .loading else {
            return
        }
        if state.activity != .loading {
            move(to: StorageState(files: state.files, activity: .loading, notice: nil))
        }
        let access = access
        listings.start(limit: Self.listLimit) { () async -> StorageListing in
            do throws(DamagedStateFailure) {
                return .listed(try await access.damagedFiles())
            } catch {
                return .failed(error)
            }
        } ended: { [weak self] end in
            switch end {
            case .finished(.listed(let files)): self?.listed(files, notice: nil)
            case .finished(.failed(let failure)): self?.listed([], notice: .failed(failure))
            case .timedOut: self?.listed([], notice: .timedOut(.listing))
            }
        }
    }

    /// Lists again when the last listing failed: Storage opened again is the way back the pane offers.
    package func reloadIfListingFailed() {
        if state.activity == .idle, state.listingFailed {
            load()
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
        recoveries.start(limit: Self.recoveryLimit) { () async -> StorageNotice in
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
                return .recovered(file: file.name, report)
            } catch {
                return .failed(error)
            }
        } ended: { [weak self] end in
            switch end {
            case .finished(let notice): self?.finished(notice)
            case .timedOut: self?.finished(.timedOut(.recovering(file: file.name)))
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
