internal import FabricAccount
internal import FabricE2EE
package import FabricCore
package import FabricRuntime
internal import FabricStore
package import FabricSync
internal import Foundation
internal import os

/// Each account's arrival journal as the event hub reads it (agent access 8.2, 8.4): the account store's
/// `ArrivalJournalRead` through `ProcessAccess`'s readers, whoever owns the account.
package struct ProcessArrivalJournals: ArrivalJournalSource {
    /// The process's accounts.
    private let access: ProcessAccess

    /// Journals over `access`.
    package init(access: ProcessAccess) {
        self.access = access
    }

    /// The journal's epoch and oldest kept sequence.
    package func state(of account: AccountKey) async throws(ToolError) -> ArrivalJournalState {
        try await read(account) { snapshot throws(StoreFailure) in try ArrivalJournalRead.epoch(in: snapshot) }
    }

    /// The settled rows after `seq`, with the watermark they were read up to.
    package func arrivals(of account: AccountKey, after seq: Int64, limit: Int) async throws(ToolError) -> ArrivalPage {
        try await read(account) { snapshot throws(StoreFailure) in
            let watermark = try ArrivalJournalRead.settledWatermark(in: snapshot)
            let rows = try ArrivalJournalRead.rows(after: seq, upTo: watermark, limit: Int64(limit), in: snapshot)
            var arrivals: [JournalArrival] = []
            for row in rows {
                let parts = try row.event.flatMap { event throws(StoreFailure) in try ArrivalEventReading.event(event, account: account, in: snapshot) }
                arrivals.append(JournalArrival(account: account, record: row, facts: ArrivalFacts.of(parts, source: row.source)))
            }
            return ArrivalPage(arrivals: arrivals, watermark: watermark)
        }
    }

    /// The settled watermark now.
    package func watermark(of account: AccountKey) async throws(ToolError) -> Int64 {
        try await read(account) { snapshot throws(StoreFailure) in try ArrivalJournalRead.settledWatermark(in: snapshot) }
    }

    /// Runs `body` on one snapshot of `account`'s store.
    private func read<Value: Sendable>(
        _ account: AccountKey, _ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(ToolError) -> Value {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .accountUnavailable(.storage)
        }
        do {
            return try await readers.read(body).value
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// The account's ignore list (`m.ignored_user_list`) as the event hub applies it (agent access 4.10), read from the
/// account store the interface's timeline reads; a store that cannot be read ignores nobody new.
package struct ProcessIgnoredSenders: IgnoredSenders {
    /// The process's accounts.
    private let access: ProcessAccess

    /// Ignore lists over `access`.
    package init(access: ProcessAccess) {
        self.access = access
    }

    /// The users `account` ignores now.
    package func ignored(on account: AccountKey) async -> Set<UserId> {
        guard case .readers(let readers) = await access.readers(for: account) else {
            return []
        }
        do {
            return Set(try await readers.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.list(in: snapshot) }.value)
        } catch {
            Log.agentAccess.error("an account's ignore list could not be read: \(cases: error)")
            return []
        }
    }
}

/// The store reads an event kind's derivation may make (agent access 8.3): the account it belongs to, and a stored
/// event's readable parts through `ProcessAccess`'s readers, whoever owns the account.
package struct AccountDerivationReads: DerivationReads {
    /// The account the arrival belongs to.
    package let account: AccountKey
    /// The process's accounts.
    private let access: ProcessAccess

    /// The reads of `account` over `access`.
    package init(account: AccountKey, access: ProcessAccess) {
        self.account = account
        self.access = access
    }

    /// The stored event's parts; a store that cannot be read throws `account_unavailable`, so the arrival is derived
    /// again at the next read instead of counting as no kind for good.
    package func event(_ id: EventId) async throws(ToolError) -> ArrivalEventParts? {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .accountUnavailable(.storage)
        }
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try ArrivalEventReading.event(id, account: account, in: snapshot) }.value
        } catch {
            Log.agentAccess.error("an arrival's event could not be read: \(cases: error)")
            throw .accountUnavailable(.storage)
        }
    }

    /// The servers of links to messages of `room`, as Copy Link names them (`PermalinkServers`); none when the store
    /// cannot be read.
    package func linkServers(of room: RoomId) async -> [ServerName] {
        guard case .readers(let readers) = await access.readers(for: account) else {
            return []
        }
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [ServerName] in
                guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                    return []
                }
                return try PermalinkServers.read(of: room, facts: RoomFacts(account: user), in: snapshot)
            }.value
        } catch {
            Log.agentAccess.error("a room's link servers could not be read: \(cases: error)")
            return []
        }
    }

    /// The direct chat with `person` alone that the account joined, as File > New Message finds it (`DirectRooms`,
    /// joined only); a store that cannot be read throws `account_unavailable`.
    package func joinedDirectChat(with person: UserId) async throws(ToolError) -> RoomId? {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .accountUnavailable(.storage)
        }
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> RoomId? in
                guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot),
                    case .existing(let room) = try DirectRooms.existing(with: person, account: user, presence: .joined, in: snapshot)
                else {
                    return nil
                }
                return room
            }.value
        } catch {
            Log.agentAccess.error("an account's direct chats could not be read: \(cases: error)")
            throw .accountUnavailable(.storage)
        }
    }
}

