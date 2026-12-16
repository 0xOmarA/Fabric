import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime

/// A random interleaving of server activity, deliveries and receipts for the resolution property (DC 20.4):
/// the server gains messages, the store receives them through sync batches (some limited, leaving gaps) and
/// gap fills, and the account and Bob send `m.read` receipts naming any server event, delivered or not.
struct ReceiptDriver {
    /// The room.
    static let room = try! RoomId("!resolution:example.org")
    /// The users whose receipts are tracked.
    static let users = [UnreadFixture.me, UnreadFixture.bob]

    /// The store.
    let fixture: UnreadFixture
    /// The generator.
    private var random: SplitMix64
    /// Messages on the server.
    private var serverCount = 0
    /// The server index the last sync reached.
    private var synced = 0
    /// Indexes the store holds.
    private var delivered = Set<Int>()
    /// Gaps the store holds.
    private var gaps: [Range<Int>] = []
    /// The index each user's latest receipt names.
    private var current: [UserId: Int] = [:]
    /// The greatest index a user's receipts named while it was placed or got placed while named (DC 11.1).
    private var resolved: [UserId: Int] = [:]
    /// The last resolved key read per user, for the monotonicity check.
    private var lastResolved: [UserId: [UInt8]] = [:]

    /// A driver over a fresh store with its room joined and a first batch delivered.
    static func start(seed: UInt64) async throws -> ReceiptDriver {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(room)
        var driver = ReceiptDriver(fixture: fixture, random: SplitMix64(seed: seed))
        driver.serverCount = 2
        try await driver.sync()
        return driver
    }

    /// A driver from its parts.
    private init(fixture: UnreadFixture, random: SplitMix64) {
        self.fixture = fixture
        self.random = random
    }

    /// One random step.
    mutating func step() async throws {
        switch random.below(100) {
        case 0..<20: serverCount += 1 + random.below(3)
        case 20..<50: try await sync()
        case 50..<62: try await fill()
        default: try await receipt()
        }
    }

    /// What disagrees with the script after the last step, as readable lines.
    mutating func violations() async throws -> [String] {
        var lines: [String] = []
        for user in Self.users {
            guard let last = current[user] else {
                continue
            }
            let rows = try await fixture.receiptRow(Self.room, user: user)
            let expectedIndex = resolved[user]
            let expectedKey = try await expectedIndex.asyncMap { try await fixture.key(of: try EventId("$r\($0)")) } ?? nil
            let stored = rows.first
            if stored?.event != "$r\(last)" {
                lines.append("\(user.rawValue) names \(stored?.event ?? "nothing"), expected $r\(last)")
            }
            if stored?.resolved != expectedKey {
                lines.append("\(user.rawValue) resolved \(String(describing: stored?.resolved)), expected index \(String(describing: expectedIndex))")
            }
            if let previous = lastResolved[user], let now = stored?.resolved, now.lexicographicallyPrecedes(previous) {
                lines.append("\(user.rawValue) resolved key decreased")
            }
            lastResolved[user] = stored?.resolved
        }
        return lines
    }

    /// Delivers the server's new messages, whole or as a limited batch that leaves a gap.
    private mutating func sync() async throws {
        guard serverCount > synced else {
            return
        }
        let count = serverCount - synced
        let limited = synced > 0 && count >= 2 && random.chance(35)
        let deliveredRange = limited ? (serverCount - 1 - random.below(count - 1))..<serverCount : synced..<serverCount
        let edges: SyncTimelineEdges =
            switch (synced, limited) {
            case (0, _): try UnreadEdges.first()
            case (_, true):
                try UnreadEdges.next(since: synced, limit: deliveredRange.count, limited: .limited, prevBatch: deliveredRange.lowerBound)
            case (_, false): try UnreadEdges.next(since: synced, limit: 20)
            }
        try await fixture.sync(Self.room, deliveredRange.map { Self.message($0) }, edges: edges)
        if limited, synced < deliveredRange.lowerBound {
            gaps.append(synced..<deliveredRange.lowerBound)
        }
        place(Set(deliveredRange))
        synced = serverCount
    }

    /// Fills the oldest gap.
    private mutating func fill() async throws {
        guard let oldest = gaps.min(by: { $0.lowerBound < $1.lowerBound }) else {
            return
        }
        try await fixture.fillGap(Self.room, with: oldest.map { Self.message($0) })
        gaps.removeAll { $0 == oldest }
        place(Set(oldest))
    }

    /// A receipt of a random tracked user naming a random server message.
    private mutating func receipt() async throws {
        let user = Self.users[random.below(Self.users.count)]
        let index = random.below(serverCount)
        try await fixture.receipt(Self.room, from: user, at: try EventId("$r\(index)"))
        current[user] = index
        if delivered.contains(index) {
            resolved[user] = max(resolved[user] ?? index, index)
        }
    }

    /// Records placed indexes, raising the receipts whose current event they hold.
    private mutating func place(_ indexes: Set<Int>) {
        delivered.formUnion(indexes)
        for (user, index) in current where indexes.contains(index) {
            resolved[user] = max(resolved[user] ?? index, index)
        }
    }

    /// Message `index` from Alice.
    private static func message(_ index: Int) -> UnreadEvent {
        .message("$r\(index)")
    }
}

/// Mapping an optional through an async throwing function.
extension Optional {
    /// The wrapped value transformed, or nil.
    func asyncMap<Mapped>(_ transform: (Wrapped) async throws -> Mapped) async rethrows -> Mapped? {
        guard let value = self else {
            return nil
        }
        return try await transform(value)
    }
}
