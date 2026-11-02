package import FabricCore
internal import FabricNet
internal import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// Room Settings' upgrade (`POST /rooms/{roomId}/upgrade`, DC 9.8; the A31 repairs R039 and R057): the room's
/// `RoomUpgradePlan` from the store and the server's stored capabilities, and the submission of the plan's
/// `sync.roomAdmin` upgrade on the independent lane, refused before queueing when the plan refuses it, then followed
/// until the server answered.
///
/// ```swift
/// guard case .plan(let plan) = await admin.upgrader.plan(of: room) else { return }
/// let outcome = await admin.upgrader.upgrade(plan, to: .serverDefault, creators: .carried)
/// ```
nonisolated package struct RoomUpgrader: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// Follows the upgrade's intent.
    private let follower: IntentFollower

    /// The upgrades of the account of `user`, read through `readers`, submitted through `commands` and followed on `feed`.
    package init(user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter) {
        self.user = user
        self.readers = readers
        self.commands = commands
        follower = IntentFollower(readers: readers, feed: feed)
    }

    /// The upgrade plan of `room`, read in one snapshot with the server's stored capabilities; unknown when the store
    /// cannot be read.
    package func plan(of room: RoomId) async -> RoomUpgradePlanReading {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                let capabilities = try ServerFactsRecord.read(in: snapshot).values.capabilities
                return try RoomUpgradePlan.read(room, account: user, capabilities: capabilities, in: snapshot)
            }.value
        } catch {
            Log.ui.error("a room's upgrade plan could not be read: \(String(describing: error), privacy: .public)")
            return .unknown(.roomVersion)
        }
    }

    /// Upgrades `plan`'s room to `target` with `creators`: refused before anything is queued when the plan refuses it,
    /// otherwise submitted and answered once the server answered, with the replacement room it named.
    package func upgrade(_ plan: RoomUpgradePlan, to target: UpgradeTarget, creators: UpgradeCreators) async -> RoomUpgradeOutcome {
        let command: RoomAdminCommand
        do {
            command = try plan.command(to: target, creators: creators)
        } catch {
            return .refused(error)
        }
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(try RoomCommands.command(command, lane: .independent))
        } catch {
            Log.ui.error("an upgrade could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
        let intent = IntentID(receipt.id)
        switch await follower.end(of: intent, shownBy: IntentStateOnly()) {
        case .accepted: return await replacement(of: intent).map(RoomUpgradeOutcome.upgraded) ?? .failed(.storage)
        case .failed(let failure): return .failed(failure)
        case .withdrawn, .stoppedWaiting: return .failed(.connection(.cancelled))
        }
    }

    /// The replacement room the upgrade intent `intent` keeps once the server answered; nil when its row does not name
    /// one or the store cannot be read.
    private func replacement(of intent: IntentID) async -> RoomId? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> RoomId? in
                guard case .found(let payload) = try IntentRecords.payload(of: intent, as: RoomAdminKind.self, in: snapshot) else {
                    return nil
                }
                switch payload.stage {
                case .upgraded(let room), .replacedByOther(let room): return room
                case .requested: return nil
                }
            }.value
        } catch {
            Log.ui.error("an upgrade's replacement could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// How an upgrade ended.
nonisolated package enum RoomUpgradeOutcome: Sendable, Equatable {
    /// The server replaced the room with this one.
    case upgraded(RoomId)
    /// The plan refused it; nothing was queued.
    case refused(UpgradeRefusal)
    /// The server refused it, or it could not be recorded or followed.
    case failed(RoomAdminFailure)
}
