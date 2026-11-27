package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricRuntime
package import FabricStore
package import FabricWork
internal import Foundation

/// Settings › Accounts' sessions (ES 1.8.11, EI 1.12, 1.34) as `DeviceManaging`: the list is `GET /devices`, a read
/// through the request coordinator, with the devices of the user's retired stores on this Mac marked as old sessions
/// while `retiredSessionsOffered` waits for the user (a revoked device the server no longer lists is added as one); a
/// rename and a sign-out are EI's `account.renameDevice` and `account.deleteDevices` intents, run in the account's
/// owner, a sign-out's interactive authentication asked through the sheet the sessions pane passes in; each listed
/// device carries whether the account cross-signed it under an identity this Mac trusts (`TrustReader`), read from the
/// store, for its row's seal; a rename is read
/// back with `GET /devices/{deviceId}` (`AccountReads.device`, CR-W5-7); and the answer to the old-sessions offer is
/// `edge.deviceManagement`'s `answerOldSessions` command in the account's inbox, whose import records the item.
///
/// What the server allows is the account's `AccountManagementPolicy` (owner decision 15): a sign-out the policy routes
/// to the account page or withholds is never started, so an OAuth server (whose page the pane links instead) is never
/// sent `DELETE /devices/{deviceId}` or `POST /delete_devices` from here (`device_management.yaml`), and the
/// old-sessions removal goes through the same check; the operation itself checks again in the owner before every
/// attempt and sends nothing while the server's kind is unknown. The pane holds a sign-out while the kind is unknown.
///
/// It lives in FabricUI, beside the model it serves, so the test host's `sessions` lines drive the same component the
/// window does (PLAN section 0: capability tests through the production composition).
///
/// ```swift
/// let sessions = SessionsModel(
///     manager: DeviceSessions(
///         device: own, sender: sender, operations: operations, offer: offer, commands: surface.commands, restrictions: surface.owner,
///         permissions: permissions, reads: reads),
///     stages: UIAStageModel(time: time), time: time)
/// ```
nonisolated package struct DeviceSessions: DeviceManaging {
    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The account's operations in its owner, run under tickets so a running sign-out can be given up.
    private let operations: any DepartureRunner
    /// The old sessions of this Mac offered now.
    private let offer: OldSessionsOffer
    /// The account's inbox.
    private let commands: any CommandSubmitter
    /// Which restriction refused an operation, from the account's owner.
    private let restrictions: any RestrictionReading
    /// What the account's server allows.
    private let permissions: ServerAccountPermissions
    /// The account's reads (the rename's read-back).
    private let reads: AccountReads
    /// The account's reader pool, for the devices' trust.
    private let readers: ReaderPool

    /// The sessions of `device`'s account, listed through `sender` with `offer`'s old sessions, changed through
    /// `operations` where `permissions` allow it, read back through `reads`, answered through `commands`, a restriction
    /// that refuses an operation named by `restrictions`, each device's trust read through `readers`.
    package init(
        device: OwnDevice, sender: any RequestSender, operations: any DepartureRunner, offer: OldSessionsOffer, commands: any CommandSubmitter,
        restrictions: any RestrictionReading, permissions: ServerAccountPermissions, reads: AccountReads, readers: ReaderPool
    ) {
        self.device = device
        self.sender = sender
        self.operations = operations
        self.offer = offer
        self.commands = commands
        self.restrictions = restrictions
        self.permissions = permissions
        self.reads = reads
        self.readers = readers
    }

    /// The account's policy over its stored server facts, a fact the store lacks read from the server once.
    package func policy() async -> AccountManagementPolicy {
        await permissions.policy(trace: TraceID.random())
    }

    /// The account's sessions, this device first, then the most recently seen, with the old sessions of this Mac marked.
    package func list() async -> DeviceListing {
        let old = await offer.devices()
        do throws(NetworkFailure) {
            let response = try await sender.read(
                GetDevices(), scope: .account(device.account), options: ReadOptions(base: SendOptions(trace: .random())))
            return .listed(await verified(Self.sessions(of: response.value.devices ?? [], current: device.device, old: old)))
        } catch {
            return .failed(ConnectionNotice(error))
        }
    }

    /// `sessions`, each marked verified when the account cross-signed it under an identity this Mac trusts; a store that
    /// cannot be read marks none, so a seal shows only for what was read.
    private func verified(_ sessions: [DeviceSession]) async -> [DeviceSession] {
        let reader = TrustReader(device: device)
        let user = device.user
        let ids = sessions.map(\.id)
        let trusted: Set<DeviceId>
        do {
            trusted = try await readers.read { snapshot throws(StoreFailure) -> Set<DeviceId> in
                var trusted = Set<DeviceId>()
                for id in ids {
                    if try reader.deviceTrust(of: user, device: id, in: snapshot) == .verified {
                        trusted.insert(id)
                    }
                }
                return trusted
            }.value
        } catch {
            Log.ui.error("the devices' trust could not be read: \(cases: error)")
            trusted = []
        }
        return sessions.map { $0.verified(trusted.contains($0.id)) }
    }

    /// The pane's sessions of the server's `devices` and the old sessions `old`: this device first, then the most recently
    /// seen, then the old sessions the server no longer lists.
    static func sessions(of devices: [ClientDevice], current: DeviceId, old: [DeviceId]) -> [DeviceSession] {
        /// The server's devices, this one first, then by last activity.
        let listed = devices.map { listed in
            DeviceSession(
                id: listed.deviceId, name: listed.displayName.map(UserText.init),
                lastSeen: listed.lastSeenTs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }, isCurrent: listed.deviceId == current,
                origin: old.contains(listed.deviceId) ? .oldSessionOfThisMac(serverListsIt: true) : .listed)
        }
        .sorted { first, second in
            if first.isCurrent != second.isCurrent {
                return first.isCurrent
            }
            return (first.lastSeen ?? .distantPast) > (second.lastSeen ?? .distantPast)
        }
        /// The old sessions the server no longer lists.
        let unlisted = old.filter { id in !devices.contains { $0.deviceId == id } }.map { id in
            DeviceSession(id: id, name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: false))
        }
        return listed + unlisted
    }

    /// Renames `device` (`account.renameDevice`, which needs no authentication).
    package func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome {
        await outcome(of: await operations.run(RenameDeviceOperation(device: device, name: name), responder: NoAuthentication()))
    }

    /// `device` as the server holds it now (`GET /devices/{deviceId}`); unread when the read fails.
    package func readBack(_ device: DeviceId) async -> DeviceReading {
        do throws(NetworkFailure) {
            return DeviceReading(try await reads.device(device, trace: TraceID.random()))
        } catch {
            return .unread
        }
    }

    /// Signs `devices` out (`account.deleteDevices`), answering its authentication through `responder`, unless the
    /// server is known to refer them to its account page or to offer no sign-out (an OAuth server); a device the server
    /// already removed counts as removed (EI 1.12, T9). While the server's kind cannot be read here the operation goes to
    /// the owner, whose send step withholds the request until the facts decide it (`ServerAccountPermissions.check`), so
    /// nothing reaches a deletion endpoint of an OAuth server either way. A server that accepted the sign-out but still
    /// lists a device in its read-back is not asked again (`TerminalReason.notConfirmed`): `stillListed`.
    package func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome {
        await signOut(devices, ticket: OperationTicket.random(), responder: responder)
    }

    /// `signOut(_:responder:)` as the operation `ticket` names. A run whose task is cancelled while its operation waits at
    /// its password prompt or behind another account operation gives it up (nothing it sent can have taken effect), so
    /// no operation nobody follows holds the account-security lane (the fourth audit's A5).
    package func signOut(_ devices: [DeviceId], ticket: OperationTicket, responder: any UIAResponder) async -> DeviceManagementOutcome {
        let policy = await policy()
        if let withheld = devices.lazy.map(policy.deviceSignOut(of:)).first(where: { $0 != .native && $0 != .unknown }) {
            return .notOffered(withheld)
        }
        var end = await operations.run(DeleteDevicesOperation(devices: devices), ticket: ticket, responder: responder, progress: { _ in }).end
        if case .interrupted(.held(let place)) = end, place != .notWritten, await operations.withdraw(ticket) == .removed {
            end = .ended(.cancelled)
        }
        if case .ended(.failed(.notConfirmed, _)) = end {
            return .stillListed
        }
        return await outcome(of: end)
    }

    /// Gives up the sign-out `ticket` names while nothing it sent can have taken effect (IntentControl's withdraw).
    package func stopSignOut(_ ticket: OperationTicket) async -> OperationWithdrawal {
        await operations.withdraw(ticket)
    }

    /// Writes `edge.deviceManagement`'s `answerOldSessions` to the account's inbox; its import records the item.
    package func answerOldSessions(_ answer: OldSessionsAnswer) async -> DeviceManagementOutcome {
        do {
            _ = try await commands.submit(try Command(DeviceManagementCommand.answerOldSessions(answer), lane: .independent, origin: .ui))
            return .done
        } catch {
            return .failed(.internalFault)
        }
    }

    /// The pane's outcome of an operation's end: one a lock or suspension refused (parked `accountRestricted`, which
    /// `OwnerOperations` removed so the account-security lane is free) names the restriction the account's owner
    /// learned (CR-W12-72).
    func outcome(of end: OwnerOperationEnd) async -> DeviceManagementOutcome {
        switch end {
        case .ended(.succeeded): .done
        case .ended(.cancelled), .interrupted(.held(.notWritten)): .cancelledByUser
        case .interrupted: .unanswered
        case .ended(.failed(let reason, _)): .failed(ConnectionNotice(reason))
        case .ended(.parked(.accountRestricted)): .failed(.accountRestricted(await restrictions.currentRestriction()))
        case .ended(.parked): .failed(.sessionNeedsAttention)
        case .ended(.authenticationUnavailable(let impasse)): .failed(.authenticationUnavailable(impasse))
        case .notOwned, .storeUnreadable: .failed(.internalFault)
        }
    }
}

/// The responder of an operation that never asks: a rename authenticates with the access token alone.
nonisolated private struct NoAuthentication: UIAResponder {
    /// Cancels: a stage asked of an access-token operation is a server's mistake, never something to answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}

/// The pane's notice of a failed account operation.
nonisolated extension ConnectionNotice {
    /// What a failed intent's terminal reason tells the user: the server's refusal keeps its code, and a request the
    /// server's facts withheld before it was sent reads as the refusal the server would have given (`M_FORBIDDEN`); the
    /// panes read `AccountManagementPolicy` so they do not offer it.
    package init(_ reason: TerminalReason) {
        switch reason {
        case .rejected(let code): self = .refused(MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code))
        case .notPermittedByServer: self = .refused(.forbidden)
        case .gaveUp: self = .noAnswer
        case .cancelled: self = .cancelled
        case .localFault, .concurrentEditing, .preconditionFailed, .notConfirmed: self = .internalFault
        }
    }
}

/// The reading of a device the server answered with.
nonisolated extension DeviceReading {
    /// The server's name and last activity of `device`.
    init(_ device: ClientDevice) {
        self = .read(name: device.displayName.map(UserText.init), lastSeen: device.lastSeenTs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) })
    }
}
