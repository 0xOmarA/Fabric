import FabricAccount
import FabricCore
import FabricE2EE
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `account` module's share of the checked-in account-store fixtures (C7, DC 2.6, backbone 3.8).
///
/// FabricSync's `everyFixtureSchemaEqualsItsModulesDDL` cannot see FabricAccount, so it compares every fixture
/// except on the `account` module's objects. This target sees every account-store module, so here each fixture
/// whose catalog records `account` at this build's version is held to the objects `AccountModule.creation`
/// makes, and every object of the fixture must be explained by some module of this build: a table added to,
/// changed in or dropped from the module's DDL under an unchanged version shows up as drift.
@Suite(.serialized, .scratchDirectory)
struct AccountFixtureSchemaTests {
    /// EI's module reads and writes FabricAccount's `identity_binding`, so an account store that registers it without
    /// the `account` module, or before it, is refused when the module set is built, not at the first sync batch that
    /// records `device_since` (`no such table: identity_binding`); production's order is accepted.
    @Test func theEncryptionModuleIsRefusedWithoutTheAccountModuleBeforeIt() throws {
        // Arrange
        let without = AccountSchema.dataCoreModules + [E2EEModule.self]
        let before = AccountSchema.dataCoreModules + [E2EEModule.self, AccountModule.self]
        let production = AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self]

        // Act
        let missing = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet.accountStore(without)
        }
        let early = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet.accountStore(before)
        }
        let accepted = Result { try SchemaModuleSet.accountStore(production) }

        // Assert
        #expect(missing == .requiredModuleMissing(E2EEModule.id, requires: AccountModule.id))
        #expect(early == .requiredModuleMissing(E2EEModule.id, requires: AccountModule.id))
        #expect(E2EEModule.requires == [AccountModule.id])
        #expect((try? accepted.get()) != nil)
    }

    /// `account-v4.sqlite` (and any later fixture recording `account` at this build's version) holds exactly the
    /// `account` objects the module creates, read through temporary copies so the
    /// checked-in files gain no side files, and hold no object that no module of this build creates.
    @Test func accountFixturesHoldExactlyTheAccountModulesDDL() throws {
        // Arrange
        let expected = try ModuleObjects.accountModule()
        let everyModule = try ModuleObjects.everyAccountStoreModule()
        let fixtures = try AccountFixtures.recordingCurrentAccountVersion()

        // Act
        let checks = try fixtures.map { try AccountFixtures.check($0, account: expected, every: everyModule) }
        let sideFiles = try AccountFixtures.sideFiles()

        // Assert
        #expect(Set(fixtures.map(\.lastPathComponent)).isSuperset(of: ["account-v4.sqlite"]))
        #expect(Set(expected.keys) == ["identity_binding", "credentials", "device_bootstrap", "guest_upgrade", "identity_session"])
        for check in checks {
            #expect(check.drift.isEmpty, "\(check.fixture): \(check.drift)")
        }
        #expect(sideFiles.isEmpty, "side files: \(sideFiles)")
    }
}

/// The fixtures the check covers and the check itself.
enum AccountFixtures {
    /// Every fixture whose catalog records `account` at this build's version, by file name.
    static func recordingCurrentAccountVersion() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: SchemaFixtureFiles.folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .filter { url in try SchemaRead.accountVersion(of: copy(url)) == AccountModule.currentVersion.value }
    }

    /// Compares one fixture, through a copy, with the `account` objects and with every module's objects.
    static func check(_ url: URL, account: [String: SchemaRow], every: [String: SchemaRow]) throws -> AccountFixtureCheck {
        let actual = try SchemaRead.objects(of: copy(url))
        let accountDrift = account.values.sorted { $0.name < $1.name }.compactMap { want -> String? in
            switch actual[want.name] {
            case .none: "missing \(want.name)"
            case .some(let have) where have == want: nil
            case .some(let have): "changed \(want.name): fixture `\(have.ddl ?? "-")`, module `\(want.ddl ?? "-")`"
            }
        }
        let unexplained = actual.keys.filter { every[$0] == nil }.sorted().map { "no module creates \($0)" }
        return AccountFixtureCheck(fixture: url.lastPathComponent, drift: accountDrift + unexplained)
    }

    /// Side files (`-wal`, `-shm`, `-journal`) in the fixtures folder; empty while every read goes through a copy.
    static func sideFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: SchemaFixtureFiles.folder.path(percentEncoded: false))
            .filter { name in ["-wal", "-shm", "-journal"].contains { name.hasSuffix($0) } }
            .sorted()
    }

    /// A copy of `url` in a fresh temporary folder.
    private static func copy(_ url: URL) throws -> URL {
        let copy = try TestScratch.newFolder(named: "crypto").appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}