/// Step 2's request recording (agent access 4.3, 4.4 steps 2 and 3, 12.1): the `access_request` row through
/// `AgentStoreRequests`, then the `fab1.a.request` notice that carries the activation token, within the prompt caps
/// of 12.1 on the injected clock: at most 3 notices per client and 10 for all clients in any 24 hours, of which at most
/// 4 for unsigned clients. A capped request is still recorded, so Settings > Agents lists it; no notice is posted while
/// agent access is off (2.7).
package struct NoticedRequests: AccessRequestSink {
    /// The request rows.
    private let requests: AgentStoreRequests
    /// The notices.
    private let notices: any AgentAccessNotices
    /// The prompt caps.
    private let caps: RequestNoticeCaps
    /// Whether agent access is on now.
    private let accessOn: @Sendable () async -> Bool
    /// Tells the app a request row was written (`agentStatusChanged`), so an open Settings window counts it.
    private let recorded: @Sendable () async -> Void

    /// Requests in `requests`, noticed through `notices` on `time` while `accessOn` answers true; `recorded` runs after
    /// each row is written.
    package init(
        requests: AgentStoreRequests, notices: any AgentAccessNotices, time: TimeSource, recorded: @escaping @Sendable () async -> Void = {},
        accessOn: @escaping @Sendable () async -> Bool
    ) {
        self.requests = requests
        self.notices = notices
        self.accessOn = accessOn
        self.recorded = recorded
        caps = RequestNoticeCaps(time: time)
    }

    /// Records `fields`, tells the app, and posts the notice of its activation `token` when the caps allow; a row that
    /// could not be written posts nothing (its notice would open Settings with nothing to allow) and answers false, so
    /// the next call of the client writes it again.
    @discardableResult
    package func record(_ fields: AccessRequestFields, activationToken: [UInt8]) async -> Bool {
        guard await requests.record(fields) else {
            return false
        }
        await recorded()
        guard let token = try? ActivationToken(bytes: activationToken) else {
            Log.agentAccess.fault("a request's activation token was not 16 bytes")
            return true
        }
        let notice = AccessRequestNotice(fields: fields, token: token)
        guard await accessOn() else {
            return true
        }
        guard await caps.admit(notice) else {
            Log.agentAccess.notice("a request notice was held back by the prompt caps")
            return true
        }
        await notices.post(.request(notice))
        return true
    }

    /// Refreshes the client's row; whether a row was there.
    @discardableResult
    package func touch(_ client: ClientKey) async -> Bool {
        await requests.touch(client)
    }

    /// Whether a request is noticed under the agent access `preference` as read: off holds the notice back (2.7); one
    /// that could not be read (nil) notices it, since the row is written and Settings > Agents lists it either way, and
    /// a notice the person can dismiss is better than a program waiting on a request nobody was told of.
    package static func notices(under preference: AgentAccessPreference?) -> Bool {
        preference != .off
    }
}

/// The prompt caps of agent access 12.1 for request notices, counted over the last 24 hours on the continuous clock.
actor RequestNoticeCaps {
    /// The window the caps count in.
    static let window = Duration.seconds(24 * 60 * 60)
    /// Notices per client in the window.
    static let perClient = 3
    /// Notices for all clients in the window.
    static let total = 10
    /// Of which for unsigned clients.
    static let unsigned = 4

    /// The clock.
    private let clock: OpenedClock
    /// Each notice posted in the window: its client, whether it was unsigned, and when.
    private var posted: [PostedNotice] = []

    /// Caps on `time`.
    init(time: TimeSource) {
        clock = OpenedClock.continuous(of: time)
    }

    /// Whether `notice` may be posted now; a notice that may is counted.
    func admit(_ notice: AccessRequestNotice) -> Bool {
        let now = clock.now
        posted.removeAll { $0.at.duration(to: now) >= Self.window }
        let unsigned: Bool
        switch notice.requester {
        case .named: unsigned = false
        case .unsigned: unsigned = true
        }
        guard posted.count < Self.total, posted.filter({ $0.client == notice.client }).count < Self.perClient,
            !unsigned || posted.filter(\.unsigned).count < Self.unsigned
        else {
            return false
        }
        posted.append(PostedNotice(client: notice.client, unsigned: unsigned, at: now))
        return true
    }
}

/// One request notice the caps counted.
private struct PostedNotice: Sendable {
    /// The client.
    let client: ClientKey
    /// Whether its code was unsigned.
    let unsigned: Bool
    /// When it was posted.
    let at: ClockReading
}

extension FileReadPolicy {
    /// The policy of this Mac (agent access 7.7): the user's home folder, Fabric's data root under `paths`, and the
    /// boot volume group's devices (`/` and `/System/Volumes/Data`).
    static func ofThisMac(dataRoot paths: FabricPaths) -> FileReadPolicy {
        let devices = ["/", "/System/Volumes/Data"].compactMap { path -> Int64? in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path), let number = attributes[.systemNumber] as? NSNumber else {
                return nil
            }
            return number.int64Value
        }
        return FileReadPolicy(
            home: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false), dataRoot: paths.root.path(percentEncoded: false),
            bootDevices: Set(devices))
    }
}
