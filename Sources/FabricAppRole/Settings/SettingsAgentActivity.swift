package import FabricCore
package import FabricAccount
package import FabricRuntime
internal import FabricStore
internal import FabricJSON
internal import FabricStrings
package import FabricUI
internal import Foundation
internal import os

/// Which page of the activity log the activity sheet asks for (AA 11, DESIGN.md 3.24.13).
nonisolated package struct AgentActivityRequest: Sendable, Hashable {
    /// The app shown, by its key (`AgentAppRow.id`); `nil` for every app.
    package let filter: String?
    /// The page holds rows older than this seq; `Int64.max` for the newest page.
    package let before: Int64

    /// A request of its parts.
    package init(filter: String?, before: Int64) {
        self.filter = filter
        self.before = before
    }
}

/// One page of the activity log as the sheet shows it.
nonisolated package struct AgentActivityPage: Sendable, Hashable {
    /// The rows, newest first.
    package let entries: [AgentActivityEntry]
    /// Whether older rows remain.
    package let more: Bool
    /// The apps the sheet's pop-up offers: the apps the person decided on, by name.
    package let apps: [AgentActivityApp]

    /// A page of activity rows and their available app filters.
    package init(entries: [AgentActivityEntry], more: Bool, apps: [AgentActivityApp]) {
        self.entries = entries
        self.more = more
        self.apps = apps
    }
}

