import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The command inbox (backbone 3.8, 4.2; attacks R2-INTEGRITY-08, R1-IC-09).
@Suite(.scratchDirectory)
struct InboxTests {
    /// The inbox never refuses an older writer: a newer build has stepped the inbox to version 2 and written a
    /// command of payload version 3; an older build that knows only version 1 still appends its command of
    /// payload version 1, and reads both rows back in order with their kinds and payload versions intact.
    @Test func inboxAcceptsRowOfNewerPayloadVersionFromOlderWriterBuild() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let paths = fixture.store.paths
        let newerModules = try SchemaModuleSet([InboxModuleV2.self])
        let newerCommand = try InboxFixtures.command(kind: "sync.sendRoomEvent", version: 3, lane: .serial("room:!r:example.org"))
        let olderCommand = try InboxFixtures.command(kind: "sync.sendRoomEvent", version: 1, lane: .serial("room:!r:example.org"), origin: .agent)
        let newer = try await InboxWriter.open(paths, profile: .app, sealing: fixture.keys, modules: newerModules, build: Builds.newer)
        let newerAppend = try await newer.append(newerCommand)
        let older = try await InboxWriter.open(paths, profile: .agent, sealing: fixture.keys, modules: .inbox, build: Builds.older)

        // Act
        let olderAppend = try await older.append(olderCommand)
        let seenByOlder = try await older.entries(limit: 10)

