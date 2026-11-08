package import FabricCore
internal import FabricJSON
internal import FabricNotify
package import FabricRuntime
package import FabricStore
internal import FabricSync
internal import FabricWork
internal import os

/// The `fab1.a.sent` notices of agent access (agent access 2.7, 4.2 "Notify me when it sends"): when a message an
/// approved client's call sent reaches the server, the agent posts "Claude Code sent a message in Design", at most one
/// per client and conversation per 10 minutes, whatever background delivery says, while the client's grant on the
/// account has "Notify me when it sends" on and agent access is on.
///
/// A send is registered before its command is submitted (`SendNoticingOperations`), so the commit that finishes it,
/// however soon it comes, is read with the send pending, and marked submitted once its submission returned. Each granted
/// account's change wakeups re-read its pending sends: a send that succeeded posts (or is coalesced into the
/// conversation's notice of the last 10 minutes), one that ended otherwise is dropped, and one still running stays. A
/// send nothing names yet stays while its submission runs: a wakeup can come between the registration and the inbox
/// append, and the send is not over then. Once the submission returned, a send nothing names is gone and is dropped. A
/// read decides with the phase the send had before the read began, so a reading taken before the append never counts as
/// one taken after it. A send registered before an agent restart and finished after it posts nothing: the notice is
/// about what an approved app did just now, and a late one would be stale.
///
/// ```swift
/// let sent = SentNotices(time: time, sends: source, choices: GrantSendNoticeChoices(grants: grants), notices: notices)
/// let operations = SendNoticingOperations(base: source, sends: sent)
/// await sent.follow(grantedAccounts)
/// ```
package actor SentNotices {
    /// How long one conversation's notice of one client covers the sends after it.
    package static let coalescing: Duration = .seconds(600)

    /// The clock whose activity tracks the watches.
    private let time: TimeSource
    /// The continuous clock the coalescing window is measured on.
    private let clock: OpenedClock
    /// What committed data says about each send, and each account's wakeups.
    private let sends: any SendStatusSource
    /// Whether a client's grant asks for the notice, and the client's name.
    private let choices: any SendNoticeChoices
    /// Where the notices go.
    private let notices: any AgentAccessNotices
    /// The watch of each followed account.
    private var watches: [AccountKey: Task<Void, Never>] = [:]
    /// The registered sends not finished yet, by account.
    private var pending: [AccountKey: [CommandID: PendingSend]] = [:]
    /// When each client's notice of each conversation was last posted.
    private var lastPosted: [SentConversation: ClockReading] = [:]

    /// Notices of the sends `sends` reads, asked of `choices`, posted to `notices`, coalesced on `time`.
    package init(time: TimeSource, sends: any SendStatusSource, choices: any SendNoticeChoices, notices: any AgentAccessNotices) {
        self.time = time
        clock = OpenedClock.continuous(of: time)
        self.sends = sends
        self.choices = choices
        self.notices = notices
    }

    /// Registers a send about to be submitted: `command` of `client` on `account`. Its conversation is the one its
    /// reading names once it was sent, so a direct chat created with its first message is noticed in the chat it made.
    package func registered(_ command: CommandID, client: ClientKey, on account: AccountKey) {
        pending[account, default: [:]][command] = PendingSend(client: client, phase: .submitting)
    }

    /// Marks a registered send whose submission returned: the inbox or the store names it from now on, so a later read
    /// that finds it nowhere means it is gone.
    package func submitted(_ command: CommandID, on account: AccountKey) {
        guard let send = pending[account]?[command] else {
            return
        }
        pending[account]?[command] = PendingSend(client: send.client, phase: .submitted)
    }

    /// Forgets a send whose submission failed.
    package func withdrawn(_ command: CommandID, on account: AccountKey) {
        pending[account]?[command] = nil
    }

    /// Follows exactly `accounts` (the granted accounts): a watch starts for each new one and stops for each that left;
    /// the pending sends of an account that left are dropped, since its grant no longer asks for anything.
    package func follow(_ accounts: Set<AccountKey>) {
        for (account, watch) in watches where !accounts.contains(account) {
            watch.cancel()
            watches[account] = nil
            pending[account] = nil
        }
        for account in accounts where watches[account] == nil {
            let changes = sends.changes(of: account)
            watches[account] = time.activity.root("access.sent.watch") { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else {
                        return
                    }
                    await self?.read(account)
                }
            }
        }
    }

    /// Stops every watch.
    package func stop() {
        for watch in watches.values {
            watch.cancel()
        }
        watches = [:]
    }

    /// The sends of `account` still pending, for tests of the bookkeeping.
    package func pendingCount(on account: AccountKey) -> Int {
        pending[account]?.count ?? 0
    }

    /// Reads every pending send of `account` and posts the notices of the ones that succeeded.
    private func read(_ account: AccountKey) async {
        guard watches[account] != nil, let waiting = pending[account], !waiting.isEmpty else {
            return
        }
        for (command, send) in waiting.sorted(by: { $0.key.description < $1.key.description }) {
            let reading: SendReading
            do {
                reading = try await sends.send(command, on: account)
            } catch {
                Log.agentAccess.error("a sent message's status could not be read; its notice waits for the next change")
                continue
            }
            switch (reading, send.phase) {
            case (.pending, _), (.unknown, .submitting):
                continue
            case (.unknown, .submitted), (.ended, _):
                pending[account]?[command] = nil
            case (.sent(let room), _):
                pending[account]?[command] = nil
                await post(send, room: room, on: account)
            }
        }
    }

    /// Posts the notice of `send` in `room` unless its client's grant is silent or the conversation's notice of the last
    /// 10 minutes covers it.
    private func post(_ send: PendingSend, room: SentRoom, on account: AccountKey) async {
        guard case .notify(let name) = await choices.choice(of: send.client, on: account) else {
            return
        }
        let conversation = SentConversation(account: account, client: send.client, room: room.nid)
        let now = clock.now
        if let last = lastPosted[conversation], now < last.advanced(by: Self.coalescing) {
            return
        }
        lastPosted = lastPosted.filter { now < $0.value.advanced(by: Self.coalescing) }
        lastPosted[conversation] = now
        await notices.post(.sent(AccessSentNotice(account: account, client: send.client, clientName: name, room: room.nid, roomName: room.name)))
    }
}