/// The activity log of Settings › Agents (AA 11, 16): reads `access_activity` in `agent.sqlite` newest first, a page at a
/// time, and turns each row into words at display time: the app's measured name from the registry or a waiting
/// request, the account's user ID, the action and result in Fabric's own words, and the conversation's name from the
/// account's store, opened from the row's sealed detail under the account's key. The log holds references only and
/// this reader copies no message text, so the sheet never shows one; a row whose detail cannot be opened shows no
/// conversation.
///
/// ```swift
/// let page = await reader.page(AgentActivityRequest(filter: nil, before: .max), accounts: listed)
/// ```
nonisolated package struct AgentActivityReader: Sendable {
    /// How many rows a page holds.
    package static let pageSize = 50

    /// `agent.sqlite`.
    let agentStore: AgentStatusStore
    /// The data root, whose registry names the decided apps.
    let paths: FabricPaths
    /// The accounts' sealing keys, which open each row's detail and verify the waiting requests.
    let sealing: any AccountSealingSource
    /// The name the room list shows for a conversation of an account, `nil` when the account's store cannot say.
    let conversationName: @Sendable (AccountKey, RoomId) async -> String?
    /// The file name a message of an account names now, `nil` when the account's store cannot say (the message is gone,
    /// deleted or unreadable): a media read's row shows it, read at display time, never from the log (AA 9, 11).
    let attachmentName: @Sendable (AccountKey, EventId) async -> UserText?

    /// A reader of its parts.
    package init(
        agentStore: AgentStatusStore, paths: FabricPaths, sealing: any AccountSealingSource,
        attachmentName: @escaping @Sendable (AccountKey, EventId) async -> UserText? = { _, _ in nil },
        conversationName: @escaping @Sendable (AccountKey, RoomId) async -> String?
    ) {
        self.agentStore = agentStore
        self.paths = paths
        self.sealing = sealing
        self.attachmentName = attachmentName
        self.conversationName = conversationName
    }

    /// The page `request` names for the signed-in `accounts`; `nil` when the log cannot be read.
    package func page(_ request: AgentActivityRequest, accounts: [RegisteredAccount]) async -> AgentActivityPage? {
        let client: ClientKey?
        if let filter = request.filter {
            guard let bytes = GrantHex.bytes(of: filter), let key = try? ClientKey(bytes: bytes) else {
                return nil
            }
            client = key
        } else {
            client = nil
        }
        let rows: [StoredActivity]
        do throws(StoreFailure) {
            rows = try await agentStore.activity(before: request.before, client: client, limit: Self.pageSize + 1)
        } catch {
            Log.ui.error("the agent activity could not be read: \(cases: error)")
            return nil
        }
        let names = await appNames(accounts: accounts)
        let users = AgentAppsReader.names(of: accounts)
        let titles = await toolTitles()
        var entries: [AgentActivityEntry] = []
        for row in rows.prefix(Self.pageSize) {
            entries.append(await entry(of: row, apps: names.all, appsRead: names.read, users: users, titles: titles))
        }
        let apps = names.decided.map { AgentActivityApp(id: $0.key, name: $0.value) }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        return AgentActivityPage(entries: entries, more: rows.count > Self.pageSize, apps: apps)
    }

    /// Each tool's title by its wire name, from the catalog summary the running agent published; none before an agent
    /// of this build published one or when it cannot be read.
    func toolTitles() async -> [String: String] {
        do throws(StoreFailure) {
            guard case .published(let summary) = try await agentStore.catalogSummary() else {
                return [:]
            }
            return Dictionary(summary.tools.map { ($0.name, $0.title) }, uniquingKeysWith: { first, _ in first })
        } catch {
            Log.ui.error("the agent catalog summary could not be read for the activity log: \(cases: error)")
            return [:]
        }
    }

    /// One row in words. An app whose name is not in `apps` is a removed app only when `appsRead` says every source of
    /// names was read; otherwise, and for a sealed detail that could not be opened, the row says it could not read it,
    /// never that the app was removed or that no conversation was involved.
    func entry(
        of row: StoredActivity, apps: [ClientKey: String], appsRead: Bool, users: [AccountKey: String], titles: [String: String]
    ) async -> AgentActivityEntry {
        if row.outcome == .historyReset {
            return .reset(id: row.seq)
        }
        let app: String
        switch (row.client, row.outcome) {
        case (.none, .historyCleared), (.none, .appsForgotten): app = AgentActivityCopy.allApps
        case (.some(let client), _): app = apps[client] ?? (appsRead ? AgentActivityCopy.removedApp : AgentActivityCopy.couldNotRead)
        case (.none, _): app = AgentActivityCopy.removedApp
        }
        let account = row.account.map { users[$0] ?? AgentActivityCopy.removedAccount } ?? AgentActivityCopy.noAccount
        var conversation = AgentActivityCopy.noConversation
        let detail = row.account.flatMap { self.detail(of: row, account: $0) }
        if row.detail != nil, row.account != nil, detail == nil {
            conversation = AgentActivityCopy.couldNotRead
        }
        if let account = row.account, let room = detail?.room {
            conversation = await conversationName(account, room) ?? AgentActivityCopy.noConversation
        }
        var action = AgentActivityWords.action(tool: row.tool, outcome: row.outcome, titles: titles)
        if row.tool == AgentActivityWords.mediaRead, let account = row.account, let detail {
            let name: UserText? = if let event = detail.event { await attachmentName(account, event) } else { nil }
            action = AgentActivityWords.mediaRead(name: name, bytes: detail.bytes)
        }
        var entry = AgentActivityEntry(
            id: row.seq, at: row.at.map(AgentAppsReader.date), app: app, account: account, action: action, conversation: conversation,
            result: AgentActivityWords.result(row.outcome, count: row.count))
        if let key = row.account, let room = detail?.room {
            entry.place = AgentActivityPlace(account: key, room: room)
        }
        return entry
    }

    /// The conversation the row's sealed detail names, opened under `account`'s key for the row's own seq; `nil` when
    /// it names none or cannot be opened.
    func room(of row: StoredActivity, account: AccountKey) -> RoomId? {
        detail(of: row, account: account)?.room
    }

    /// The row's sealed detail, opened under `account`'s key for the row's own seq; `nil` when it has none or it cannot
    /// be opened.
    func detail(of row: StoredActivity, account: AccountKey) -> AgentActivityDetail? {
        guard let detail = row.detail else {
            return nil
        }
        let keys = AccessKeyring(account: account, source: sealing)
        guard let opened = try? keys.unseal(detail, column: .activityDetail, rowKey: Array(String(row.seq).utf8)),
            let document = try? JSONDocument.parse(opened)
        else {
            return nil
        }
        let root = document.root
        return AgentActivityDetail(
            room: (try? root.decode(String.self, at: "conversation")).flatMap { try? RoomId($0) },
            event: (try? root.decode(String.self, at: "event")).flatMap { try? EventId($0) }, bytes: try? root.decode(Int64.self, at: "size_bytes"))
    }

    /// The names of the apps: every decided app from the registry and every waiting request verified under the
    /// accounts' keys (`all`), the decided ones alone (`decided`, by key), which the pop-up offers, and whether both
    /// sources were read (`read`), so an app missing from them is known to be removed rather than unread.
    func appNames(accounts: [RegisteredAccount]) async -> (all: [ClientKey: String], decided: [String: String], read: Bool) {
        var all: [ClientKey: String] = [:]
        var decided: [String: String] = [:]
        var read = true
        let waiting = try? await agentStore.accessRequests()
        if waiting == nil {
            read = false
        }
        if let requests = waiting {
            let keyrings = accounts.map { AccessKeyring(account: $0.key, source: sealing) }
            for listing in AccessRequestReader.listing(of: requests, accounts: keyrings) {
                if case .verified(let request) = listing {
                    all[request.identity.key] = request.identity.displayName
                }
            }
        }
        if let snapshot = try? await AgentAccessRegistry.open(paths, profile: .app).snapshot() {
            for client in snapshot.clients {
                all[client.identity.key] = client.identity.displayName
                decided[AgentAppsReader.hex(client.identity.key)] = client.identity.displayName
            }
        } else {
            read = false
        }
        return (all, decided, read)
    }
}

