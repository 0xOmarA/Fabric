package import FabricE2EE
package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricWork
internal import Foundation
package import FabricUI

/// Settings › Accounts' sessions (ES 1.8.11, EI 1.34) as FabricUI's `DeviceManaging`: the list is `GET /devices`, a
/// read through the request coordinator; a rename and a sign-out are EI's `account.renameDevice` and
/// `account.deleteDevices` intents, run in the account's owner, and a sign-out's interactive authentication is asked
/// through the sheet the sessions pane passes in.
///
/// ```swift
/// let sessions = SessionsModel(manager: DeviceSessions(device: own, sender: sender, operations: operations), stages: UIAStageModel())
/// ```
nonisolated package struct DeviceSessions: DeviceManaging {
    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The account's operations in its owner.
    private let operations: OwnerOperations

    /// The sessions of `device`'s account, listed through `sender`, changed through `operations`.
    package init(device: OwnDevice, sender: any RequestSender, operations: OwnerOperations) {
        self.device = device
        self.sender = sender
        self.operations = operations
    }

    /// The account's sessions, this device first, then the most recently seen.
    package func list() async -> FabricUI.DeviceListing {
        do throws(NetworkFailure) {
            let response = try await sender.read(
                GetDevices(), scope: .account(device.account), options: ReadOptions(base: SendOptions(trace: .random())))
            return .listed(Self.sessions(of: response.value.devices ?? [], current: device.device))
        } catch {
            return .failed(ConnectionNotice(error))
        }
    }

    /// The pane's sessions of the server's `devices`: this device first, then the most recently seen.
    static func sessions(of devices: [ClientDevice], current: DeviceId) -> [DeviceSession] {
        devices.map { device in
            DeviceSession(
                id: device.deviceId, name: device.displayName.map(UserText.init),
                lastSeen: device.lastSeenTs.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }, isCurrent: device.deviceId == current)
        }
        .sorted { first, second in
            if first.isCurrent != second.isCurrent {
                return first.isCurrent
            }
            return (first.lastSeen ?? .distantPast) > (second.lastSeen ?? .distantPast)
        }
    }

    /// Renames `device` (`account.renameDevice`, which needs no authentication).
    package func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome {
        Self.outcome(of: await operations.run(RenameDeviceOperation(device: device, name: name), responder: NoAuthentication()))
    }

    /// Signs `devices` out (`account.deleteDevices`), answering its authentication through `responder`.
    package func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome {
        Self.outcome(of: await operations.run(DeleteDevicesOperation(devices: devices), responder: responder))
    }

    /// The pane's outcome of an operation's end.
    static func outcome(of end: OwnerOperationEnd) -> DeviceManagementOutcome {
        switch end {
        case .ended(.succeeded): .done
        case .ended(.cancelled), .interrupted: .cancelledByUser
        case .ended(.failed(let reason)): .failed(ConnectionNotice(reason))
        case .ended(.parked): .failed(.sessionNeedsAttention)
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
    init(_ reason: TerminalReason) {
        switch reason {
        case .rejected(let code): self = .refused(MatrixErrorKind.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code))
        case .notPermittedByServer: self = .refused(.forbidden)
        case .gaveUp: self = .noAnswer
        case .cancelled: self = .cancelled
        case .localFault, .concurrentEditing, .preconditionFailed: self = .internalFault
        }
    }
}
