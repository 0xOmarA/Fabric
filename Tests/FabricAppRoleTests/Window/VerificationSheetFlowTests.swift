import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestTime
import FabricUI
import FabricWork
import Synchronization
import Testing

/// What a verification sheet of the window does with the user's answer and the flow's later reads (ES 1.8.11, EI 1.24,
/// 1.34): an incoming request is presented once, at its request step; the user's decline is recorded as exactly one
/// `e2ee.verification` command acting on the flow; the sheet follows the flow to its end and, once the flow moved, never
/// says the other side did not answer; a flow that never moves gets the no-response notice at exactly the sheet's
/// response wait on the account's clock; a closed sheet is never presented again for its flow. The flows are the reads
/// EI's reader returns, fed to `AccountVerifications` as its watch feeds them, and the commands are recorded as the
/// inbox would hold them. Weaker oracle: no store, no owner and no window; the owner applying the decline is
/// FabricE2EETests' and the integration suite's, the window showing the sheet `VerificationCompositionTests`'.
@MainActor
struct VerificationSheetFlowTests {
    /// An incoming request is presented exactly once, at its request step. The user's decline records exactly one
    /// command, a cancel of that flow; the read of the flow ended by that cancel moves the sheet to the flow's end with
    /// nothing pending, and the response wait is gone, so a full response wait later the sheet still has no notice.
    @Test func incomingRequestPresentsOnceAndItsDeclineRecordsOneCancelThatTheEndedFlowShows() async throws {
        // Arrange
        let rig = try FlowRig()
        rig.verifications.take([rig.request])
        let sheet = try #require(rig.verifications.shown)
        let firstStep = sheet.state.step

        // Act
        sheet.perform(.cancel)
        await sheet.settled()
        await rig.time.settle()
        let waitsWhilePending = rig.time.sleeperCount
        rig.verifications.take([try rig.request.ended(.cancelled(by: .local(.user), code: .user))])
        await rig.time.advance(by: VerificationSheetModel.responseWait)
        let ended = sheet.state

        // Assert
        #expect(rig.presented.count == 1)
        #expect(firstStep == .incomingRequest)
        #expect(try rig.commands.recorded() == [.act(rig.request.id, .cancel)])
        #expect(waitsWhilePending == 1)
        #expect(ended.step == .finished(.cancelled(by: .local(.user), code: .user)))
        #expect(ended.pending == nil)
        #expect(ended.notice == nil)
        #expect(rig.time.sleeperCount == 0)
        #expect(rig.verifications.shown === sheet)
    }

    /// A decline the flow never answers keeps the sheet waiting until exactly the response wait has passed on the
    /// account's clock, and then says the other side did not answer.
    @Test func aDeclineTheFlowNeverAnswersShowsNoResponseAtExactlyTheResponseWait() async throws {
        // Arrange
        let rig = try FlowRig()
        rig.verifications.take([rig.request])
        let sheet = try #require(rig.verifications.shown)
        sheet.perform(.cancel)
        await sheet.settled()
        await rig.time.settle()

        // Act
        await rig.time.advance(by: VerificationSheetModel.responseWait - .milliseconds(1))
        let justBefore = sheet.state
        await rig.time.advance(by: .milliseconds(1))
        let after = sheet.state

        // Assert
        #expect(justBefore.pending == .cancel)
        #expect(justBefore.notice == nil)
        #expect(after.pending == nil)
        #expect(after.notice == .noResponse)
    }

    /// A sheet the user closed is not presented again for its flow, however often the flow is read open again, while
    /// another open flow read afterwards gets a sheet of its own.
    @Test func aClosedSheetStaysClosedAcrossLaterReadsWhileAnotherOpenFlowGetsOne() async throws {
        // Arrange
        let rig = try FlowRig()
        let other = try FlowRig.request("flow-from-bob", startedAt: 2_000)
        rig.verifications.take([rig.request])
        let sheet = try #require(rig.verifications.shown)

        // Act
        rig.verifications.closed(sheet)
        rig.verifications.take([rig.request])
        rig.verifications.take([rig.request])
        let shownAfterRereads = rig.verifications.shown
        rig.verifications.take([rig.request, other])

        // Assert
        #expect(shownAfterRereads == nil)
        #expect(rig.presented.map(\.flowID) == [rig.request.id, other.id])
        #expect(rig.verifications.shown?.flowID == other.id)
    }
}

/// One account's verifications over scripted reads, on a manual clock, with the sheets presented and the commands
/// recorded.
@MainActor
private final class FlowRig {
    /// The request of the scenario: Bob's device asks this device.
    let request: FlowSummary
    /// The account's clocks.
    let time = ManualTimeSource()
    /// The commands the sheets recorded.
    let commands = RecordedVerificationCommands()
    /// The verifications under test.
    let verifications: AccountVerifications
    /// The sheets presented, in order.
    private(set) var presented: [VerificationSheetModel] = []

    /// Verifications whose window records what it is asked to show.
    init() throws {
        request = try Self.request("flow-from-alice", startedAt: 1_000)
        verifications = AccountVerifications(source: UnreadFlows(), feed: ChangeFeed(), commands: commands, time: time.timeSource, languages: ["en"])
        verifications.present = { [unowned self] in presented.append($0) }
    }

    /// A request `id` a peer's device sent this device, received at `startedAt`, its prompt open for two minutes.
    static func request(_ id: String, startedAt: Int64) throws -> FlowSummary {
        let phase = VerificationPhase.requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: startedAt), buffered: []))
        return FlowSummary(
            StoredFlow(
                identity: FlowIdentity(
                    id: try FlowID(id), transport: .toDevice, role: .responder, peerUser: try UserId("@bob:example.org"), peerDevice: try DeviceId("BOBDEV"),
                    pinned: nil),
                state: VerificationFlowState(phase: phase, seen: []), startedAt: ServerInstant(milliseconds: startedAt),
                expiresAt: ServerInstant(milliseconds: startedAt + 120_000), secrets: try FlowSecrets.generate()))
    }
}

/// A source the tests never start the watch on: every read is fed directly.
private struct UnreadFlows: VerificationFlowSource {
    /// Nothing to read.
    func flows() async -> [FlowSummary]? {
        nil
    }
}

/// The verification commands a sheet recorded, in order, as the inbox would hold them.
private final class RecordedVerificationCommands: CommandSubmitter {
    /// The commands, in order.
    private let commands = Mutex<[Command]>([])

    /// Nothing recorded.
    init() {}

    /// Records the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        commands.withLock { $0.append(command) }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }

    /// The commands' payloads, in order; a command of another kind fails the test.
    func recorded() throws -> [VerificationCommand] {
        try commands.withLock { $0 }.map { command in
            guard command.kind == VerificationCommand.kind else {
                throw RecordedVerificationError.otherKind(command.kind.rawValue)
            }
            return try VerificationCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
        }
    }
}

/// Why the recorded commands are not what a sheet records.
private enum RecordedVerificationError: Error {
    /// A command of this other kind was recorded.
    case otherKind(String)
}

/// A flow summary in another phase.
extension FlowSummary {
    /// The same flow ended with `result`.
    fileprivate func ended(_ result: VerificationResult) throws -> FlowSummary {
        FlowSummary(
            StoredFlow(
                identity: FlowIdentity(id: id, transport: transport, role: role, peerUser: peerUser, peerDevice: peerDevice, pinned: nil),
                state: VerificationFlowState(phase: .done(result), seen: []), startedAt: startedAt, expiresAt: expiresAt,
                secrets: try FlowSecrets.generate()))
    }
}
