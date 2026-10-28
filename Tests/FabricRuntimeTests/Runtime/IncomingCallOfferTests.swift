import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// ES 1.4.7's Calls row as the owner's ledger reads it (CR-W12-74, N03), through the account's production composition
/// (`AccountComposition`, whose notification ledger is the one every owner registers): its `incomingCalls` answers from
/// the registry row's access and the server facts the account store holds, read in the ledger's own transaction. A
/// member's rings are always answerable; a guest's only while the stored facts advertise v1.2 or later, so a guest whose
/// facts were never recorded, or whose server advertises only v1.1, is not offered calls, and an access this build
/// does not know is treated as a guest's.
@Suite(.serialized, .scratchDirectory)
struct IncomingCallOfferTests {
    /// Each account and stored facts give the availability ES 1.4.7's Calls row names.
    @Test(arguments: IncomingCallOfferCase.all)
    func composedLedgerRingsAsTheAccessAndTheStoredVersionsAllow(_ entry: IncomingCallOfferCase) async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let row = try await unit.signIn(access: entry.access)
        let composition = try AccountComposition(context: AccountContext(account: row, role: .app, environment: unit.environment))
        let store = StoreLocation(root: unit.paths, account: row.key)
        let lease = try await FileLeaseAcquirer(modules: composition.modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: unit.custodian.sealingKey(for: row.key), feed: ChangeFeed())
        let facts = try entry.versions.map { versions in
            ServerFacts(
                versions: .known(SupportedVersions(versions: versions)), capabilities: .unknown(.notYetLoaded), mediaConfig: .unknown(.notYetLoaded),
                authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
        }
        let offer = composition.ledger.configuration.incomingCalls

        // Act
        let availability = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) {
            txn throws(StoreFailure) -> IncomingCallAvailability in
            if let facts {
                try ServerFactsRecord.record(facts, in: &txn)
            }
            return try offer.availability(in: txn)
        }.value
        await writer.release()

        // Assert
        #expect(availability == entry.expected)
    }
}

/// One account and stored server facts, with the availability of its rings.
struct IncomingCallOfferCase: Sendable, CustomTestStringConvertible {
    /// Every case.
    static let all = [
        IncomingCallOfferCase(access: .member, versions: nil, expected: .answerable),
        IncomingCallOfferCase(access: .member, versions: ["v1.1"], expected: .answerable),
        IncomingCallOfferCase(access: .guest, versions: nil, expected: .notOffered),
        IncomingCallOfferCase(access: .guest, versions: ["v1.1"], expected: .notOffered),
        IncomingCallOfferCase(access: .guest, versions: ["v1.1", "v1.2"], expected: .answerable),
        IncomingCallOfferCase(access: .unknown(9), versions: ["v1.1", "v1.2"], expected: .answerable),
        IncomingCallOfferCase(access: .unknown(9), versions: ["v1.1"], expected: .notOffered),
    ]

    /// The registry row's access.
    let access: AccountAccess
    /// The versions the stored facts advertise; `nil` when no facts were recorded.
    let versions: [String]?
    /// The availability the ledger reads.
    let expected: IncomingCallAvailability

    /// The case, for the test's name.
    var testDescription: String {
        "\(access) with \(versions.map { $0.joined(separator: ",") } ?? "no facts")"
    }
}