/// A registered send not finished yet.
private struct PendingSend: Sendable {
    /// The client whose call sent it.
    let client: ClientKey
    /// Whether its submission returned.
    let phase: SubmissionPhase
}

/// Where a registered send's submission is: what a reading that finds the command nowhere means.
private enum SubmissionPhase: Sendable {
    /// Registered, its submission not returned yet: the inbox may not hold it, so nothing naming it says nothing.
    case submitting
    /// Its submission returned: the inbox or the store names it, so nothing naming it means it is gone.
    case submitted
}

/// One client's sends in one conversation of one account: the unit the notices coalesce over.
private struct SentConversation: Sendable, Hashable {
    /// The account.
    let account: AccountKey
    /// The client.
    let client: ClientKey
    /// The conversation, by its nid in the account's store.
    let room: RoomNid
}

/// What committed data says about one registered send (agent access 4.2).
package enum SendReading: Sendable, Equatable {
    /// Queued, running or waiting: not finished yet.
    case pending
    /// The server accepted it: the conversation as the notice names it.
    case sent(SentRoom)
    /// It failed or was cancelled, or its success names a room the store does not hold: no notice.
    case ended
    /// Neither the inbox nor the store names it: its submission has not reached the inbox yet, or it is gone.
    case unknown
}

/// The conversation of a sent message as its notice names it: the store's nid (no Matrix identifier reaches the
/// notification database) and the name the interface shows.
package struct SentRoom: Sendable, Equatable {
    /// The room's nid.
    package let nid: RoomNid
    /// The room's display name as user text.
    package let name: UserText

    /// A room from its parts.
    package init(nid: RoomNid, name: UserText) {
        self.nid = nid
        self.name = name
    }
}

/// Where `SentNotices` reads (agent access 4.2): `ProcessOperationsSource` over each account's store and inbox.
package protocol SendStatusSource: Sendable {
    /// What committed data says about send `command` on `account`.
    func send(_ command: CommandID, on account: AccountKey) async throws(StoreFailure) -> SendReading
    /// A wakeup now and at every commit of `account`'s store or inbox.
    func changes(of account: AccountKey) -> TrackedStream<Void>
}

/// Whether a client's sends on an account are noticed (agent access 4.2).
package enum SendNoticeChoice: Sendable, Equatable {
    /// "Notify me when it sends" is on: the client's measured name, escaped and capped.
    case notify(String)
    /// The grant is silent, gone, or agent access is off.
    case silent
}

/// The grant's "Notify me when it sends" for one client and account.
package protocol SendNoticeChoices: Sendable {
    /// The choice of `client`'s grant on `account` now.
    func choice(of client: ClientKey, on account: AccountKey) async -> SendNoticeChoice
}

/// The choices in the verified grant set: a verified grant of the client on the account whose options say `notify`;
/// anything else (agent access off, the anchor unverified, the grant revoked) is silent.
package struct GrantSendNoticeChoices: SendNoticeChoices {
    /// The verified grants.
    private let grants: AgentAccessGrants

    /// Choices from `grants`.
    package init(grants: AgentAccessGrants) {
        self.grants = grants
    }

    /// The verified grant's option and the client's measured name.
    package func choice(of client: ClientKey, on account: AccountKey) async -> SendNoticeChoice {
        guard case .verified(let set) = await grants.current(), let record = set.clients[client],
            let grant = set.grants[client]?.first(where: { $0.account == account }), grant.body.options.sends == .notify
        else {
            return .silent
        }
        return .notify(SheetText.name(record.identity.displayName))
    }
}

