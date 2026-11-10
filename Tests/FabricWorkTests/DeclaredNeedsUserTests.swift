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

    /// A kind's own park's reason, declared with `.ownPark`, reaches the status of its parked intent, also worded per
    /// value; one that opens another intent, and the same reason through a registration that does not declare it, read
    /// as the shared park reason instead.
    @Test func kindsOwnParkReasonIsReadOnlyWhenDeclared() async throws {
        // Arrange
        let rig = try await StatusRig.make()
        let room = try TestRooms.r()
        let origin = try StatusRig.agentOrigin()
        let commands = try ["own", "reworded", "elsewhere"].map { body in
            try Command(SendCommand(room: room, body: body, txnId: .generate()), lane: .independent, origin: origin)
        }
        for command in commands {
            _ = try await rig.submitter.submit(command)
        }
        _ = try await rig.importer.importPending()
        for command in commands {
            try await rig.change(command.id) { header, txn throws(StoreFailure) in try IntentWrites.park(header, reason: OwnParks.declared.answer, in: &txn) }
        }
        let declared = OperationStatusReader(kinds: try RegisteredKinds([KindRegistration(DeclaredOwnParkSend.self, intentKinds: [SendKind.id])]))
        let undeclared = OperationStatusReader(kinds: try RegisteredKinds([KindRegistration(UndeclaredOwnParkSend.self, intentKinds: [SendKind.id])]))

        // Act
        let read = try await commands.asyncMap { try await declared.status(of: $0.id, kind: SendCommand.kind, readers: rig.owner.readers, inbox: rig.inbox) }
        let refused = try await commands.asyncMap { try await undeclared.status(of: $0.id, kind: SendCommand.kind, readers: rig.owner.readers, inbox: rig.inbox) }

        // Assert
        let shared = commands.map { OperationLookup.found(KindStatus.parked(OwnParks.declared.answer, opening: $0.id)) }
        #expect(read[0] == .found(.needsUser(OwnParks.declared.reason(opening: commands[0].id))))
        #expect(read[1] == .found(.needsUser(OwnParks.reworded(opening: commands[1].id))))
        #expect(read[2] == shared[2])
        #expect(refused == shared)
    }

    /// A declaration covers the reasons of its shape, whatever their sentence: `.park` a park sheet answer for a park that
    /// waits for the user with that park's shared wait reason, at any parked intent, and not another wait reason, a park
    /// that does not wait for the user or a record's; `.ownPark` its wait reason and park at the intent read, and not
    /// another intent, park or wait reason; a record's declaration its wait reason, sheet and answer for any record, and
    /// not another sheet, answer or wait reason, or a park's.
    @Test func declarationCoversExactlyItsShape() throws {
        // Arrange
        let reading = CommandID.random()
        let other = CommandID.random()
        let parks = [ParkReason.interactiveAuthRequired, .blockedByPolicy, .documentNeedsAttention(.globalAccountData(try EventType("m.direct")))].compactMap { park -> NeedsUserReason? in
            if case .needsUser(let reason) = KindStatus.parked(park, opening: other) { reason } else { nil }
        }
        let reworded = NeedsUserReason(wait: .forYouInFabric, sentence: "Another sentence.", destination: .parkedIntent(other), answer: .parkSheet(.blockedByPolicy))
        let ownWait = NeedsUserReason(wait: OwnParks.declared.wait, sentence: "Kit.", destination: .parkedIntent(other), answer: .parkSheet(.blockedByPolicy))
        let notForUser = NeedsUserReason(wait: .forYouInFabric, sentence: "Kit.", destination: .parkedIntent(other), answer: .parkSheet(.signedOut))
        let record = RecordSends.declared.reason(for: RecordReference("any"))
        let own = OwnParks.declared.reason(opening: reading)
        let ownReworded = OwnParks.reworded(opening: reading)
        let ownElsewhere = OwnParks.declared.reason(opening: other)
        let ownOtherPark = NeedsUserReason(wait: own.wait, sentence: own.sentence, destination: own.destination, answer: .parkSheet(.interactiveAuthRequired))
        let ownSharedWait = NeedsUserReason(wait: .forYouInFabric, sentence: own.sentence, destination: own.destination, answer: own.answer)
        let recordReworded = NeedsUserReason(wait: record.wait, sentence: "Another sentence.", destination: .record(RecordSends.declared.sheet, RecordReference("b")), answer: record.answer)
        let otherSheet = RecordSends.other.reason(for: RecordReference("any"))
        let otherAnswer = NeedsUserReason(wait: record.wait, sentence: record.sentence, destination: record.destination, answer: .command(CommandKindID("test.other")))
        let otherWait = NeedsUserReason(wait: WaitReasonName("for_other_person"), sentence: record.sentence, destination: record.destination, answer: record.answer)

        // Act
        let byPark = (parks + [reworded, ownWait, notForUser, record]).map { RegisteredNeedsUser.park.declares($0, reading: IntentID(reading)) }
        let byOwnPark = [own, ownReworded, ownElsewhere, ownOtherPark, ownSharedWait, record].map {
            RegisteredNeedsUser.ownPark(OwnParks.declared).declares($0, reading: IntentID(reading))
        }
        let byRecord = [record, recordReworded, otherSheet, otherAnswer, otherWait, parks[0]].map {
            RegisteredNeedsUser.record(RecordSends.declared).declares($0, reading: IntentID(reading))
        }

        // Assert
        #expect(parks.count == 3)
        #expect(byPark == [true, true, true, true, false, false, false])
        #expect(byOwnPark == [true, true, false, false, false, false])
        #expect(byRecord == [true, true, false, false, false, false])
    }
}

