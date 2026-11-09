import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Power loss across the creation journal (EI 1.9; backbone 2.4, 5.4; DC 20.3): login writes the registry row
/// `creating`, the sealing-key item, the row's `creatingStore` stage, the store file (built as `.creating` and renamed
/// into place), its binding and its creation transaction, then the row's `active`. A `PowerCutMatrix` runs the app's
/// production creation (`AccountCreation` with `AppStoreCreation`) and cuts the power at every durable instant of the
/// registry and the store; the Keychain double's items are copied into each image as they were at the cut (the
/// Keychain is outside SQLite and keeps what it returned). The next launch's `CreationRecovery` must then leave either
/// no trace of the account or a whole one.
@Suite(.scratchDirectory)
struct CreationPowerLossTests {
    /// At every cut the next launch's recovery leaves nothing of the account (no row, no item, no account folder) or
    /// the whole account (`active`, its item, its store holding the credentials), and the whole one once the creation
    /// had returned; some cuts leave each.
    @Test func everyPowerCutDuringCreationLeavesNoAccountOrAWholeOneAfterTheNextLaunch() async throws {
        // Arrange
        let workload = CreationJournalWorkload()
        let tally = CreationTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: CreationJournalWorkload.models) { cutCase, reading in
            tally.record(reading)
            return CreationJournalWorkload.violations(of: cutCase, in: reading)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.cuts >= 10)
        #expect(tally.undone > 0)
        #expect(tally.whole > 0)
    }
}

/// One step of the creation journal workload.
private enum CreationJournalStep: Sendable, Hashable, CustomStringConvertible {
    /// The app process starts on the root: its registry and pending logouts open.
    case launch
    /// The app creates the account of a signed-in session.
    case create

    /// The step as a finding names it.
    var description: String {
        switch self {
        case .launch: "launch"
        case .create: "create"
        }
    }
}

/// What the next launch leaves of the account after its recovery ran.
private enum CreationJournalReading: Sendable, Hashable {
    /// The registry's rows, the account folders and the sealing-key items no row names.
    case recovered(rows: [CreatedRow], folders: [String], strayItems: Int)
    /// Launching, recovering or reading failed (described).
    case refused(String)
}

/// One registry row after the recovery, with what backs it.
private struct CreatedRow: Sendable, Hashable {
    /// The account key.
    let key: String
    /// Whether the row is `active`; any other stage is described in `stage`.
    let stage: String
    /// Whether the Keychain holds its sealing-key item.
    let item: Bool
    /// Whether its store holds the credentials row.
    let credentials: Bool

    /// Whether this is the whole account: `active`, its item and its credentials.
    var isWhole: Bool {
        stage == "active" && item && credentials
    }
}

/// The app's production creation on a root whose registry exists, cut at every durable instant.
private struct CreationJournalWorkload: PowerCutScenario {
    /// The Keychain double of the run in progress, which the cut copies into its images.
    private let live = LiveKeychain()

    /// The namespace of every run's Keychain items.
    static let namespace = KeychainNamespace.testRun("power-cut-creation")
    /// The name of the file in an image holding the Keychain's items at the cut.
    static let keychainFile = "keychain-items-at-the-cut"

    /// Launch, then create.
    var steps: [CreationJournalStep] { [.launch, .create] }

    /// The image of each cut: every unsynced write lost. The journal's question is which commits of which file a cut
    /// keeps, and every commit of the registry and the store syncs before it returns, so a write of the commit in
    /// flight that landed anyway gives the image of the next cut, after that sync; torn and partly landed writes
    /// within one file are `PowerLossMatrixTests`'.
    static func models(_ point: PowerCutPoint) -> [PowerLossModel] {
        [.allUnsyncedWritesLost]
    }

    /// A first launch on the empty root creates the registry and closes it.
    func seed(_ root: URL) async throws {
        _ = try await RuntimeUnit.make(root: .at(root), keychain: .shared(GatedKeychain(), Self.namespace))
    }

