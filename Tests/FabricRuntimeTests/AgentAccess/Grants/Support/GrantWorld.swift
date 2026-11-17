import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// One root with agent access's registry module, a memory anchor, per-account sealing keys and recorded signals: the
/// app's writer and the agent's reader over the same files, as in production.
struct GrantWorld {
    /// Alice's account.
    static let alice = try! AccountKey("11111111111111111111111111111111")
    /// Bob's account.
    static let bob = try! AccountKey("22222222222222222222222222222222")
    /// A signed client.
    static let claude = ClientIdentity(
        code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
        displayName: "Claude Code", iconPath: "/Applications/Claude.app/Contents/Resources/icon.icns")
    /// An unsigned client.
    static let script = ClientIdentity(
        code: .unstable(cdhash: CodeDirectoryHash(bytes: Array(repeating: 5, count: 20)), path: ExecutablePath("/Users/me/bin/tool")), kind: .program,
        displayName: "tool", iconPath: nil)

    /// The root.
    let paths: FabricPaths
    /// The registry module.
    let registry: AgentAccessRegistry
    /// The anchor.
    let anchor: MemoryGrantAnchor
    /// The keys.
    let sealing: TestSealing
    /// The signals the writer posts.
    let signals: RecordedSignals
    /// The app's writer.
    let writer: AccessGrantWriter
    /// The agent's reader.
    let grants: AgentAccessGrants

    /// A world in a fresh scratch folder named `name`, with alice's and bob's keys and no grants.
    static func make(_ name: String, hidden: Set<RoomId> = []) async throws -> GrantWorld {
        try await make(at: FabricPaths(root: try TestScratch.newFolder(named: name)), hidden: hidden)
    }

    /// A world over the data root `paths`, whose registry may already exist (an upgrade test's older file), with
    /// `anchor` (an older build's item, for such a file).
    static func make(at paths: FabricPaths, hidden: Set<RoomId> = [], anchor: MemoryGrantAnchor = MemoryGrantAnchor()) async throws -> GrantWorld {
        let registry = try await AgentAccessRegistry.open(paths, profile: .host)
        let sealing = TestSealing(accounts: [alice, bob])
        let signals = RecordedSignals()
        return GrantWorld(
            paths: paths, registry: registry, anchor: anchor, sealing: sealing, signals: signals,
            writer: AccessGrantWriter(registry: registry, anchor: anchor, sealing: sealing, signals: signals),
            grants: AgentAccessGrants(registry: registry, anchor: anchor, sealing: sealing, rooms: HiddenRooms(hidden: hidden)))
    }

    /// A body under `scope` consenting to `classes`.
    static func body(_ scope: AccessScope = .readAndSend, classes: Set<ActionClass> = [.read, .converse], options: GrantOptions = .defaults) -> GrantBody {
        GrantBody(scope: scope, options: options, consentedClasses: classes, grantedAt: ServerInstant(milliseconds: 1_000))
    }

    /// A request for `identity` whose MACs verify for `accounts`, as the reader hands it to the writer.
    func request(for identity: ClientIdentity, verifiedFor accounts: [AccountKey]) throws -> VerifiedAccessRequest {
        let fields = AccessRequestFields(
            identity: identity, teamName: "Anthropic PBC", declaredName: "claude-code", code: RequestCode("K7Q-42F")!, activationHash: Array(repeating: 9, count: 32))
        let keys = accounts.map { AccessKeyring(account: $0, source: sealing) }
        let row = StoredAccessRequest(fields: fields, macs: fields.macs(under: keys))
        guard case .verified(let request) = AccessRequestReader.listing(of: [row], accounts: keys).first else {
            throw GrantWorldError.requestDidNotVerify
        }
        return request
    }

    /// Approves `identity` on `accounts` with `body`.
    func approve(_ identity: ClientIdentity = GrantWorld.claude, on accounts: [AccountKey], body: GrantBody = GrantWorld.body()) async throws {
        try await writer.approve(try request(for: identity, verifiedFor: accounts), grants: Dictionary(uniqueKeysWithValues: accounts.map { ($0, body) }))
    }

