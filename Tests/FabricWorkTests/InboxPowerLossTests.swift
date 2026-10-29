import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// Power loss across the inbox's cross-file protocol (backbone 2.4, 4.2; DC 5.6, 20.3): a command is appended to
/// `inbox.sqlite` with a power-safe commit, imported by the owner in one account-store transaction that writes its
/// intent and its `imported_command` tombstone, and only then deleted from the inbox. A `PowerCutMatrix` cuts the
/// power at every durable instant of two submissions, an import, a third submission and a second import, under every
/// power-loss model, and lets the next owner acquire the image and import: no command whose submission returned may be
/// neither in the inbox nor imported, and none may be imported twice.
@Suite(.scratchDirectory)
struct InboxPowerLossTests {
    /// At every cut the next owner ends with exactly one intent per command whose submission returned (and at most the
    /// one in flight), never a duplicate, and an empty inbox; some cuts fall between the import commit and the inbox
    /// delete (the next owner finds the rows already imported), and some before the import (it imports them itself).
    @Test func everyPowerCutAcrossImportAndInboxDeleteLosesNoSubmittedCommandAndImportsNoneTwice() async throws {
        // Arrange
        let workload = InboxWorkload()
        let tally = InboxTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: InboxWorkload.models) { cutCase, reading in
            tally.record(reading)
            return InboxWorkload.violations(of: cutCase, in: reading)
        }

        // Assert
        #expect(report.findings == [])
        #expect(report.cuts >= 12)
        #expect(report.cases.count == report.cuts * 3)
        #expect(tally.foundAlreadyImported > 0)
        #expect(tally.importedByTheSuccessor > 0)
    }
}

/// One step of the inbox workload.
private enum InboxStep: Sendable, Hashable, CustomStringConvertible {
    /// The owner acquires the account store and opens the inbox.
    case open
    /// A command creating the room with this key is submitted to the inbox.
    case submit(String)
    /// The owner imports the inbox: one import transaction, then the delete of the imported rows.
    case importPending

    /// The submitted command's key.
    var key: String? {
        if case .submit(let key) = self { key } else { nil }
    }

    /// The step as a finding names it.
    var description: String {
        switch self {
        case .open: "open"
        case .submit(let key): "submit \(key)"
        case .importPending: "import"
        }
    }
}

/// What the next owner ends with after acquiring an image and importing its inbox.
private enum InboxReading: Sendable, Hashable {
    /// The keys of the intents in the store (one per imported command), the rows left in the inbox, and how many
    /// commands the successor's import imported itself or found already imported.
    case recovered(intents: [String], leftInInbox: Int, imported: Int, alreadyImported: Int)
    /// Acquiring, opening or importing failed (described).
    case refused(String)
}

/// Why the workload could not go on.
private enum InboxWorkloadError: Error, CustomStringConvertible {
    /// A step that needs the owner came before the open.
    case notOpened
    /// An import imported other commands than the ones submitted since the last import.
    case unexpectedImport(imported: Int, expected: Int)

    /// The error as a finding prints it.
    var description: String {
        switch self {
        case .notOpened: "a step ran before the open"
        case .unexpectedImport(let imported, let expected): "the import imported \(imported) commands, not \(expected)"
        }
    }
}

/// Submissions and imports on the production inbox, importer and fenced writer, over an account store from the
/// template and an inbox created by the seed.
private struct InboxWorkload: PowerCutScenario {
    /// Two submissions, an import, a third submission, a second import.
    var steps: [InboxStep] {
        [.open, .submit("one"), .submit("two"), .importPending, .submit("three"), .importPending]
    }

    /// The images of each cut: every unsynced write lost, a seeded subset lost and a torn sector.
    static func models(_ point: PowerCutPoint) -> [PowerLossModel] {
        let seed: UInt64 =
            switch point {
            case .beforeCall(let ordinal): UInt64(ordinal.value)
            case .afterLastCall: 0
            }
        return [.allUnsyncedWritesLost, .seededSubsetLost(seed: seed), .tornSector(seed: seed)]
    }

    /// The account store from the template, with a fixed identity, and its empty inbox, both closed.
    func seed(_ root: URL) async throws {
        let fixture = try WorkFixture(rootURL: root, creation: .useExisting)
        try await StoreTemplates.createAccountStore(
            fixture.store, identity: try StoreID(bytes: Array(repeating: 0x1B, count: 16)), modules: fixture.modules,
            creator: .app)
        _ = try await fixture.inbox()
    }

