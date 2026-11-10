import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// A kind's own reading reaches the operation's status as `needsUser` only with a reason the kind declares
/// (`RegisteredCommandPayload.needsUserReasons`, agent access 4.7), so every reason a sheet or `answerNeedsUser` meets is
/// one AA-T16 checked.
@Suite(.scratchDirectory) struct DeclaredNeedsUserTests {
    /// Through a registration that declares the record sheet, a live intent and a success the engine deleted both read
    /// the sheet's reason, and a reason naming a sheet the kind does not declare reads as running; through one that
    /// declares nothing, all three read as running.
    @Test func kindsNeedsUserReasonIsReadOnlyWhenDeclared() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let origin = try StatusRig.agentOrigin()
        let commands = try ["live", "misnamed", "gone"].map { body in
            try Command(SendCommand(room: room, body: body, txnId: .generate()), lane: .independent, origin: origin)
        }
        for command in commands {
            _ = try await rig.submitter.submit(command)
        }
        _ = try await rig.importer.importPending()
        try await rig.change(commands[2].id) { header, txn throws(StoreFailure) in try IntentWrites.succeed(header, retention: .delete, in: &txn) }
        let declared = OperationStatusReader(kinds: try RegisteredKinds([KindRegistration(DeclaredRecordSend.self, intentKinds: [SendKind.id])]))
        let undeclared = OperationStatusReader(kinds: try RegisteredKinds([KindRegistration(UndeclaredRecordSend.self, intentKinds: [SendKind.id])]))

        // Act
        let read = try await commands.asyncMap { try await declared.status(of: $0.id, kind: SendCommand.kind, readers: rig.owner.readers, inbox: rig.inbox) }
        let refused = try await commands.asyncMap { try await undeclared.status(of: $0.id, kind: SendCommand.kind, readers: rig.owner.readers, inbox: rig.inbox) }

        // Assert
        #expect(read == [.found(.needsUser(RecordSends.reason(for: "live"))), .found(.running(.unmeasured)), .found(.needsUser(RecordSends.reason(for: "gone")))])
        #expect(refused == [.found(.running(.unmeasured)), .found(.running(.unmeasured)), .found(.running(.unmeasured))])
    }

    /// A declaration covers exactly its reasons: `.park` what `KindStatus.parked` gives a park that needs the user, for
    /// the intent it opens, and not a reworded one or a record's; a record's declaration its reason for any record, and
    /// not one with another sheet or answer, or a park's.
    @Test func declarationCoversExactlyItsReasons() throws {
        // Arrange
        let intent = CommandID.random()
        let parks = [ParkReason.interactiveAuthRequired, .blockedByPolicy].compactMap { park -> NeedsUserReason? in
            if case .needsUser(let reason) = KindStatus.parked(park, opening: intent) { reason } else { nil }
        }
        let reworded = NeedsUserReason(wait: .forYouInFabric, sentence: "Another sentence.", destination: .parkedIntent(intent), answer: .parkSheet(.blockedByPolicy))
        let record = RecordSends.declared.reason(for: RecordReference("any"))
        let otherSheet = RecordSends.other.reason(for: RecordReference("any"))
        let otherAnswer = NeedsUserReason(wait: record.wait, sentence: record.sentence, destination: record.destination, answer: .command(CommandKindID("test.other")))

        // Act
        let byPark = (parks + [reworded, record]).map(RegisteredNeedsUser.park.declares)
        let byRecord = [record, otherSheet, otherAnswer, parks[0]].map(RegisteredNeedsUser.record(RecordSends.declared).declares)

        // Assert
        #expect(byPark == [true, true, false, false])
        #expect(byRecord == [true, false, false, false])
    }
}

/// The record sheets of the test send registered as waiting on a record (`RecordSendRegistration`).
enum RecordSends {
    /// The sheet the declaring registration declares.
    static let declared = RecordNeedsUser(
        wait: .forYouInFabric, sentence: "Confirm the record in Fabric.", sheet: RecordSheetName("test.record"), answer: CommandKindID("test.confirmRecord"))
    /// A sheet no registration declares.
    static let other = RecordNeedsUser(
        wait: .forYouInFabric, sentence: "Confirm the record in Fabric.", sheet: RecordSheetName("test.other"), answer: CommandKindID("test.confirmRecord"))

    /// The reason a send of `body` reads: the other sheet's for `misnamed`, the declared sheet's otherwise.
    static func reason(for body: String) -> NeedsUserReason {
        (body == "misnamed" ? other : declared).reason(for: RecordReference(body))
    }
}

/// The test send registered as waiting on a record sheet, whatever its intent's state and after its intent is gone,
/// whose declaration each conformer chooses.
protocol RecordSendRegistration: RegisteredCommandPayload where Success == ProbeSent {
    /// The send.
    var command: SendCommand { get }

    /// The registration of `command`.
    init(command: SendCommand)
}

extension RecordSendRegistration {
    /// `test.send`.
    static var kind: CommandKindID { SendCommand.kind }
    /// The send's versions.
    static var payloadVersions: DeclaredPayloadVersions { SendCommand.payloadVersions }
    /// Any context.
    static var submission: SubmissionRule { .anyContext }
    /// The agent submits it.
    static var consent: ConsentRule { .agentSubmits }
    /// None.
    static var failureReasons: [KindFailureReason] { [] }
    /// None.
    static var waits: [RegisteredWait] { [] }
    /// Before import only.
    static var cancelRule: CancelRule { .beforeImportOnly }
    /// A message send.
    var actionClass: PayloadActionClass { .is(.converse) }
    /// Nothing to show.
    var preview: CommandPreview { CommandPreview(rows: [], stepLine: .none) }

    /// Decodes the send.
    init(json: JSONView) throws(JSONDecodingError) {
        self.init(command: try SendCommand(json: json))
    }

    /// Encodes the send.
    func jsonValue() -> JSONValue {
        command.jsonValue()
    }

    /// The record sheet's reason for the intent's body.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSent> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendKind.self, in: snapshot) else {
            return .followIntent
        }
        return .needsUser(RecordSends.reason(for: payload.body))
    }

    /// The record sheet's reason for the kept payload's body.
    static func reading(afterIntentOf command: CommandID, payload: Self, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSent>
    {
        .needsUser(RecordSends.reason(for: payload.command.body))
    }

    /// The shared meaning.
    static func failure(of reason: TerminalReason, payload: Self, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// None.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// The record send declaring its sheet.
struct DeclaredRecordSend: RecordSendRegistration {
    /// The send.
    let command: SendCommand

    /// The declared sheet.
    static let needsUserReasons = [RegisteredNeedsUser.record(RecordSends.declared)]

    /// The registration of `command`.
    init(command: SendCommand) {
        self.command = command
    }
}

/// The record send declaring nothing.
struct UndeclaredRecordSend: RecordSendRegistration {
    /// The send.
    let command: SendCommand

    /// The registration of `command`.
    init(command: SendCommand) {
        self.command = command
    }
}