/// The own park of the test send registered as waiting on its own parked intent (`OwnParkSendRegistration`).
enum OwnParks {
    /// The declared reason: a wait reason no shared park gives, answered through the policy park's sheet.
    static let declared = OwnParkNeedsUser(wait: WaitReasonName("test_compare"), sentence: "Fabric needs you to compare the test values.", answer: .blockedByPolicy)

    /// The declared reason worded for one value.
    static func reworded(opening command: CommandID) -> NeedsUserReason {
        NeedsUserReason(wait: declared.wait, sentence: "Fabric needs you to compare these values.", destination: .parkedIntent(command), answer: .parkSheet(declared.answer))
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

/// The test send registered with its own readings, whose declaration each conformer chooses.
protocol TestSendRegistration: RegisteredCommandPayload where Success == ProbeSent {
    /// The send.
    var command: SendCommand { get }

    /// The registration of `command`.
    init(command: SendCommand)
}

/// The test send registered as waiting on a record sheet, whatever its intent's state and after its intent is gone.
protocol RecordSendRegistration: TestSendRegistration {}

/// The test send registered as waiting on its own parked intent with a reason of its own: its declared reason for a
/// send of `own`, the same worded for its value for `reworded`, and the declared reason opening another intent for
/// `elsewhere`.
protocol OwnParkSendRegistration: TestSendRegistration {}

extension TestSendRegistration {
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

    /// The shared meaning.
    static func failure(of reason: TerminalReason, payload: Self, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// None.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

extension RecordSendRegistration {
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
}

extension OwnParkSendRegistration {
    /// The own park's reason for a parked intent, by its body; the intent's state otherwise.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSent> {
        guard intent.state == .parked, case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendKind.self, in: snapshot),
            let command = try? CommandID(bytes: intent.id.bytes)
        else {
            return .followIntent
        }
        switch payload.body {
        case "reworded": return .needsUser(OwnParks.reworded(opening: command))
        case "elsewhere": return .needsUser(OwnParks.declared.reason(opening: .random()))
        default: return .needsUser(OwnParks.declared.reason(opening: command))
        }
    }

    /// Nothing once its intent is gone.
    static func reading(afterIntentOf command: CommandID, payload: Self, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSent>
    {
        .unknown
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

/// The own-park send declaring its reason.
struct DeclaredOwnParkSend: OwnParkSendRegistration {
    /// The send.
    let command: SendCommand

    /// The declared own park.
    static let needsUserReasons = [RegisteredNeedsUser.ownPark(OwnParks.declared)]

    /// The registration of `command`.
    init(command: SendCommand) {
        self.command = command
    }
}

/// The own-park send declaring nothing.
struct UndeclaredOwnParkSend: OwnParkSendRegistration {
    /// The send.
    let command: SendCommand

    /// The registration of `command`.
    init(command: SendCommand) {
        self.command = command
    }
}