        // Assert
        #expect(older.database.access == .writable)
        #expect(newerAppend == .appended(InboxSequence(value: 1)))
        #expect(olderAppend == .appended(InboxSequence(value: 2)))
        let rows = seenByOlder.compactMap { entry -> InboxRow? in
            guard case .readable(let row) = entry else { return nil }
            return row
        }
        #expect(rows.map(\.id) == [newerCommand.id, olderCommand.id])
        #expect(rows.map(\.payloadVersion.value) == [3, 1])
        #expect(rows.map(\.origin) == [.role(.app), .role(.agent)])
        #expect(rows.map(\.envelope) == [newerCommand.envelope, olderCommand.envelope])
    }

    /// The stamp of backbone 3.8: a build that raises the inbox's writer floor fails here.
    @Test func inboxPinsItsWriterFloorAtEveryBuild() {
        // Arrange
        let module = InboxModule.self

        // Act
        let floors = [module.minWriterBuild, module.minReaderBuild]

        // Assert
        #expect(floors == [.anyBuild, .anyBuild])
    }

    /// Appending a command whose ID is already in the inbox reports `alreadyPresent` and writes no second row, so a
    /// retried submission is never imported twice (backbone 4.2).
    @Test func appendingTheSameCommandTwiceWritesOneRow() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        let command = try InboxFixtures.command(kind: "sync.markRead", version: 1)

        // Act
        let first = try await inbox.append(command)
        let second = try await inbox.append(command)

        // Assert
        #expect(first == .appended(InboxSequence(value: 1)))
        #expect(second == .alreadyPresent)
        #expect(try await inbox.entries(limit: 10).count == 1)
    }

    /// Deleting imported commands by ID removes exactly those rows and keeps the rest in append order.
    @Test func deletingImportedCommandsLeavesTheRestInOrder() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        let commands = try (1...4).map { try InboxFixtures.command(kind: "sync.kind\($0)", version: 1) }
        for command in commands {
            _ = try await inbox.append(command)
        }

        // Act
        try await inbox.deleteImported([commands[0].id, commands[2].id])
        let remaining = try await inbox.entries(limit: 10)

        // Assert
        #expect(remaining.map(Self.kind) == ["sync.kind2", "sync.kind4"])
    }

    /// A page after a position starts at the first remaining row with a greater `seq`, skips deleted rows, stops at
    /// the limit and never returns the rows at or before the position, so the importer pages past rows that stay in
    /// the inbox without reading them again.
    @Test func pageAfterAPositionReturnsOnlyLaterRowsUpToTheLimit() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        let commands = try (1...5).map { try InboxFixtures.command(kind: "sync.kind\($0)", version: 1) }
        for command in commands {
            _ = try await inbox.append(command)
        }
        try await inbox.deleteImported([commands[2].id])

        // Act
        let page = try await inbox.entries(after: InboxSequence(value: 2), limit: 1)
        let rest = try await inbox.entries(after: InboxSequence(value: 4), limit: 10)
        let past = try await inbox.entries(after: InboxSequence(value: 5), limit: 10)

        // Assert
        #expect(page.map(Self.kind) == ["sync.kind4"])
        #expect(page.map(Self.sequence) == [InboxSequence(value: 4)])
        #expect(rest.map(Self.kind) == ["sync.kind5"])
        #expect(past.isEmpty)
    }

    /// `seq` is a reusable rowid: after the row with the largest `seq` is deleted, the next append takes the same
    /// number, which is why a sequence is only a cursor within one scan and never the identity of a command.
    @Test func sequenceOfDeletedNewestRowIsReusedByTheNextAppend() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        let first = try InboxFixtures.command(kind: "sync.first", version: 1)
        let second = try InboxFixtures.command(kind: "sync.second", version: 1)
        let third = try InboxFixtures.command(kind: "sync.third", version: 1)
        _ = try await inbox.append(first)
        let deleted = try await inbox.append(second)
        try await inbox.deleteImported([second.id])

        // Act
        let reused = try await inbox.append(third)
        let page = try await inbox.entries(after: InboxSequence(value: 1), limit: 10)

        // Assert
        #expect(deleted == .appended(InboxSequence(value: 2)))
        #expect(reused == .appended(InboxSequence(value: 2)))
        #expect(page.map(Self.kind) == ["sync.third"])
    }

    /// An envelope sealed under another key reads as an `unreadable` entry with its sequence, command ID and the
    /// authentication defect, never as a missing row, so the importer cannot skip past it (backbone 4.2, DC 2.3).
    @Test func envelopeSealedUnderAnotherKeyReadsAsUnreadableNeverAbsent() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        let command = try InboxFixtures.command(kind: "sync.markRead", version: 1)
        _ = try await inbox.append(command)
        let otherKeys = OtherKeys()
        let reader = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: otherKeys, modules: .inbox)

        // Act
        let entries = try await reader.entries(limit: 10)

        // Assert
        #expect(entries == [.unreadable(InboxSequence(value: 1), command.id, RowLocation(module: .inbox, column: "command.payload", defect: .sealedAuthenticationFailed))])
    }

    /// With the sealing key unavailable, an append fails with `sealingKeyUnavailable` and writes nothing, so no
    /// unsealed or placeholder payload reaches the inbox (backbone 5.2).
    @Test func unavailableKeyFailsTheAppendAndWritesNothing() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .app, sealing: fixture.keys, modules: .inbox)
        fixture.keys.makeUnavailable(.locked)

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await inbox.append(try InboxFixtures.command(kind: "sync.markRead", version: 1))
        }

        // Assert
        #expect(failure == .sealingKeyUnavailable(.locked))
        #expect(try await inbox.database.read { txn throws(StoreFailure) in try txn.query(InboxCount.rows, NoBindings()) } == [0])
    }

    /// Opening the inbox of an account whose directory the logout journal's wipe retired, as a process does that submits
    /// a command after the wipe (a notification response in flight, EI 1.11), fails as a file that cannot be opened and
    /// creates neither the account directory nor the inbox: only the store's creation makes the directory (backbone
    /// 3.1), and a directory brought back would hold the wipe's `owner.lock` acquisition on a store that is not there.
    @Test(arguments: [ProcessRole.app, .agent])
    func openingTheInboxOfARetiredAccountDirectoryFailsAndCreatesNothing(role: ProcessRole) async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let tombstone = fixture.root.accounts.appending(path: ".wipe-" + fixture.account.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.store.paths.directory, to: tombstone)

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await InboxWriter.open(fixture.store.paths, profile: ConnectionProfile(role), sealing: fixture.keys, modules: .inbox)
        }

        // Assert
        #expect(failure == .io(code: 14))
        #expect(FilePresence.of(fixture.store.paths.directory) == .absent)
        #expect(FilePresence.of(tombstone.appending(path: "inbox.sqlite")) == .absent)
    }

    /// The position of an entry, readable or not.
    private static func sequence(_ entry: InboxEntry) -> InboxSequence {
        switch entry {
        case .readable(let row): row.sequence
        case .unreadable(let sequence, _, _): sequence
        }
    }

    /// The kind of a readable entry, or a marker for an unreadable one.
    private static func kind(_ entry: InboxEntry) -> String {
        switch entry {
        case .readable(let row): row.kind.rawValue
        case .unreadable: "unreadable"
        }
    }
}

/// Counts inbox rows.
private enum InboxCount: StoreQuery {
    /// Every row.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM command" }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

/// A key source holding a different key than the fixture's.
private struct OtherKeys: SealingKeyProvider {
    /// A constant key unlike the fixture's.
    func currentSealingKey() -> SealingKeyRead {
        guard let key = try? SealingKey(SecretBytes(Array(repeating: 0x42, count: 32))) else {
            return .unavailable(.denied)
        }
        return .available(key)
    }
}