    /// The verified set, or a failure naming what was read.
    func verified() async throws -> VerifiedGrantSet {
        await grants.noteChanged()
        guard case .verified(let set) = await grants.current() else {
            throw GrantWorldError.notVerified(await grants.current())
        }
        return set
    }

    /// The registry as a raw database, for the file-level edits an adversary makes.
    func raw() async throws -> SharedDatabase {
        try await SharedDatabase.open(paths.registry, kind: .registry, modules: try SchemaModuleSet.registryWithAgentAccess, profile: .host).database
    }
}

/// Why a world step failed.
enum GrantWorldError: Error {
    /// A built request did not verify.
    case requestDidNotVerify
    /// The grants did not verify.
    case notVerified(GrantSetReading)
}

/// Per-account sealing keys; an account in `locked` answers `unavailable`, an unknown one too.
final class TestSealing: AccountSealingSource {
    /// The keys by account.
    private let keys: Mutex<[AccountKey: SealingKey]>
    /// The accounts whose key reads as locked.
    private let locked = Mutex<Set<AccountKey>>([])

    /// A key per account, each derived from the account key so every world agrees.
    init(accounts: [AccountKey]) {
        var keys: [AccountKey: SealingKey] = [:]
        for account in accounts {
            keys[account] = Self.key(for: account, salt: 0)
        }
        self.keys = Mutex(keys)
    }

    /// The key of `account` for `salt`.
    static func key(for account: AccountKey, salt: UInt8) -> SealingKey {
        let bytes = Array(account.rawValue.utf8.prefix(31)) + [salt]
        return try! SealingKey(SecretBytes(bytes + Array(repeating: 0, count: 32 - bytes.count)))
    }

    /// Adds or replaces `account`'s key.
    func set(_ account: AccountKey, salt: UInt8) {
        keys.withLock { $0[account] = Self.key(for: account, salt: salt) }
    }

    /// Locks or unlocks `account`'s key.
    func lock(_ account: AccountKey, _ isLocked: Bool) {
        locked.withLock { set in
            if isLocked { set.insert(account) } else { set.remove(account) }
        }
    }

    /// The provider of `account`.
    func sealing(for account: AccountKey) -> any SealingKeyProvider {
        guard !locked.withLock({ $0.contains(account) }), let key = keys.withLock({ $0[account] }) else {
            return FixedSealing(read: .unavailable(.locked))
        }
        return FixedSealing(read: .available(key))
    }
}

/// A provider answering one read.
struct FixedSealing: SealingKeyProvider {
    /// The answer.
    let read: SealingKeyRead

    /// The answer.
    func currentSealingKey() -> SealingKeyRead {
        read
    }
}

/// The anchor in memory, with the edits an adversary makes.
actor MemoryGrantAnchor: GrantAnchorWriting {
    /// The item's value, `nil` while missing.
    private var value: [UInt8]?
    /// How many writes reached the item.
    private(set) var writes = 0
    /// Whether reads answer `unavailable`, as while the login Keychain is locked.
    private var locked = false

    /// An anchor holding `value` (`nil`: missing), as an older build left the item.
    init(value: [UInt8]? = nil) {
        self.value = value
    }

    /// Locks or unlocks reads of the item.
    func lock(_ isLocked: Bool) {
        locked = isLocked
    }

    /// The contents.
    func contents() throws(GrantAnchorFailure) -> GrantAnchorContents {
        guard !locked else {
            throw .unavailable
        }
        guard let value else {
            return .missing
        }
        return GrantAnchorCodec.decode(value)
    }

    /// Stages `next`.
    func stage(_ next: AccessMAC, for account: AccountKey) throws(GrantAnchorFailure) {
        var entries = Self.entries(value)
        entries[account] = GrantAnchorEntry(current: entries[account]?.current, next: next)
        write(entries)
    }

    /// Promotes `account`'s next.
    func promote(_ account: AccountKey) throws(GrantAnchorFailure) {
        var entries = Self.entries(value)
        guard let next = entries[account]?.next else {
            return
        }
        entries[account] = GrantAnchorEntry(current: next, next: nil)
        write(entries)
    }

    /// Removes `account`'s entry.
    func remove(_ account: AccountKey) throws(GrantAnchorFailure) {
        var entries = Self.entries(value)
        entries[account] = nil
        write(entries)
    }

    /// Deletes the item.
    func deleteAll() throws(GrantAnchorFailure) {
        value = nil
    }

    /// The raw value, for saving and restoring.
    func raw() -> [UInt8]? {
        value
    }

    /// Replaces the raw value (`nil` deletes the item).
    func replace(with raw: [UInt8]?) {
        value = raw
    }

    /// Writes `entries`.
    private func write(_ entries: [AccountKey: GrantAnchorEntry]) {
        writes += 1
        value = GrantAnchorCodec.encode(entries)
    }

    /// The entries of `value`.
    private static func entries(_ value: [UInt8]?) -> [AccountKey: GrantAnchorEntry] {
        guard let value, case .present(let entries) = GrantAnchorCodec.decode(value) else {
            return [:]
        }
        return entries
    }
}

