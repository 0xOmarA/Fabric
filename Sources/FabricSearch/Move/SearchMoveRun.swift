package import FabricCore
package import FabricStore

/// The move as the account's owner runs it (`docs/research/search-spec-proposal.md#the-search-engine-contract`): step after step at the pace
/// `SearchMovePace` sets, the conversations the person has open first, until every conversation is moved, the file is
/// damaged, or the task is cancelled (a quit, the lease's end, a sign-out). It runs on the caller's task, never the
/// main actor, and holds nothing between steps: the next run starts from what the file says.
///
/// ```swift
/// let end = try await SearchMoveRun(move: move, world: ownerWorld).run()
/// ```
package struct SearchMoveRun: Sendable {
    /// The steps.
    let move: SearchMove
    /// What the pace reads, and how the run waits.
    let world: any SearchMoveWorld

    /// A run of `move` in `world`.
    package init(move: SearchMove, world: any SearchMoveWorld) {
        self.move = move
        self.world = world
    }

    /// Runs until the move ends, the file is damaged or the task is cancelled.
    package func run() async throws(StoreFailure) -> SearchMoveRunEnd {
        var rested = true
        while !Task.isCancelled {
            switch SearchMovePace.next(await world.conditions(), rested: rested) {
            case .held:
                await world.conditionsChange()
                continue
            case .after(let wait):
                await world.sleep(for: wait)
                rested = true
                continue
            case .now:
                rested = false
            }
            if Task.isCancelled {
                break
            }
            let step: SearchMoveStep
            do throws(StoreFailure) {
                step = try await move.step(first: await world.openConversations())
            } catch {
                if case .io(let code) = error, code == Self.damagedPageCode {
                    return .damaged
                }
                throw error
            }
            if case .finished = step {
                return .finished
            }
            if case .waitingForCheckpoint = step {
                await world.sleep(for: SearchMovePace.onBattery)
                rested = true
            }
        }
        return .cancelled
    }

    /// The code a page of the sealed file that fails its seal reports (`SQLITE_IOERR_DATA`).
    package static let damagedPageCode: Int32 = 8202
}

/// How a run ended.
package enum SearchMoveRunEnd: Sendable, Equatable {
    /// Every conversation is moved.
    case finished
    /// A page of the file failed its seal: the caller discards the file and starts a new one, which the next run moves
    /// from its first transaction.
    case damaged
    /// The task was cancelled; the next run continues from the file.
    case cancelled
}

/// What a run reads of the world and how it waits: the owner's power, attention and searches in the app, a test's
/// script and manual clock in a test.
package protocol SearchMoveWorld: Sendable {
    /// The conditions now.
    func conditions() async -> SearchMoveConditions
    /// Returns once the conditions may have changed (power, Low Power Mode, a search ended).
    func conditionsChange() async
    /// Waits `duration` on the world's clock.
    func sleep(for duration: Duration) async
    /// The conversations the person has open, the shown one first.
    func openConversations() async -> [RoomId]
}
