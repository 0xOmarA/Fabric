internal import FabricCore
internal import FabricSearch
internal import FabricSearchEngine
internal import FabricStore
internal import Synchronization

/// The account owner's side of the search file in the wiring (`SearchFileOwner`): the writer's two halves made once
/// (`SearchFileWriterParts`: the store stage and, once the file is open, the live index, sharing one progress), and the
/// owner's work in the writer's order (its author's, 2026-11-18): the outbox redone once, a drain after each store
/// commit, the move at its pace; a damaged or behind file replaced through the handle once for everyone, the live index
/// moved onto the new file, and the move begun again on it.
final class WiredFileOwner: SearchFileOwner {
    /// The writer's halves.
    private let writerParts = SearchFileWriterParts()
    /// The account's user, whose sends seed the use facts and whose messages count as their own.
    private let user: UserId
    /// The process's engines.
    private let engines: SearchFileEngines
    /// The live index once `run` opened it, for sign-out.
    private let live = Mutex<SearchFileLiveIndex?>(nil)

    /// The owner's side for the account of `user`.
    init(user: UserId, engines: SearchFileEngines) {
        self.user = user
        self.engines = engines
    }

    /// The store stage.
    var stage: any Projection { writerParts.stage }

    /// Keeps the file current and moves the account into it until the calling task is cancelled.
    func run(_ work: SearchFileOwnerWork) async {
        let handle = work.handle
        let index: SearchFileLiveIndex
        do throws(StoreFailure) {
            index = writerParts.liveIndex(
                readers: work.readers, file: try handle.writerConnection(), ownUser: user, plaintext: work.plaintext, analyzer: engines.analyzer,
                clock: work.clock)
        } catch {
            return
        }
        live.withLock { $0 = index }
        let replaced = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        handle.onReplace { _ in
            Task { [handle] in
                if let next = try? handle.writerConnection() {
                    _ = try? await index.reopen(next)
                }
                replaced.continuation.yield()
            }
        }
        await Self.recover(index, handle: handle)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in work.commits {
                    await Self.drain(index, handle: handle)
                }
            }
            group.addTask { [user] in
                await Self.move(index, work: work, me: user, replaced: replaced.stream)
            }
            await group.waitForAll()
        }
    }

    /// Empties the file and truncates its log at sign-out.
    func signOut() async {
        guard let index = live.withLock({ $0 }) else {
            return
        }
        _ = try? await index.signOut()
    }

    /// Redoes what a crash left in the outbox; a file the store saw hold more, or a damaged one, is replaced.
    static func recover(_ index: SearchFileLiveIndex, handle: SearchFileHandle) async {
        let seen = handle.file.identity
        do throws(StoreFailure) {
            let recovery = try await index.recover()
            switch recovery.verdict {
            case .consistent: break
            case .rebuild(.fileDamaged): _ = try? await handle.replace(seen, because: .damaged)
            case .rebuild(.fileBehindStore), .rebuild(.fileAheadOfStore): _ = try? await handle.replace(seen, because: .behindTheStore)
            }
        } catch {
            await damaged(error, handle: handle, seen: seen)
        }
    }

    /// One drain of the outbox; a damaged page replaces the file.
    static func drain(_ index: SearchFileLiveIndex, handle: SearchFileHandle) async {
        let seen = handle.file.identity
        do throws(StoreFailure) {
            _ = try await index.drain()
        } catch {
            await damaged(error, handle: handle, seen: seen)
        }
    }

    /// The move of the account's history into the file, begun again on each new file (a finished move waits for the
    /// next replacement), until the task is cancelled.
    static func move(_ index: SearchFileLiveIndex, work: SearchFileOwnerWork, me: UserId, replaced: AsyncStream<Void>) async {
        var replacements = replaced.makeAsyncIterator()
        while !Task.isCancelled {
            let file = work.handle.file
            let writer = SearchFileMoveWriter(live: index, readers: file.readers, salt: file.identity.salt.bytes)
            let run = SearchMoveRun(move: SearchMove(readers: work.readers, writer: writer, me: me), world: work.world)
            let end: SearchMoveRunEnd
            do throws(StoreFailure) {
                end = try await run.run()
            } catch {
                await damaged(error, handle: work.handle, seen: file.identity)
                continue
            }
            switch end {
            case .cancelled:
                return
            case .finished:
                guard await replacements.next() != nil else {
                    return
                }
            case .damaged:
                _ = try? await work.handle.replace(file.identity, because: .damaged)
            }
        }
    }

    /// A failure of the file: a damaged page replaces it; any other is left to the next drain or step.
    static func damaged(_ failure: StoreFailure, handle: SearchFileHandle, seen: SearchFileIdentity) async {
        if case .io(let code) = failure, code == SearchMoveRun.damagedPageCode {
            _ = try? await handle.replace(seen, because: .damaged)
        }
    }
}
