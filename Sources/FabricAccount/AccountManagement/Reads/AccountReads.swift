package import FabricAPI
package import FabricCore
internal import FabricJSON

/// The reads of account management (EI 3.1, ES 3.1): what Settings and FabricAppRole's `AdminModeration` adapter (the
/// person panel's and member rows' server administration, W14.8) show before the user changes anything, read through
/// the request coordinator under the account's token.
///
/// Changes are intents (`AccountOperation`); these are plain reads, so a failure is the coordinator's typed
/// `NetworkFailure` and nothing is stored: one device of the Sessions view after a rename (`GET /devices/{deviceId}`),
/// the account's email addresses and phone numbers (`GET /account/3pid`), and for a server administrator the
/// moderated user's devices (`GET /admin/whois/{userId}`) and whether that user is locked or suspended
/// (`GET /admin/lock/{userId}`, `GET /admin/suspend/{userId}`), so the adapter offers the switch that changes the
/// current state.
///
/// ```swift
/// let reads = AccountReads(context: context)
/// let locked = try await reads.lock(of: spammer, trace: .random())   // .on or .off
/// ```
package struct AccountReads: Sendable {
    /// The coordinator, the account and its user.
    private let context: OperationContext

    /// Reads for the account of `context`.
    package init(context: OperationContext) {
        self.context = context
    }

    /// One of the account's devices (`GET /devices/{deviceId}`); a device the server does not know is
    /// `.rejected(.notFound, status: 404)`.
    package func device(_ device: DeviceId, trace: TraceID) async throws(NetworkFailure) -> ClientDevice {
        try await context.sender.read(GetDevice(deviceId: device), scope: context.scope, options: options(trace)).value
    }

    /// The email addresses and phone numbers the account holds (`GET /account/3pid`), in the server's order.
    package func contacts(trace: TraceID) async throws(NetworkFailure) -> [AccountContact] {
        let listed = try await context.sender.read(GetAccount3PIDs(), scope: context.scope, options: options(trace)).value.threepids ?? []
        return listed.map(AccountContact.init)
    }

    /// The devices and connections of `user` as the server reports them to an administrator
    /// (`GET /admin/whois/{userId}`); anyone else is refused with the server's code (`M_FORBIDDEN`).
    package func whois(_ user: UserId, trace: TraceID) async throws(NetworkFailure) -> WhoIsReport {
        let answer = try await context.sender.read(GetWhoIs(userId: user), scope: context.scope, options: options(trace)).value
        return WhoIsReport(user: answer.userId ?? user, answer: answer)
    }

    /// Whether `user` is locked (`GET /admin/lock/{userId}`, server administrators only).
    package func lock(of user: UserId, trace: TraceID) async throws(NetworkFailure) -> ModerationSwitch {
        let answer = try await context.sender.read(GetAdminLockUser(userId: user), scope: context.scope, options: options(trace)).value
        return ModerationSwitch(applied: answer.locked)
    }

    /// Whether `user` is suspended (`GET /admin/suspend/{userId}`, server administrators only).
    package func suspension(of user: UserId, trace: TraceID) async throws(NetworkFailure) -> ModerationSwitch {
        let answer = try await context.sender.read(GetAdminSuspendUser(userId: user), scope: context.scope, options: options(trace)).value
        return ModerationSwitch(applied: answer.suspended)
    }

    /// The read options: user-initiated, the caller retries.
    private func options(_ trace: TraceID) -> ReadOptions {
        ReadOptions(base: context.options(trace))
    }
}

/// One email address or phone number of the account (`GET /account/3pid`).
package struct AccountContact: Sendable, Equatable {
    /// `email`, `msisdn`, or a medium this build does not know.
    package let medium: GetAccount3PIDsResponseThreepidsMedium
    /// The address or number as the server stores it.
    package let address: String
    /// When the server validated it.
    package let validatedAt: ServerInstant
    /// When it was added to the account.
    package let addedAt: ServerInstant

    /// The contact of a listed entry.
    init(_ entry: GetAccount3PIDsResponseThreepids) {
        medium = entry.medium
        address = entry.address
        validatedAt = ServerInstant(milliseconds: entry.validatedAt)
        addedAt = ServerInstant(milliseconds: entry.addedAt)
    }
}

/// What `GET /admin/whois/{userId}` reports: the user's devices, each with its sessions' connections.
package struct WhoIsReport: Sendable, Equatable {
    /// The user the server answered for.
    package let user: UserId
    /// The devices: named ones in device ID order, then the sessions the server did not attribute to a device.
    package let devices: [WhoIsDevice]

    /// The report of `answer` about `user`.
    package init(user: UserId, answer: GetWhoIsResponse) {
        self.user = user
        let entries = answer.devices?.entries ?? [:]
        devices = entries.map { key, value in
            WhoIsDevice(
                device: WhoIsDeviceName(key: key), connections: (value.sessions ?? []).flatMap { $0.connections ?? [] }.map(WhoIsConnection.init))
        }
        .sorted { $0.device < $1.device }
    }
}

/// One device of a whois report.
package struct WhoIsDevice: Sendable, Equatable {
    /// Which device the server named.
    package let device: WhoIsDeviceName
    /// Its sessions' connections, in the server's order.
    package let connections: [WhoIsConnection]
}

/// How a whois answer names a device. The specification keys the map by device ID, but a server may key sessions
/// it does not attribute to a device by a text that is not one (tuwunel 1.9.3 reports every session under the
/// empty key): those are shown as sessions without a device to act on.
package enum WhoIsDeviceName: Sendable, Equatable, Comparable {
    /// A device ID.
    case device(DeviceId)
    /// A key that is not a device ID (empty, or holding NUL).
    case unattributed

    /// The name of the map key `key`.
    init(key: JSONKey) {
        switch Result(catching: { () throws(IdentifierError) -> DeviceId in try DeviceId(key.rawValue) }) {
        case .success(let device): self = .device(device)
        case .failure: self = .unattributed
        }
    }

    /// Named devices by ID first, unattributed sessions last.
    package static func < (lhs: WhoIsDeviceName, rhs: WhoIsDeviceName) -> Bool {
        switch (lhs, rhs) {
        case (.device(let left), .device(let right)): left.rawValue < right.rawValue
        case (.device, .unattributed): true
        case (.unattributed, _): false
        }
    }
}

/// One connection of a device's session.
package struct WhoIsConnection: Sendable, Equatable {
    /// The most recent IP address, when the server reports it.
    package let ip: String?
    /// When the connection was last active, when the server reports it.
    package let lastSeen: ServerInstant?
    /// The last user agent, when the server reports it.
    package let userAgent: String?

    /// The connection of a reported entry.
    init(_ entry: GetWhoIsResponseDevicesValueSessionsConnections) {
        ip = entry.ip
        lastSeen = entry.lastSeen.map(ServerInstant.init(milliseconds:))
        userAgent = entry.userAgent
    }
}