/// What checking one fixture found.
struct AccountFixtureCheck: Sendable {
    /// The fixture's file name.
    let fixture: String
    /// One line per missing, changed or unexplained object.
    let drift: [String]
}

/// The objects modules create in a new account store.
enum ModuleObjects {
    /// The objects `AccountModule` adds to a store that holds only FabricStore's `core` module.
    static func accountModule() throws -> [String: SchemaRow] {
        let base = try SchemaRead.objects(of: freshStore([]))
        return try SchemaRead.objects(of: freshStore([AccountModule.self])).filter { base[$0.key] == nil }
    }

    /// The objects of a store with every account-store module this build registers.
    static func everyAccountStoreModule() throws -> [String: SchemaRow] {
        try SchemaRead.objects(of: freshStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self]))
    }

    /// A new account store of `modules` behind `core`, as its database file.
    private static func freshStore(_ modules: [any SchemaModule.Type]) throws -> URL {
        let store = StoreLocation(
            root: FabricPaths(root: try TestScratch.newFolder(named: "crypto")), account: try AccountKey("abcdefabcdefabcdefabcdefabcdefab"))
        _ = try AccountStoreFile.create(store, modules: try SchemaModuleSet.accountStore(modules), creator: .app)
        return store.paths.store
    }
}

/// One `sqlite_schema` row without its root page, with normalised DDL.
struct SchemaRow: Sendable, Hashable {
    /// `table`, `index`, `trigger` or `view`.
    let type: String
    /// The object's name.
    let name: String
    /// Its DDL without `--` comments and with whitespace collapsed; absent for automatic indexes.
    let ddl: String?
}

/// Plain reads of a database file's schema.
enum SchemaRead {
    /// Every object of the file, by name.
    static func objects(of url: URL) throws -> [String: SchemaRow] {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT type, name, sql FROM sqlite_schema")
        var rows: [String: SchemaRow] = [:]
        while try statement.step() == .row {
            guard case .text(let type) = statement.column(at: 0), case .text(let name) = statement.column(at: 1) else {
                throw SchemaReadError.malformedRow(url.lastPathComponent)
            }
            let ddl: String? =
                switch statement.column(at: 2) {
                case .text(let sql): normalised(sql)
                case .null, .integer, .real, .blob: nil
                }
            rows[name] = SchemaRow(type: type, name: name, ddl: ddl)
        }
        return rows
    }

    /// The `account` module's version in the file's catalog, or `nil` when the catalog has no row for it.
    static func accountVersion(of url: URL) throws -> Int64? {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT version FROM schema_module WHERE module = 'account'")
        guard try statement.step() == .row, case .integer(let version) = statement.column(at: 0) else {
            return nil
        }
        return version
    }

    /// `sql` without `--` comments (outside quotes) and with whitespace collapsed, so rewording a comment or
    /// reflowing the DDL is not drift.
    static func normalised(_ sql: String) -> String {
        sql.split(separator: "\n", omittingEmptySubsequences: false).map(withoutComment).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing("( ", with: "(").replacing(" )", with: ")").replacing(" ,", with: ",")
    }

    /// One line up to its `--` comment.
    private static func withoutComment(_ line: Substring) -> Substring {
        var quote: Character?
        var previous: Character?
        for (index, character) in zip(line.indices, line) {
            switch (quote, character) {
            case (.none, "'"), (.none, "\""):
                quote = character
            case (.some(let open), _) where open == character:
                quote = nil
            case (.none, "-") where previous == "-":
                return line[..<line.index(before: index)]
            case (.none, _), (.some, _):
                break
            }
            previous = character
        }
        return line
    }
}

/// Why a schema could not be read.
enum SchemaReadError: Error {
    /// A `sqlite_schema` row of the named file has an unexpected column type.
    case malformedRow(String)
}
