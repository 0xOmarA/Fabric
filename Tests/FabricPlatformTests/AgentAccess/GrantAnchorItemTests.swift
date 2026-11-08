import FabricAccount
import FabricCore
import FabricPlatform
import FabricRuntime
import Synchronization
import Testing

/// The Keychain item `agent-access.grant-anchor` (agent access 4.3) over EI's backend: missing only for
/// `errSecItemNotFound`, never for a Keychain that cannot answer; staging keeps the current entry; promotion moves
/// next to current; a foreign value reads as unreadable; deleting removes the item. The writer's changes are what the
/// agent's reader reads.
struct GrantAnchorItemTests {
    /// Alice's account.
    private static let alice = try! AccountKey("11111111111111111111111111111111")
    /// Two MACs.
    private static let first = try! AccessMAC(bytes: Array(repeating: 1, count: 32))
    /// The second.
    private static let second = try! AccessMAC(bytes: Array(repeating: 2, count: 32))

    /// The item's name.
    private static let item = KeychainNamespace.testRun("anchor").grantAnchorItem

    /// Stage, promote and stage again: the entry moves next to current and keeps current while the next is staged.
    @Test func stagingKeepsCurrentAndPromotionMovesNext() async throws {
        // Arrange
        let backend = DictionaryItems()
        let anchor = KeychainGrantAnchorWriter(backend: backend, item: Self.item)
        let reader = KeychainGrantAnchor(backend: backend, item: Self.item)

        // Act
        let before = try reader.contents()
        try await anchor.stage(Self.first, for: Self.alice)
        try await anchor.promote(Self.alice)
        let promoted = try reader.contents()
        try await anchor.stage(Self.second, for: Self.alice)
        let staged = try reader.contents()
        try await anchor.remove(Self.alice)
        let removed = try reader.contents()
        try await anchor.deleteAll()
        let deleted = try reader.contents()

        // Assert
        #expect(before == .missing)
        #expect(promoted == .present([Self.alice: GrantAnchorEntry(current: Self.first, next: nil)]))
        #expect(staged == .present([Self.alice: GrantAnchorEntry(current: Self.first, next: Self.second)]))
        #expect(removed == .present([:]))
        #expect(deleted == .missing)
    }

    /// A locked Keychain is `unavailable`, never a missing item; a value another process wrote reads as unreadable.
    @Test func unavailableIsNotMissingAndForeignValuesAreUnreadable() async throws {
        // Arrange
        let locked = DictionaryItems(failing: KeychainStatus.interactionNotAllowed)
        let foreign = DictionaryItems()
        _ = foreign.add(Self.item, value: SecretBytes(Array("not json".utf8)))

        // Act
        let lockedRead = #expect(throws: GrantAnchorFailure.self) {
            try KeychainGrantAnchor(backend: locked, item: Self.item).contents()
        }
        let foreignRead = try KeychainGrantAnchor(backend: foreign, item: Self.item).contents()

        // Assert
        #expect(lockedRead == .unavailable)
        #expect(foreignRead == .unreadable)
    }
}

/// A Keychain in memory, or one whose every call answers `failing`.
private final class DictionaryItems: KeychainBackend {
    /// The items' values.
    private let items = Mutex<[KeychainItemName: [UInt8]]>([:])
    /// The status every call answers, when set.
    private let failing: KeychainStatus?

    /// A Keychain answering `failing` to everything, or a working one.
    init(failing: KeychainStatus? = nil) {
        self.failing = failing
    }

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        if let failing {
            return .failed(failing)
        }
        guard let value = items.withLock({ $0[item] }) else {
            return .failed(.itemNotFound)
        }
        return .found(SecretBytes(value))
    }

    /// Adds.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        if let failing {
            return failing
        }
        let bytes = value.withSecretBytes { $0 }
        return items.withLock { table in
            guard table[item] == nil else {
                return .duplicateItem
            }
            table[item] = bytes
            return .success
        }
    }

    /// Updates.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        if let failing {
            return failing
        }
        let bytes = value.withSecretBytes { $0 }
        return items.withLock { table in
            guard table[item] != nil else {
                return .itemNotFound
            }
            table[item] = bytes
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        if let failing {
            return failing
        }
        return items.withLock { $0.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }
}
