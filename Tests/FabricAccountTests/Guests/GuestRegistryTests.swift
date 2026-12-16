import FabricAPI
import FabricAccount
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The registry's guest parts (EI 1.8, 1.11, 1.36): access, the joint compare-and-set of a replacing row, the guest
/// codes of the logout journal, and what an older build makes of them.
@Suite(.serialized, .scratchDirectory)
struct GuestRegistryTests {
    /// PLAN W12.4 build note c: the joint compare-and-set retires the replaced row only while its access is still `guest`.
    /// A guest that became a member in place meanwhile ("Finish creating your account" while its new device's store could
    /// not be read) stays `active` when the new device's row later becomes `active`, alone; a guest that is still a guest
    /// is retired `replacedAtUpgrade` in the same compare-and-set. No plain transition can write `replacedAtUpgrade`.
    @Test func replacementRetiresTheReplacedRowOnlyWhileItIsStillAGuest() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let upgradedInPlace = try await Self.activeGuest(1, in: registry)
        let stillGuest = try await Self.activeGuest(2, in: registry)
        let firstDevice = try await Self.replacing(upgradedInPlace, number: 3, in: registry)
        let secondDevice = try await Self.replacing(stillGuest, number: 4, in: registry)
        guard case .found(let guestRow) = try await registry.account(upgradedInPlace),
            case .applied = try await registry.transitionAccess(upgradedInPlace, from: guestRow.sequence, to: .member)
        else {
            throw FixtureError.registrySetup
        }

        // Act
        let first = try await registry.finishReplacement(firstDevice)
        let second = try await registry.finishReplacement(secondDevice)
        let plain = await captured { () async throws(RegistryFailure) in
            guard case .found(let row) = try await registry.account(stillGuest) else {
                throw RegistryFailure.accountNotFound(stillGuest)
            }
            return try await registry.transition(stillGuest, from: row.sequence, to: .retired(.replacedAtUpgrade))
        }
        let rows = try await registry.accounts()

