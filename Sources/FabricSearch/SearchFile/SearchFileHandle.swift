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

        /// A file from its parts.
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
        /// The replacement running, if any; a second caller waits for it instead of replacing again.
        var replacing: Task<File, any Error>?
        /// Who is told of each new file.
        var observers: [@Sendable (File) -> Void] = []
    }

    /// What the handle holds now.
    private let state: Mutex<State>
    /// Opens the search side's writing connection to a file (`FencedWriter.searchFileConnection`).
    private let connect: @Sendable (SearchFileAttachment) throws(StoreFailure) -> SearchFileConnection
    /// Throws the file away and creates a new one with its readers (`SearchFileOpening.replace`).
    private let renew: @Sendable (SearchFileOpening.Reason) async throws -> File

    /// A handle over `file`; `connect` opens the writer's connections and `renew` replaces the file.
    package init(
        file: File, connect: @escaping @Sendable (SearchFileAttachment) throws(StoreFailure) -> SearchFileConnection,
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

    /// The search side's writing connection to the current file (`SearchFileConnection`: `search` attached for
    /// writing, its transactions, its log followed by a checkpointer): the writer's own, to close when it is done with
    /// it or when the file is replaced.
    package func writerConnection() throws(StoreFailure) -> SearchFileConnection {
        try connect(file.attachment)
    }

    /// Calls `observer` with each new file once a replacement is done, on the replacing task.
    package func onReplace(_ observer: @escaping @Sendable (File) -> Void) {
        state.withLock { $0.observers.append(observer) }
    }

    /// Throws away the file the caller saw (`seen`) and creates a new one, then tells every observer. When the current
    /// file is no longer `seen` (another caller replaced it already), returns the current one instead; while a
    /// replacement runs, waits for it. So the writer and the reader meeting the same damage replace it once.
    package func replace(_ seen: SearchFileIdentity, because reason: SearchFileOpening.Reason) async throws -> File {
        let renew = renew
        let task = state.withLock { state -> Task<File, any Error>? in
            if let running = state.replacing {
                return running
            }
            guard state.file.identity == seen else {
                return nil
            }
            let task = Task { [self] () async throws -> File in
                do {
                    let fresh = try await renew(reason)
                    let observers = self.state.withLock { state in
                        state.file = fresh
                        state.replacing = nil
                        return state.observers
                    }
                    for observer in observers {
                        observer(fresh)
                    }
                    return fresh
                } catch {
                    self.state.withLock { $0.replacing = nil }
                    throw error
                }
            }
            state.replacing = task
            return task
        }
        guard let task else {
            return file
        }
        return try await task.value
    }
}
