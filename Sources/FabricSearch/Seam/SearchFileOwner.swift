package import FabricCore
package import FabricStore
internal import Synchronization

/// Runs the writer and the history move for as long as this process owns the account.
package final class SearchFileOwner: Sendable {
    private let writerParts = SearchFileWriterParts()
    /// The account's user, whose sends seed the use facts and whose messages count as their own.
    private let user: UserId
    private let analyzer: SearchAnalyzer
    /// The live index once `run` opened it, for sign-out.
    private let live = Mutex<SearchFileLiveIndex?>(nil)

    /// The owner's side for the account of `user`.
    package init(user: UserId, configuration: SearchFileConfiguration) {
        self.user = user
        analyzer = configuration.analyzer
    }

    /// The store stage.
    package var stage: any Projection { writerParts.stage }

    /// Keeps the file current and moves the account into it until the calling task is cancelled: the outbox redone
    /// once, a drain after each store commit and after each checkpoint of the file that made more of it durable (so the
    /// outbox and the eviction hold let go on an idle account too), and the move at its pace, all as tracked tasks of the owner's activity.
    /// The live index follows every replacement of the file, whoever asked for it (this owner, or the reader's damage
    /// sink, `SearchFileHandle.onReplace`), before its next drain or move step; the move begins again on a new file.
    /// The writing connection closes when the task ends.
    package func run(_ work: SearchFileOwnerWork) async {
        let handle = work.handle
        let checkpointed = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let onCheckpoint: @Sendable (Int64) -> Void = { _ in _ = checkpointed.continuation.yield(()) }
        let connection: SearchFileConnection
        do throws(StoreFailure) {
            connection = try handle.writerConnection(onSearchCheckpoint: onCheckpoint)
        } catch {
            return
        }
        let index = writerParts.liveIndex(
            readers: work.readers, file: connection, ownUser: user, plaintext: work.plaintext, analyzer: analyzer, clock: work.clock,
            activity: work.activity)
        let follower = LiveFileFollower(index: index, handle: handle, connection: connection, onCheckpoint: onCheckpoint)
        live.withLock { $0 = index }
        let replaced = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        handle.onReplace { _ in _ = replaced.continuation.yield(()) }
        await Self.recover(index, handle: handle)
        await follower.follow()
        handle.onCatchUp {
            await follower.follow()
            await Self.drain(index, handle: handle)
        }
        let user = user
        await withTrackedDiscardingTaskGroup(in: work.activity) { group in
            group.addTask("searchFile.drains") {
                for await _ in work.commits.wakeups {
                    _ = work.commits.drain()
                    await follower.follow()
                    await Self.drain(index, handle: handle)
                }
            }
            group.addTask("searchFile.checkpoints") {
                for await _ in checkpointed.stream {
                    await follower.follow()
                    await Self.drain(index, handle: handle)
                }
            }
            group.addTask("searchFile.move") {
                await Self.move(follower, work: work, me: user, replaced: replaced.stream)
            }
        }
        handle.onCatchUp(nil)
        live.withLock { $0 = nil }
        await follower.close()
    }

    /// Empties the file and truncates its log at sign-out.
    package func signOut() async {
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

    /// The move of the account's history into the file, until the task is cancelled. Each run moves the current file;
    /// a replacement of the file ends the run (its writer names the old file's salt) and the next run begins on the new
    /// file; a finished move waits for the next replacement.
    static func move(_ follower: LiveFileFollower, work: SearchFileOwnerWork, me: UserId, replaced: TrackedStream<Void>) async {
        while !Task.isCancelled {
            await follower.follow()
            let file = work.handle.file
            let writer = SearchFileMoveWriter(live: follower.index, readers: file.readers, salt: file.identity.salt, store: work.storeState)
            let run = SearchMoveRun(move: SearchMove(readers: work.readers, writer: writer, me: me), world: work.world)
            let end = await withTrackedTaskGroup(in: work.activity, of: MoveEnd.self) { group in
                group.addTask("searchFile.move.run") {
                    do throws(StoreFailure) {
                        return .ran(try await run.run())
                    } catch {
                        return .failed(error)
                    }
                }
                group.addTask("searchFile.move.replaced") {
                    for await _ in replaced where work.handle.file.identity != file.identity {
                        return .replaced
                    }
                    return .stopped
                }
                let first = await group.next() ?? .stopped
                group.cancelAll()
                return first
            }
            switch end {
            case .ran(.cancelled), .stopped:
                return
            case .ran(.finished):
                var waiting = replaced.makeAsyncIterator()
                while work.handle.file.identity == file.identity {
                    guard await waiting.next() != nil else {
                        return
                    }
                }
            case .ran(.damaged):
                _ = try? await work.handle.replace(file.identity, because: .damaged)
            case .failed(let failure):
                await damaged(failure, handle: work.handle, seen: file.identity)
            case .replaced:
                continue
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

/// How one run of the move ended in the owner's loop.
enum MoveEnd: Sendable {
    /// The run returned.
    case ran(SearchMoveRunEnd)
    /// A step failed.
    case failed(StoreFailure)
    /// The file was replaced under it.
    case replaced
    /// The replacements ended (the handle is gone) or the task was cancelled.
    case stopped
}

/// The live index's file, kept on the handle's current file: after a replacement (the handle's identity changed) the
/// live index moves to a writing connection of the new file and the old connection closes. One at a time.
actor LiveFileFollower {
    /// The live index.
    nonisolated let index: SearchFileLiveIndex
    /// The owner's handle.
    private let handle: SearchFileHandle
    /// The connection the live index writes.
    private var connection: SearchFileConnection?
    /// The file it is on.
    private var identity: SearchFileIdentity
    /// Told each new `checkpointedCommit` of the file, for every connection it opens.
    private let onCheckpoint: @Sendable (Int64) -> Void

    /// A follower of `handle` for `index`, now writing `connection`; the connections it opens tell `onCheckpoint`.
    init(index: SearchFileLiveIndex, handle: SearchFileHandle, connection: SearchFileConnection, onCheckpoint: @escaping @Sendable (Int64) -> Void) {
        self.index = index
        self.handle = handle
        self.connection = connection
        self.onCheckpoint = onCheckpoint
        identity = handle.file.identity
    }

    /// Moves the live index onto the handle's current file, if it changed; a new file that cannot be opened now is tried
    /// again at the next call.
    func follow() async {
        let current = handle.file.identity
        guard current != identity else {
            return
        }
        let next: SearchFileConnection
        do throws(StoreFailure) {
            next = try handle.writerConnection(onSearchCheckpoint: onCheckpoint)
        } catch {
            return
        }
        do throws(StoreFailure) {
            _ = try await index.reopen(next)
        } catch {
            await next.close()
            return
        }
        let old = connection
        connection = next
        identity = current
        await old?.close()
    }

    /// Closes the connection.
    func close() async {
        let old = connection
        connection = nil
        await old?.close()
    }
}

package struct SearchFileOwnerWork: Sendable {
    /// The owner's search file.
    package let handle: SearchFileHandle
    /// The account store's readers (the store alone, for planning).
    package let readers: ReaderPool
    /// The account store's writer for the move's completion stamp.
    package let storeState: any SearchFileStateWriting
    /// Decrypted payloads of encrypted messages.
    package let plaintext: any SearchPlaintextSource
    /// The homeserver's receive clock, which bounds document keys.
    package let clock: any SearchReceiveClock
    /// The store's commits, every one (`ChangeFeed.subscribeToEveryCommit`): a tracked wakeup after each, coalesced.
    package let commits: ChangeSubscription
    /// What the move's pace reads, and how it waits.
    package let world: any SearchMoveWorld
    /// The owner's activity, so the work's own tasks are tracked as the owner's (a manual clock sees them idle).
    package let activity: Activity

    /// Work from its parts.
    package init(
        handle: SearchFileHandle, readers: ReaderPool, storeState: any SearchFileStateWriting, plaintext: any SearchPlaintextSource,
        clock: any SearchReceiveClock, commits: ChangeSubscription, world: any SearchMoveWorld, activity: Activity
    ) {
        self.handle = handle
        self.readers = readers
        self.storeState = storeState
        self.plaintext = plaintext
        self.clock = clock
        self.commits = commits
        self.world = world
        self.activity = activity
    }
}