        // Assert
        #expect(Self.guestOutcome(first) == .leftAsItWas)
        #expect(Self.guestOutcome(second) == .retired)
        #expect(rows.first { $0.key == upgradedInPlace }?.stage == .active)
        #expect(rows.first { $0.key == upgradedInPlace }?.access == .member)
        #expect(rows.first { $0.key == stillGuest }?.stage == .retired(.replacedAtUpgrade))
        #expect(rows.first { $0.key == firstDevice.key }?.stage == .active)
        #expect(rows.first { $0.key == secondDevice.key }?.stage == .active)
        #expect(rows.first { $0.key == secondDevice.key }?.replaces == .replacing(stillGuest))
        #expect(Self.isInvalid(plain), "\(plain)")
    }

    /// Generated over `LogoutStep.allCases`: every step of a guest's journal is stored under code 5 with payload 5 to 8,
    /// which the release before this one decodes as unknown (its `StoredStage` table, copied here as the oracle: payloads
    /// 1 to 4 only), and this build decodes both code sets to the same step; a member's steps keep 1 to 4.
    @Test func guestLogoutStepsAreStoredUnderCodesAnOlderBuildCannotDecode() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let guest = try await Self.activeGuest(1, in: app)
        let member = try await Self.activeMember(2, in: app)

        // Act
        var guestDetails: [[UInt8]] = []
        var memberDetails: [[UInt8]] = []
        var decoded: [AccountStage] = []
        for (index, step) in LogoutStep.allCases.enumerated() {
            for key in [guest, member] {
                guard case .found(let row) = try await app.account(key) else {
                    throw FixtureError.registrySetup
                }
                let applied: TransitionOutcome
                if index == 0, key == guest {
                    applied = try await app.beginGuestLogout(key, from: row.sequence, leaves: [])
                } else {
                    applied = try await app.transition(key, from: row.sequence, to: .loggingOut(step))
                }
                guard case .applied(let updated) = applied else {
                    throw FixtureError.registrySetup
                }
                if key == guest {
                    decoded.append(updated.stage)
                }
            }
            guestDetails.append(try Self.rawStage(of: guest, in: paths.registry).detail)
            memberDetails.append(try Self.rawStage(of: member, in: paths.registry).detail)
        }

        // Assert
        #expect(guestDetails == [[5], [6], [7], [8]])
        #expect(memberDetails == [[1], [2], [3], [4]])
        #expect(guestDetails.allSatisfy { Self.olderBuildLogoutStep($0) == nil })
        #expect(memberDetails.map(Self.olderBuildLogoutStep) == LogoutStep.allCases.map(Optional.some))
        #expect(decoded == LogoutStep.allCases.map(AccountStage.loggingOut))
    }

    /// An existing registry of version 1 migrates to the current version with every row a member's that replaces nothing, and the
    /// registry's `min_writer_build` keeps its declared value after the first guest row.
    @Test func accessMigrationKeepsEveryExistingRegistryRowAMember() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let current = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let member = try await Self.activeMember(1, in: current)
        try Self.downgradeToVersionOne(paths.registry)

        // Act
        let reopened = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let migrated = try await reopened.account(member)
        let guest = try await Self.activeGuest(2, in: reopened)
        let catalog = try Self.registryCatalog(paths.registry)

        // Assert
        guard case .found(let row) = migrated else {
            Issue.record("the member row is gone")
            return
        }
        #expect(row.access == .member)
        #expect(row.replaces == .original)
        #expect(row.stage == .active)
        #expect(try await reopened.account(guest) != .confirmedAbsent)
        #expect(catalog == RegistryCatalogRow(version: RegistryModule.currentVersion.value, minWriterBuild: 0))
    }

    /// Each row keeps the sign-in method it was created with (DESIGN 3.24.2): a guest's has no password and the guest
    /// upgrade's access change records the password it registered with; a registry of version 2 migrates with every
    /// existing row's method not recorded, so Change Password still asks those accounts for their current password.
    @Test func signInMethodIsKeptRecordedByTheUpgradeAndNotRecordedAfterMigration() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let current = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let existing = try await Self.activeMember(1, in: current)
        try Self.downgradeToVersionTwo(paths.registry)

        // Act
        let reopened = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let member = try await Self.activeMember(2, in: reopened)
        let guest = try await Self.activeGuest(3, in: reopened)
        let asGuest = try await reopened.accounts().first { $0.key == guest }
        guard let asGuest, case .applied = try await reopened.transitionAccess(guest, from: asGuest.sequence, to: .member) else {
            throw FixtureError.registrySetup
        }
        let rows = try await reopened.accounts()
        let catalog = try Self.registryCatalog(paths.registry)

        // Assert
        #expect(rows.first { $0.key == existing }?.signIn == .notRecorded)
        #expect(rows.first { $0.key == member }?.signIn == .password)
        #expect(asGuest.signIn == .withoutPassword)
        #expect(rows.first { $0.key == guest }?.signIn == .password)
        #expect(catalog == RegistryCatalogRow(version: RegistryModule.currentVersion.value, minWriterBuild: 0))
    }

    /// A row from before Fabric recorded the sign-in method takes the method learnt later (DESIGN 3.24.2), with no stage
    /// change: its sequence stays and `accountsChanged` is posted. A row that records a method keeps it, since only a
    /// sign-in on the row changes a recorded method, and `notRecorded` writes nothing.
    @Test func recordSignInFillsOnlyARowThatRecordsNone() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let current = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let legacy = try await Self.activeMember(1, in: current)
        try Self.downgradeToVersionTwo(paths.registry)
        let signals = RecordedSignals()
        let reopened = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let recorded = try await Self.activeMember(2, in: reopened)
        let before = try await reopened.accounts()
        let posted = signals.posted.count

        // Act
        let unchanged = try await reopened.recordSignIn(legacy, .notRecorded)
        let filled = try await reopened.recordSignIn(legacy, .withoutPassword)
        let again = try await reopened.recordSignIn(legacy, .password)
        let kept = try await reopened.recordSignIn(recorded, .withoutPassword)
        let after = try await reopened.accounts()

        // Assert
        #expect(before.first { $0.key == legacy }?.signIn == .notRecorded)
        #expect([unchanged, filled, again, kept] == [false, true, false, false])
        #expect(after.first { $0.key == legacy }?.signIn == .withoutPassword)
        #expect(after.first { $0.key == legacy }?.sequence == before.first { $0.key == legacy }?.sequence)
        #expect(after.first { $0.key == recorded }?.signIn == .password)
        #expect(signals.posted.count == posted + 1)
    }

    /// What a server's sign-in methods tell of a row that records none: only a server that offers no password says the
    /// account has none (DESIGN 3.24.2).
    @Test func serversWithoutAPasswordFlowLeaveTheirAccountsWithoutOne() throws {
        // Arrange
        let flows: [[LoginFlowType]] = [[.sso, .token], [.password], [.password, .sso], [], [.token]]

        // Act
        let learnt = flows.map { types in SignInMethod(learntFrom: LoginFlows(flows: types.map { LoginFlow(type: $0) })) }

        // Assert
        #expect(learnt == [.withoutPassword, .notRecorded, .notRecorded, .withoutPassword, .withoutPassword])
    }

    /// A row whose step this build cannot decode (a payload a newer build wrote) is not advanced by the journal: nothing
    /// is sent and the row keeps its stage and sequence.
    @Test func journalLeavesARowWhoseStepItCannotDecodeAlone() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let before = try await fixture.custody.registryRow(fixture.registry)
        try Self.setRawStage(of: fixture.account, code: 5, detail: [9], in: fixture.custody.paths.registry)

        // Act
        let progress = await fixture.journal().pass()
        let after = try await fixture.custody.registryRow(fixture.registry)

        // Assert
        #expect(fixture.sender.requests.isEmpty)
        #expect(after.stage == .unknown(UnrecognizedStage(code: 5, detail: [9])))
        #expect(after.sequence == before.sequence)
        #expect(progress.isEmpty)
    }

    /// The previous release's decoding of a logout payload (its `StoredStage.logoutStep`), copied as the oracle.
    private static func olderBuildLogoutStep(_ bytes: [UInt8]) -> LogoutStep? {
        switch bytes {
        case [1]: .stoppingOwners
        case [2]: .savingServerLogout
        case [3]: .wipingLocal
        case [4]: .serverLogout
        default: nil
        }
    }

    /// An `active` guest row numbered `number`.
    private static func activeGuest(_ number: Int, in registry: AccountRegistry) async throws -> AccountKey {
        try await active(number, access: .guest, replaces: .original, in: registry).key
    }

    /// An `active` member row numbered `number`.
    private static func activeMember(_ number: Int, in registry: AccountRegistry) async throws -> AccountKey {
        try await active(number, access: .member, replaces: .original, in: registry).key
    }

    /// A row numbered `number` of `guest`'s user at `creating(creatingStore)` that replaces `guest`.
    private static func replacing(_ guest: AccountKey, number: Int, in registry: AccountRegistry) async throws -> RegisteredAccount {
        guard case .found(let guestRow) = try await registry.account(guest) else {
            throw FixtureError.registrySetup
        }
        let row = try await registry.create(
            NewRegistration(
                key: try key(number), userId: guestRow.userId, deviceId: try DeviceId("NEW\(number)"), homeserver: guestRow.homeserver,
                access: .member, replaces: .replacing(guest), signIn: .password))
        guard case .applied(let storing) = try await registry.transition(row.key, from: row.sequence, to: .creating(.creatingStore)) else {
            throw FixtureError.registrySetup
        }
        return storing
    }

    /// An `active` row numbered `number`.
    private static func active(_ number: Int, access: AccountAccess, replaces: RowReplacement, in registry: AccountRegistry) async throws
        -> RegisteredAccount
    {
        let row = try await registry.create(
            NewRegistration(
                key: try key(number), userId: try UserId("@user\(number):example.org"), deviceId: try DeviceId("DEV\(number)"),
                homeserver: try HomeserverURL(validating: "https://example.org/"), access: access, replaces: replaces,
                signIn: access == .guest ? .withoutPassword : .password))
        guard case .applied(let storing) = try await registry.transition(row.key, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(row.key, from: storing.sequence, to: .active)
        else {
            throw FixtureError.registrySetup
        }
        return active
    }

    /// The account key numbered `number`.
    private static func key(_ number: Int) throws -> AccountKey {
        try AccountKey(String(repeating: "0", count: 30) + (number < 10 ? "0" : "") + String(number))
    }

    /// What the replaced guest's row became.
    private static func guestOutcome(_ outcome: ReplacementOutcome) -> ReplacedGuestOutcome? {
        guard case .applied(_, let guest) = outcome else {
            return nil
        }
        return guest
    }

    /// Whether a captured transition was refused as invalid.
    private static func isInvalid(_ result: Result<TransitionOutcome, RegistryFailure>) -> Bool {
        if case .failure(.invalidTransition) = result {
            return true
        }
        return false
    }

    /// The stored stage columns of `key`.
    private static func rawStage(of key: AccountKey, in url: URL) throws -> RawStage {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepared("SELECT stage, stage_detail FROM account WHERE account_key = '\(key.rawValue)'")
        guard try statement.step() == .row, case .integer(let code) = statement.column(at: 0), case .blob(let detail) = statement.column(at: 1) else {
            throw FixtureError.registrySetup
        }
        return RawStage(code: code, detail: detail)
    }

    /// Writes `key`'s stage columns as another build would.
    private static func setRawStage(of key: AccountKey, code: Int64, detail: [UInt8], in url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let blob = detail.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        try connection.execute("UPDATE account SET stage = \(code), stage_detail = X'\(blob)' WHERE account_key = '\(key.rawValue)'")
    }

    /// Turns a registry file back into version 1: the guest and sign-in columns and the guest table gone, the catalog at 1.
    private static func downgradeToVersionOne(_ url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("ALTER TABLE pending_server_logout DROP COLUMN begun_at")
        try connection.execute("DROP TABLE server_logout_notice")
        try connection.execute("ALTER TABLE account DROP COLUMN access")
        try connection.execute("ALTER TABLE account DROP COLUMN replaces")
        try connection.execute("ALTER TABLE account DROP COLUMN sign_in")
        try connection.execute("DROP TABLE pending_guest_leave")
        try connection.execute("UPDATE schema_module SET version = 1 WHERE module = 'registry'")
    }

    /// Turns a registry file back into version 2: the sign-in column gone, the catalog at 2.
    private static func downgradeToVersionTwo(_ url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("ALTER TABLE pending_server_logout DROP COLUMN begun_at")
        try connection.execute("DROP TABLE server_logout_notice")
        try connection.execute("ALTER TABLE account DROP COLUMN sign_in")
        try connection.execute("UPDATE schema_module SET version = 2 WHERE module = 'registry'")
    }

    /// The registry module's catalog row.
    private static func registryCatalog(_ url: URL) throws -> RegistryCatalogRow {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepared("SELECT version, min_writer_build FROM schema_module WHERE module = 'registry'")
        guard try statement.step() == .row, case .integer(let version) = statement.column(at: 0), case .integer(let floor) = statement.column(at: 1) else {
            throw FixtureError.registrySetup
        }
        return RegistryCatalogRow(version: version, minWriterBuild: floor)
    }
}

/// A row's stored stage columns.
private struct RawStage: Equatable {
    /// `stage`.
    let code: Int64
    /// `stage_detail`.
    let detail: [UInt8]
}

/// The registry module's catalog entry.
private struct RegistryCatalogRow: Equatable {
    /// `version`.
    let version: Int64
    /// `min_writer_build`.
    let minWriterBuild: Int64
}