/// What a row's sealed detail names (AA 11): references and a measured size, never text.
nonisolated struct AgentActivityDetail: Sendable, Hashable {
    /// The conversation.
    let room: RoomId?
    /// The message a media read read.
    let event: EventId?
    /// The bytes a media read returned.
    let bytes: Int64?
}

/// The activity log's actions and results in Fabric's own words (AA 11): built from the catalog's tool name and the
/// row's outcome only, never from anything a request carried. A tool's action is the title its own definition gives it,
/// read from the catalog summary the agent publishes (agent access 4.3, 5.8), so a new tool reads correctly with no
/// edit to the app; a name the summary does not hold (a tool of an older build, no summary yet) reads "Use <name>".
nonisolated package enum AgentActivityWords {
    /// What the app did, or what the person did to it: an approval event's words with the access it left, a clear's
    /// or a forget's, the framework's pushes, or the tool's title from `titles` (wire name to title).
    package static func action(tool: String?, outcome: ActivityOutcome?, titles: [String: String]) -> String {
        switch outcome {
        case .approval(let event, let scope): return Self.event(event, scope: scope)
        case .historyCleared: return L10n.agentsEventHistoryCleared()
        case .appsForgotten: return L10n.agentsEventAppsForgotten()
        default: break
        }
        switch tool {
        case "push": return L10n.agentsToolPush()
        case "push_with_text": return L10n.agentsToolPushWithText()
        case "read_resource": return L10n.agentsToolReadResource()
        case mediaRead: return L10n.agentsToolReadMedia()
        case .some(let name): return titles[name] ?? L10n.agentsToolOther(tool: name)
        case .none: return L10n.agentsEventOther()
        }
    }

    /// The activity log's tool of a media read (AA 9).
    package static let mediaRead = "read_media"

    /// A media read's action: the file's name as its message names it now and the size read, or what of them is known.
    package static func mediaRead(name: UserText?, bytes: Int64?) -> String {
        let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch (name, size) {
        case (.some(let name), .some(let size)): return L10n.agentsToolReadNamedMedia(name: name, size: size)
        case (.none, .some(let size)): return L10n.agentsToolReadMediaOfSize(size: size)
        case (_, .none): return L10n.agentsToolReadMedia()
        }
    }

    /// How it ended; a counted row says how many times.
    package static func result(_ outcome: ActivityOutcome?, count: Int64) -> String {
        let times = Int(clamping: count)
        let words: String
        switch outcome {
        case .succeeded: words = L10n.agentsResultDone()
        case .pending: words = L10n.agentsResultWaiting()
        case .inProgress: words = L10n.agentsResultInProgress()
        case .asked: words = L10n.agentsResultAsked()
        case .cancelled: words = L10n.agentsResultCancelled()
        case .notDone(.refused): words = L10n.agentsResultNotDoneRefused()
        case .notDone(.timedOut): words = L10n.agentsResultNotDoneTimedOut()
        case .notDone(.withdrawn): words = L10n.agentsResultNotDoneWithdrawn()
        case .answer(let allowed): words = allowed ? L10n.agentsResultAllowedByYou() : L10n.agentsResultRefusedByYou()
        case .failed(let code): words = failure(code)
        case .refused(let code): words = refusal(code)
        case .counted: return times > 1 ? L10n.agentsResultTimes(count: times) : L10n.agentsResultDone()
        case .approval, .historyCleared, .appsForgotten: return L10n.agentsResultByYou()
        case .historyReset, .none: words = L10n.agentsEventOther()
        }
        return times > 1 ? L10n.agentsResultRepeated(result: words, count: times) : words
    }

    /// A refusal's words.
    static func refusal(_ code: String) -> String {
        switch code {
        case "client_not_approved": L10n.agentsResultNotApproved()
        case "client_denied": L10n.agentsResultDenied()
        case "scope_insufficient": L10n.agentsResultReadOnly()
        case "rate_limited", "busy", "too_many_waits": L10n.agentsResultRateLimited()
        default: reason(code).map { L10n.agentsResultRefused(reason: $0) } ?? L10n.agentsResultRefusedPlain()
        }
    }

    /// A failure's words: what happened, in words a person reads, never the code (agent access 11); a code this build
    /// has no words for (a later tool's own) reads as "Failed".
    static func failure(_ code: String) -> String {
        reason(code).map { L10n.agentsResultFailed(reason: $0) } ?? L10n.agentsResultFailedPlain()
    }

    /// What an error code means, in plain words, `nil` for a code this build has no words for.
    static func reason(_ code: String) -> String? {
        switch code {
        case "invalid_argument", "protocol": L10n.agentsReasonInvalidArgument()
        case "account_required": L10n.agentsReasonAccountRequired()
        case "account_not_found": L10n.agentsReasonAccountNotFound()
        case "account_unavailable": L10n.agentsReasonAccountUnavailable()
        case "conversation_not_found": L10n.agentsReasonConversationNotFound()
        case "not_in_conversation": L10n.agentsReasonNotInConversation()
        case "event_not_found": L10n.agentsReasonEventNotFound()
        case "person_not_found": L10n.agentsReasonPersonNotFound()
        case "person_blocked": L10n.agentsReasonPersonBlocked()
        case "encrypted_conversations_excluded": L10n.agentsReasonEncryptedExcluded()
        case "no_pending_invite": L10n.agentsReasonNoPendingInvite()
        case "operation_not_found": L10n.agentsReasonOperationNotFound()
        case "not_supported": L10n.agentsReasonNotSupported()
        case "needs_full_account": L10n.agentsReasonNeedsFullAccount()
        case "facts_unknown": L10n.agentsReasonFactsUnknown()
        case "not_permitted_in_conversation": L10n.agentsReasonNotPermittedInConversation()
        case "client_unidentifiable": L10n.agentsReasonClientUnidentifiable()
        case "cursor_invalid": L10n.agentsReasonCursorInvalid()
        case "cursor_expired": L10n.agentsReasonCursorExpired()
        case "waiting_for_owner": L10n.agentsReasonWaitingForOwner()
        case "server_unreachable": L10n.agentsReasonServerUnreachable()
        case "server_refused": L10n.agentsReasonServerRefused()
        case "request_id_conflict": L10n.agentsReasonRequestIdConflict()
        case "not_cancellable": L10n.agentsReasonNotCancellable()
        case "confirmation_required": L10n.agentsReasonConfirmationRequired()
        case "confirmation_declined": L10n.agentsReasonConfirmationDeclined()
        case "too_large": L10n.agentsReasonTooLarge()
        case "file_not_allowed": L10n.agentsReasonFileNotAllowed()
        case "file_unreadable": L10n.agentsReasonFileUnreadable()
        case "file_not_prepared": L10n.agentsReasonFileNotPrepared()
        case "other_server_not_allowed": L10n.agentsReasonOtherServerNotAllowed()
        case "result_too_large": L10n.agentsReasonResultTooLarge()
        case "fabric_restarted": L10n.agentsReasonFabricRestarted()
        case "internal_fault": L10n.agentsReasonInternalFault()
        case "resource_not_found": L10n.agentsReasonResourceNotFound()
        default: nil
        }
    }

    /// An approval event's words, naming the access it left when the event carries it.
    static func event(_ event: String, scope: AccessScope?) -> String {
        let level = scope.map { $0 == .readAndSend ? AgentsCopy.scopes[1] : AgentsCopy.scopes[0] }
        switch (event, level) {
        case ("approved", .some(let level)): return L10n.agentsEventApprovedAt(scope: level)
        case ("widened", .some(let level)), ("narrowed", .some(let level)): return L10n.agentsEventChangedTo(scope: level)
        default: break
        }
        return switch event {
        case "approved": L10n.agentsEventApproved()
        case "widened": L10n.agentsEventWidened()
        case "narrowed": L10n.agentsEventNarrowed()
        case "accounts_changed": L10n.agentsEventAccountsChanged()
        case "revoked": L10n.agentsEventRevoked()
        case "denied": L10n.agentsEventDenied()
        default: L10n.agentsEventOther()
        }
    }
}