/// The command side the gateway submits through, registering every agent message send with `SentNotices` before it
/// is submitted (agent access 4.2): a command of agent-access origin that sends a message, a `sync.sendRoomEvent` whose
/// event is one (`m.room.message`, `m.sticker`), a `sync.openDM` that creates a chat with its first message
/// (`message_person` to someone new, the riskiest send of all) or a `sync.membership` join that carries one
/// (`message_person` accepting the person's invitation), each noticed once that message reached the server.
package struct SendNoticingOperations: OperationsSource {
    /// The production command side.
    private let base: any OperationsSource
    /// The send notices.
    private let sends: SentNotices

    /// `base`, registering sends with `sends`.
    package init(base: any OperationsSource, sends: SentNotices) {
        self.base = base
        self.sends = sends
    }

    /// The command side of `account`, registering its sends.
    package func operations(for account: AccountKey) async throws(ToolError) -> any AccountOperations {
        SendNoticingAccount(base: try await base.operations(for: account), account: account, sends: sends)
    }
}

/// One account's command side, registering its sends.
private struct SendNoticingAccount: AccountOperations {
    /// The account's production command side.
    let base: any AccountOperations
    /// The account.
    let account: AccountKey
    /// The send notices.
    let sends: SentNotices

    /// The message event types whose sends are noticed.
    private static let messageTypes: Set<String> = ["m.room.message", "m.sticker"]

    /// Registers `command` when it is an agent's message send, then submits it and marks it submitted; a failed
    /// submission withdraws it.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        guard let client = Self.messageSender(command) else {
            return try await base.submit(command)
        }
        await sends.registered(command.id, client: client, on: account)
        let receipt: CommandReceipt
        do {
            receipt = try await base.submit(command)
        } catch {
            await sends.withdrawn(command.id, on: account)
            throw error
        }
        await sends.submitted(command.id, on: account)
        return receipt
    }

    /// What committed data says about `id`.
    func operation(_ id: CommandID) async throws(StoreFailure) -> OperationLookupResult {
        try await base.operation(id)
    }

    /// The sender of `event`.
    func sender(of event: EventId, in room: RoomId) async throws(StoreFailure) -> EventSender {
        try await base.sender(of: event, in: room)
    }

    /// A wakeup at every commit.
    func changes() -> TrackedStream<Void> {
        base.changes()
    }

    /// The client whose call made `command` when it is an agent's message send: a message event, or a direct chat
    /// created with its first message.
    private static func messageSender(_ command: Command) -> ClientKey? {
        guard case .agentAccess(let origin) = command.origin, let document = try? JSONDocument.parse(command.payload.encoded()) else {
            return nil
        }
        switch command.kind {
        case SendRoomEventCommand.kind:
            guard let payload = try? SendRoomEventCommand(json: document.root), messageTypes.contains(payload.eventType.rawValue) else {
                return nil
            }
        case OpenDMCommand.kind:
            guard let payload = try? OpenDMCommand(json: document.root), payload.firstMessage != nil else {
                return nil
            }
        case MembershipCommand.kind:
            guard let payload = try? MembershipCommand(json: document.root), payload.firstMessage != nil else {
                return nil
            }
        default:
            return nil
        }
        return origin.client
    }
}

extension ProcessOperationsSource: SendStatusSource {
    /// The send's status: `sent` with the room's nid and display name once it succeeded.
    package func send(_ command: CommandID, on account: AccountKey) async throws(StoreFailure) -> SendReading {
        let record: OperationRecord
        switch try await operation(command, on: account) {
        case .unknown: return .unknown
        case .found(let found): record = found
        }
        switch record.status {
        case .queued, .running, .waiting, .needsUser:
            return .pending
        case .failed, .cancelled:
            return .ended
        case .succeeded(let success):
            guard let room = Self.sentRoom(of: success) else {
                return .ended
            }
            return try await sentRoom(room, on: account)
        }
    }

    /// The conversation a succeeded send's value names, once its message has an event: a sent message's room, or the
    /// chat a direct chat's creation made for its first message; none for a success without a sent message.
    private static func sentRoom(of success: RegisteredSuccess) -> RoomId? {
        guard let document = try? JSONDocument.parse(success.value.encoded()) else {
            return nil
        }
        switch success.kind {
        case OpenDMCommand.kind:
            guard let created = try? DirectChatSuccess(json: document.root), created.event != nil else {
                return nil
            }
            return created.room
        case MembershipCommand.kind:
            guard let joined = try? MembershipSuccess(json: document.root), joined.event != nil else {
                return nil
            }
            return joined.room
        default:
            return (try? RoomEventSuccess(json: document.root))?.room
        }
    }

    /// The nid and display name of `room` on `account`; a room the store does not hold names nothing.
    private func sentRoom(_ room: RoomId, on account: AccountKey) async throws(StoreFailure) -> SendReading {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .sealingKeyUnavailable(.locked)
        }
        return try await readers.read { snapshot throws(StoreFailure) -> SendReading in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return .ended
            }
            let name: UserText
            switch try RoomSummaryRead.summary(of: room, in: snapshot) {
            case .summarised(let summary): name = RoomLabelText.userText(RoomLabel(summary.displayName))
            case .notSummarised: name = UserText(room.rawValue)
            }
            return .sent(SentRoom(nid: nid, name: name))
        }.value
    }
}