/// Every room visible but the hidden ones; an excluded-encryption grant also hides them.
struct HiddenRooms: GrantRoomVisibility {
    /// The hidden rooms.
    let hidden: Set<RoomId>

    /// Whether `room` is visible.
    func visible(_ room: RoomId, on account: AccountKey, encrypted: EncryptedConversations) async -> Bool {
        !hidden.contains(room)
    }
}

/// File-level edits of `access_grant`, as a process that edits `registry.sqlite` makes them.
enum GrantRowEdit: StoreStatement {
    /// Sets one row's body.
    case body
    /// Sets one row's generation.
    case generation

    /// `body`: body, client, account; `generation`: generation as a blob-free integer, client, account.
    typealias Bindings = GrantEditBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .body: "UPDATE access_grant SET body = ? WHERE client_key = ? AND account_key = ?"
        case .generation: "UPDATE access_grant SET generation = ? WHERE client_key = ? AND account_key = ?"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// The parameters of `GrantRowEdit`.
enum GrantEditBindings: SQLBindable {
    /// Body, client, account.
    case body([UInt8], [UInt8], [UInt8])
    /// Generation, client, account.
    case generation(Int64, [UInt8], [UInt8])

    /// Binds in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .body(let body, let client, let account): try Parameters(body, client, account).bind(to: &cursor)
        case .generation(let generation, let client, let account): try Parameters(generation, client, account).bind(to: &cursor)
        }
    }
}

/// Whole-table copies of `access_grant` and `access_module`, for the restored-registry case.
enum GrantTableSave: StoreQuery {
    /// Every grant row's columns.
    case rows

    /// None.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = SavedGrantRow

    /// The SQL.
    var sql: StaticString { "SELECT client_key, account_key, generation, body FROM access_grant" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// One saved grant row.
struct SavedGrantRow: Sendable, SQLRowDecodable {
    /// The columns.
    let client: [UInt8]
    /// The account.
    let account: [UInt8]
    /// The generation.
    let generation: Int64
    /// The body.
    let body: [UInt8]

    /// Decodes the columns.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        client = try cursor.blob(0)
        account = try cursor.blob(1)
        generation = try cursor.int64(2)
        body = try cursor.blob(3)
    }
}

/// Writes saved grant rows back.
enum GrantTableRestore: StoreStatement {
    /// Deletes every row.
    case clear
    /// Inserts one saved row.
    case insert

    /// `clear`: none (an empty row); `insert`: the row.
    typealias Bindings = GrantRestoreBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .clear: "DELETE FROM access_grant"
        case .insert: "INSERT INTO access_grant (client_key, account_key, generation, body) VALUES (?, ?, ?, ?)"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// The parameters of `GrantTableRestore`.
enum GrantRestoreBindings: SQLBindable {
    /// None.
    case none
    /// One row.
    case row(SavedGrantRow)

    /// Binds in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .none: break
        case .row(let row): try Parameters(row.client, row.account, row.generation, row.body).bind(to: &cursor)
        }
    }
}