    /// The owner acquires, the app submits through the production submitter, the owner imports with the production
    /// importer on a manual clock.
    func operate(_ root: URL, steps: PowerCutSteps<InboxStep>) async throws {
        let fixture = try WorkFixture(rootURL: root, creation: .useExisting)
        let time = ManualTimeSource()
        var session: InboxSession?
        var submittedSinceImport = 0
        defer { withExtendedLifetime(session) {} }
        try await steps.perform { step in
            switch step {
            case .open:
                session = try await InboxSession.open(fixture, time: time)
            case .submit(let key):
                guard let session else { throw InboxWorkloadError.notOpened }
                _ = try await session.submitter.submit(try Command(CreateRoomCommand(key: key), lane: .independent, origin: .ui))
                submittedSinceImport += 1
            case .importPending:
                guard let session else { throw InboxWorkloadError.notOpened }
                let report = try await session.importer.importPending()
                guard report.imported.count == submittedSinceImport else {
                    throw InboxWorkloadError.unexpectedImport(imported: report.imported.count, expected: submittedSinceImport)
                }
                submittedSinceImport = 0
            }
        }
        await session?.owner.release()
    }

    /// The next owner acquires the image's store, imports its inbox with the production importer and reads the
    /// intents' keys and the rows left.
    func read(_ image: URL) async -> InboxReading {
        do {
            let fixture = try WorkFixture(rootURL: image, creation: .useExisting)
            let session = try await InboxSession.open(fixture, time: ManualTimeSource())
            let report = try await session.importer.importPending()
            var keys: [String] = []
            for header in try await session.owner.allIntents() {
                guard case .found(let payload) = try await session.owner.payload(header.id, as: CreateRoomKind.self) else {
                    return .refused("intent \(header.id) is not a room creation")
                }
                keys.append(payload.key)
            }
            let left = try await readableRows(session.inbox).count
            await session.owner.release()
            return .recovered(
                intents: keys.sorted(), leftInInbox: left, imported: report.imported.count,
                alreadyImported: report.alreadyImported.count)
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// Every command whose submission returned is imported exactly once, at most the one in flight besides, nothing is
    /// imported twice, and the next owner's import leaves the inbox empty.
    static func violations(of cutCase: PowerCutCase<InboxStep>, in reading: InboxReading) -> [String] {
        guard case .recovered(let intents, let left, _, _) = reading else {
            return ["the next owner could not recover: \(reading)"]
        }
        let submitted = cutCase.returned.compactMap(\.key)
        let inFlight: [String] =
            switch cutCase.progress {
            case .during(.submit(let key)): [key]
            case .during, .finished: []
            }
        var found: [String] = []
        for key in submitted where !intents.contains(key) {
            found.append("command \(key) was submitted but is neither in the inbox nor imported")
        }
        for (key, count) in Dictionary(grouping: intents, by: \.self).mapValues(\.count) where count > 1 {
            found.append("command \(key) was imported \(count) times")
        }
        for key in Set(intents) where !submitted.contains(key) && !inFlight.contains(key) {
            found.append("command \(key) was imported but its submission had not started")
        }
        if left != 0 {
            found.append("the next owner's import left \(left) rows in the inbox")
        }
        return found
    }
}

/// One owner process's inbox pieces: its writer, the inbox, the app's submitter and the importer.
private struct InboxSession {
    /// The owner's writer and readers.
    let owner: Owner
    /// The inbox.
    let inbox: InboxWriter
    /// The app's submitter.
    let submitter: InboxCommandSubmitter
    /// The owner's importer.
    let importer: CommandImporter

    /// Acquires `fixture`'s store as the app and opens its inbox.
    static func open(_ fixture: WorkFixture, time: ManualTimeSource) async throws -> InboxSession {
        let owner = try await fixture.owner(role: .app)
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())), time: time.timeSource)
        return InboxSession(owner: owner, inbox: inbox, submitter: submitter, importer: importer)
    }
}

/// What the next owners' imports showed, beyond the findings.
private final class InboxTally: Sendable {
    /// The counts.
    private let counts = Mutex(InboxTallyCounts())

    /// Counts one reading.
    func record(_ reading: InboxReading) {
        guard case .recovered(_, _, let imported, let alreadyImported) = reading else {
            return
        }
        counts.withLock { counts in
            if alreadyImported > 0 {
                counts.foundAlreadyImported += 1
            }
            if imported > 0 {
                counts.importedByTheSuccessor += 1
            }
        }
    }

    /// Images whose inbox still held rows the store had already imported: the cut fell between the import commit and
    /// the inbox delete.
    var foundAlreadyImported: Int { counts.withLock { $0.foundAlreadyImported } }
    /// Images whose inbox held rows the store had not imported: the successor imported them.
    var importedByTheSuccessor: Int { counts.withLock { $0.importedByTheSuccessor } }
}

/// The counts of an inbox tally.
private struct InboxTallyCounts {
    /// Images with rows already imported.
    var foundAlreadyImported = 0
    /// Images with rows the successor imported.
    var importedByTheSuccessor = 0
}