    /// Launches the app on the root over an empty Keychain and creates an account.
    func operate(_ root: URL, steps: PowerCutSteps<CreationJournalStep>) async throws {
        let keychain = GatedKeychain()
        live.set(keychain)
        var unit: RuntimeUnit?
        defer { withExtendedLifetime(unit) {} }
        try await steps.perform { step in
            switch step {
            case .launch:
                unit = try await RuntimeUnit.make(root: .at(root), keychain: .shared(keychain, Self.namespace))
            case .create:
                guard let unit else { throw CreationJournalError.notLaunched }
                let creation = AccountCreation(
                    stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
                _ = try await creation.create(for: .member(try Self.session()))
            }
        }
    }

    /// Copies the Keychain's items as they are at the cut into the image.
    func captureOutside(into image: URL) {
        let lines = live.items.map { item, bytes in
            "\(item.service)\t\(item.account)\t\(bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())"
        }
        try? Data(lines.sorted().joined(separator: "\n").utf8).write(to: image.appending(path: Self.keychainFile))
    }

    /// The new account's folder has a random name; the comparison of the two runs' calls names it `new`.
    func comparablePath(_ relative: String) -> String {
        var components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if components.count > 1, components[0] == "accounts" {
            components[1] = "new"
        }
        return components.joined(separator: "/")
    }

    /// The store's `.creating` file and its log are `PowerLossMatrixTests`' to cut
    /// (`powerCutDuringAccountStoreCreationLeavesNoStoreOrAWholeOne`): until the rename the journal sees no store at
    /// all. The journal's own instants are the registry's and those of the store in place.
    func cutsAround(_ relative: String) -> Bool {
        !relative.contains(".creating")
    }

    /// The next launch on the image, over the Keychain as the cut left it, runs the launch's recovery and reads the
    /// registry's rows, their items and credentials, the account folders and the stray items.
    func read(_ image: URL) async -> CreationJournalReading {
        do {
            let keychain = try Self.keychain(in: image)
            try FileManager.default.removeItem(at: image.appending(path: Self.keychainFile))
            let unit = try await RuntimeUnit.make(root: .at(image), keychain: .shared(keychain, Self.namespace))
            _ = await unit.environment.creationRecovery.recoverInterrupted()
            var rows: [CreatedRow] = []
            for row in try await unit.registry.accounts() {
                let stage = row.stage == .active ? "active" : String(describing: row.stage)
                let item = keychain.value(of: Self.namespace.sealingKeyItem(row.key)) != nil
                rows.append(CreatedRow(key: row.key.rawValue, stage: stage, item: item, credentials: try await Self.credentials(of: row.key, in: unit)))
            }
            let named = Set(rows.map(\.key))
            let stray = keychain.items.keys.filter { !named.contains($0.account) }.count
            let folders = ((try? FileManager.default.contentsOfDirectory(atPath: unit.paths.accounts.path(percentEncoded: false))) ?? []).sorted()
            return .recovered(rows: rows, folders: folders, strayItems: stray)
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// Nothing of the account or the whole account, and the whole one once the creation had returned.
    static func violations(of cutCase: PowerCutCase<CreationJournalStep>, in reading: CreationJournalReading) -> [String] {
        guard case .recovered(let rows, let folders, let stray) = reading else {
            return ["the next launch could not recover: \(reading)"]
        }
        var found: [String] = []
        if rows.count > 1 {
            found.append("\(rows.count) rows for one creation")
        }
        for row in rows where !row.isWhole {
            found.append("a partial account stays: \(row)")
        }
        if rows.isEmpty, !folders.isEmpty || stray != 0 {
            found.append("no row, but \(folders) folders and \(stray) items stay")
        }
        if let row = rows.first, folders != [row.key] || stray != 0 {
            found.append("the account's row stays with folders \(folders) and \(stray) stray items")
        }
        if case .finished = cutCase.progress, rows.first?.isWhole != true {
            found.append("the creation returned, but the next launch has no whole account: \(rows)")
        }
        return found
    }

    /// Whether `account`'s store holds its credentials row, read with its sealing key.
    private static func credentials(of account: AccountKey, in unit: RuntimeUnit) async throws -> Bool {
        let store = StoreLocation(root: unit.paths, account: account)
        guard FilePresence.of(store.paths.store) == .present else {
            return false
        }
        let pool = try ReaderPool(store: store, connections: .forRole(.agent), profile: .host, sealing: unit.custodian.sealingKey(for: account))
        let presence = try await pool.read { snapshot throws(StoreFailure) in try CredentialsRecord.exists(in: snapshot) }.value
        return presence == .written
    }

    /// The Keychain double holding the items the image's capture file lists.
    private static func keychain(in image: URL) throws -> GatedKeychain {
        let keychain = GatedKeychain()
        let text = try String(contentsOf: image.appending(path: keychainFile), encoding: .utf8)
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 3 else {
                throw CreationJournalError.unreadableKeychainLine(String(line))
            }
            var bytes: [UInt8] = []
            var hex = Substring(fields[2])
            while hex.count >= 2, let byte = UInt8(hex.prefix(2), radix: 16) {
                bytes.append(byte)
                hex = hex.dropFirst(2)
            }
            keychain.place(KeychainItemName(service: fields[0], account: try AccountKey(fields[1])), bytes: bytes)
        }
        return keychain
    }

    /// A session as a password sign-in issues it.
    private static func session() throws -> SignedInSession {
        SignedInSession(
            homeserver: try HomeserverURL(validating: "https://silent.invalid"), userId: try UserId("@creator:fabric.test"),
            deviceId: try DeviceId("CREATORDEV"), api: .legacy,
            tokens: IssuedTokens(
                access: AccessToken("creation-token"), refresh: .notIssued, lifetime: .unstated,
                issuedAt: .unknown(.notReportedByServer)), signIn: .password)
    }
}

/// Why the creation workload could not go on.
private enum CreationJournalError: Error {
    /// The creation came before the launch.
    case notLaunched
    /// A line of an image's Keychain capture file is not `service, account, hex`.
    case unreadableKeychainLine(String)
}

/// The Keychain double of the run in progress, read by the cut on the cutting thread.
private final class LiveKeychain: Sendable {
    /// The Keychain, once a run set it.
    private let keychain = Mutex<GatedKeychain?>(nil)

    /// Makes `keychain` the run's.
    func set(_ keychain: GatedKeychain) {
        self.keychain.withLock { $0 = keychain }
    }

    /// The run's items now, none before a run set its Keychain.
    var items: [KeychainItemName: [UInt8]] {
        keychain.withLock { $0 }?.items ?? [:]
    }
}

/// What the next launches left, beyond the findings.
private final class CreationTally: Sendable {
    /// Undone and whole readings.
    private let counts = Mutex(CreationTallyCounts())

    /// Counts one reading.
    func record(_ reading: CreationJournalReading) {
        guard case .recovered(let rows, _, _) = reading else {
            return
        }
        counts.withLock { counts in
            if rows.isEmpty {
                counts.undone += 1
            } else if rows.allSatisfy(\.isWhole) {
                counts.whole += 1
            }
        }
    }

    /// Images after which the next launch left no account.
    var undone: Int { counts.withLock { $0.undone } }
    /// Images after which the next launch had the whole account.
    var whole: Int { counts.withLock { $0.whole } }
}

/// The counts of a creation tally.
private struct CreationTallyCounts {
    /// Readings with no account.
    var undone = 0
    /// Readings with the whole account.
    var whole = 0
}
