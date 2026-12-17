internal import FabricCore
package import FabricStore
internal import Synchronization

/// The account's search file as its owner holds it (DC 2.8; `docs/research/search-spec-proposal.md#the-search-engine-contract`): what the
/// search side writes and reads it through, and the one place a damaged file is replaced, so the writer, the move and
/// the reader all learn of the new file. The owner builds it at acquisition (`OwnerParts.searchFile`), only when the
/// engine switch chose the search file and it opened; the account runtime hands it out (`AccountRuntime.searchFile`),
/// and the message search reads it through `AccountSearchParts.searchFile`.
///
/// ```swift
/// let connection = try handle.writerConnection()             // the writer's own: transactions, checkpoints
/// let page = try await handle.file.readers.read { snapshot in … } // the store and the file in one snapshot
/// handle.onReplace { file in liveIndex.reopen(file) }
/// _ = try await handle.replace(seen.identity, because: .damaged)  // a page failed its seal
/// ```
package final class SearchFileHandle: Sendable {
    /// One search file: how connections attach it, which file it is, and its readers.
    package struct File: Sendable {
        /// How connections attach it.
        package let attachment: SearchFileAttachment
        /// Its identity (key generation and salt): a replacement draws a new one, so the move starts again.
        package let identity: SearchFileIdentity
        /// Store readers with it attached read-only as `search`, each with the `fabric` tokenizer: one snapshot
        /// reads both files.
        package let readers: ReaderPool

        package init(attachment: SearchFileAttachment, identity: SearchFileIdentity, readers: ReaderPool) {
            self.attachment = attachment
            self.identity = identity
            self.readers = readers
        }
    }

    /// What the handle holds now.
    private struct State {
        /// The current file.
        var file: File
        /// Whether a replacement runs (in its first caller's task).
        var replacing = false
        /// The callers waiting for the running replacement, resumed with its new file or its failure.
        var waiting: [TrackedResumer<File, any Error>] = []
        /// Who is told of each new file.
        var observers: [@Sendable (File) -> Void] = []
        /// What writes into the file every change the store already holds (the owner's drain of the outbox), while the
        /// owner's writer runs.
        var catchUp: (@Sendable () async -> Void)?
        /// Who waits for an owner's writer to register its drain.
        var catchUpWaiters: [TrackedResumer<Void, Never>] = []
    }

    /// What the handle holds now.
    private let state: Mutex<State>
    let recovery = Mutex<RecoveryRanges?>(nil)
    /// Opens the search side's writing connection to a file (`FencedWriter.searchFileConnection`).
    private let connect: @Sendable (SearchFileAttachment, (@Sendable (Int64) -> Void)?) throws(StoreFailure) -> SearchFileConnection
    /// Throws the file away and creates a new one with its readers (`SearchFileOpening.replace`).
    private let renew: @Sendable (SearchFileOpening.Reason) async throws -> File

    /// A handle over `file`; `connect` opens the writer's connections and `renew` replaces the file.
    package init(
        file: File, connect: @escaping @Sendable (SearchFileAttachment, (@Sendable (Int64) -> Void)?) throws(StoreFailure) -> SearchFileConnection,
        renew: @escaping @Sendable (SearchFileOpening.Reason) async throws -> File
    ) {
        state = Mutex(State(file: file))
        self.connect = connect
        self.renew = renew
    }

    /// The current file.
    package var file: File {
        state.withLock { $0.file }
    }

    /// Whether a replacement is running now.
    package var isReplacing: Bool {
        state.withLock { $0.replacing }
    }

    /// The search side's writing connection to the current file (`SearchFileConnection`: `search` attached for
    /// writing, its transactions, its log followed by a checkpointer): the writer's own, to close when it is done with
    /// it or when the file is replaced.
    /// `onSearchCheckpoint` is told each new `checkpointedCommit` of the file, on the checkpointer's queue, so the writer
    /// drains once more when nothing else would; it must return at once.
    package func writerConnection(onSearchCheckpoint: (@Sendable (Int64) -> Void)? = nil) throws(StoreFailure) -> SearchFileConnection {
        try connect(file.attachment, onSearchCheckpoint)
    }

    /// Makes `action` what `catchUp()` runs: the owner's drain of every outbox row the store's commits so far wrote, set
    /// while its writer runs and cleared (nil) when it stops.
    package func onCatchUp(_ action: (@Sendable () async -> Void)?) {
        let waiters = state.withLock { state -> [TrackedResumer<Void, Never>] in
            state.catchUp = action
            guard action != nil else {
                return []
            }
            defer { state.catchUpWaiters = [] }
            return state.catchUpWaiters
        }
        for waiter in waiters {
            _ = waiter.resume(returning: ())
        }
    }

    /// Returns once an owner's writer runs and has registered the drain `catchUp()` runs (at once when it has).
    package func untilCatchesUp() async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.catchUp == nil else {
                    return true
                }
                state.catchUpWaiters.append(resumer)
                return false
            }
            if ready {
                _ = resumer.resume(returning: ())
            }
        }
    }

    /// Returns once the file holds every change the store held when it was called, written by the owner's drain (which
    /// waits for a drain already running); at once when no writer runs. A search awaits it before it reads the file, so
    /// a message the app has received, and shows in its conversation, is never missing from a search because the file
    /// was a moment behind (the lead's decision of 2026-11-23 09:32, row H24 on build 58).
    package func catchUp() async {
        let action = state.withLock { $0.catchUp }
        await action?()
    }

    /// Calls `observer` with each new file once a replacement is done, in the task of the caller that ran it.
    package func onReplace(_ observer: @escaping @Sendable (File) -> Void) {
        state.withLock { $0.observers.append(observer) }
    }

    /// Throws away the file the caller saw (`seen`) and creates a new one, then tells every observer. When the current
    /// file is no longer `seen` (another caller replaced it already), returns the current one instead; while a
    /// replacement runs, waits for it (`TrackedContinuation`). So the writer and the reader meeting the same damage
    /// replace it once. The replacement runs in its first caller's task; a failure reaches every caller waiting for it,
    /// and the next request tries again.
    package func replace(_ seen: SearchFileIdentity, because reason: SearchFileOpening.Reason) async throws -> File {
        let step = state.withLock { state -> ReplaceStep in
            if state.replacing {
                return .wait
            }
            guard state.file.identity == seen else {
                return .current(state.file)
            }
            state.replacing = true
            return .run
        }
        switch step {
        case .current(let file):
            return file
        case .wait:
            return try await TrackedContinuation.wait { (resumer: TrackedResumer<File, any Error>) in
                let done = state.withLock { state -> File? in
                    guard state.replacing else {
                        return state.file
                    }
                    state.waiting.append(resumer)
                    return nil
                }
                if let done {
                    _ = resumer.resume(returning: done)
                }
            }
        case .run:
            let fresh: File
            do {
                fresh = try await renew(reason)
            } catch {
                let waiting = state.withLock { state in
                    state.replacing = false
                    defer { state.waiting = [] }
                    return state.waiting
                }
                for resumer in waiting {
                    _ = resumer.resume(throwing: error)
                }
                throw error
            }
            let (observers, waiting) = state.withLock { state in
                state.file = fresh
                state.replacing = false
                defer { state.waiting = [] }
                return (state.observers, state.waiting)
            }
            for observer in observers {
                observer(fresh)
            }
            for resumer in waiting {
                _ = resumer.resume(returning: fresh)
            }
            return fresh
        }
    }
}

/// What one request to replace the file does.
private enum ReplaceStep {
    /// Runs the replacement.
    case run
    /// Waits for the one running.
    case wait
    /// Returns this file: the one seen was replaced already.
    case current(SearchFileHandle.File)
}
