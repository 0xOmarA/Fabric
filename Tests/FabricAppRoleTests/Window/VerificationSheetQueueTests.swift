import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestTime
import FabricUI
import Synchronization
import Testing

/// Which verification sheet the window shows (ES 1.8.11, EI 1.24, R033): an incoming request the user has not touched
/// closes quietly when it ends elsewhere (answered on another own device, cancelled by the requester, past its prompt
/// deadline) and never comes back; a sheet the user acted on keeps its result; of two open requests the newest is
/// offered. The flows are the reads EI's reader returns, fed to `AccountVerifications` as its watch feeds them. Weaker
/// oracle: no store and no window; the reads are built from stored flows.
@MainActor
struct VerificationSheetQueueTests {
    /// A request answered on another own device (the requester's `m.accepted` to-device, or that device's ready in the
    /// room, both ending the flow `cancelled(by: .peer, code: .accepted)`) closes its untouched sheet: the window is told
    /// to take it away, nothing is shown, and a later read does not bring it back.
    @Test func requestAnsweredOnAnotherDeviceClosesTheSheet() throws {
        // Arrange
        let transports: [FlowTransport] = [.toDevice, .inRoom(try RoomId("!dm:example.org"))]
        let rigs = try transports.map { try QueueRig(request: Self.request("flow-\($0 == .toDevice ? "td" : "room")", transport: $0, startedAt: 1_000)) }

        // Act
        for rig in rigs {
            rig.verifications.take([rig.request])
            rig.verifications.take([try rig.request.ended(.cancelled(by: .peer, code: .accepted))])
            rig.verifications.take([try rig.request.ended(.cancelled(by: .peer, code: .accepted))])
        }

        // Assert
        for rig in rigs {
            #expect(rig.presented.count == 1)
            #expect(rig.dismissed.count == 1)
            #expect(rig.dismissed.first === rig.presented.first)
            #expect(rig.verifications.shown == nil)
        }
    }

    /// The requester cancels before the user touched the sheet, or the prompt deadline passes: the sheet closes
    /// quietly.
    @Test func requesterCancelBeforeInteractionClosesTheSheet() throws {
        // Arrange
        let cancelled = try QueueRig(request: Self.request("cancelled", transport: .toDevice, startedAt: 1_000))
        let expired = try QueueRig(request: Self.request("expired", transport: .toDevice, startedAt: 1_000))
        cancelled.verifications.take([cancelled.request])
        expired.verifications.take([expired.request])

        // Act
        cancelled.verifications.take([try cancelled.request.ended(.cancelled(by: .peer, code: .user))])
        expired.verifications.take([try expired.request.ended(.timedOut)])

        // Assert
        #expect(cancelled.dismissed.count == 1)
        #expect(cancelled.verifications.shown == nil)
        #expect(expired.dismissed.count == 1)
        #expect(expired.verifications.shown == nil)
    }

    /// The user accepted, then the other side cancelled: the sheet stays and shows the result.
    @Test func interactedFlowCancelledByPeerKeepsItsResult() throws {
        // Arrange
        let rig = try QueueRig(request: Self.request("touched", transport: .toDevice, startedAt: 1_000))
        rig.verifications.take([rig.request])
        let sheet = try #require(rig.verifications.shown)
        sheet.perform(.accept)

        // Act
        rig.verifications.take([try rig.request.ended(.cancelled(by: .peer, code: .user))])

        // Assert
        #expect(rig.dismissed.isEmpty)
        #expect(rig.verifications.shown === sheet)
        #expect(sheet.state.step == .finished(.cancelled(by: .peer, code: .user)))
    }

    /// Of two open requests the one received last is offered, even when the older one's prompt deadline is later.
    @Test func newestOfTwoOpenRequestsIsOffered() throws {
        // Arrange
        let older = try Self.request("older", transport: .toDevice, startedAt: 1_000, expiresAt: 120_000)
        let newer = try Self.request("newer", transport: .toDevice, startedAt: 60_000, expiresAt: 100_000)
        let rig = try QueueRig(request: older)

        // Act
        rig.verifications.take([older, newer])

        // Assert
        #expect(rig.presented.map(\.flowID) == [newer.id])
    }

    /// A request bob's device sent this device, received at `startedAt` with its prompt deadline at `expiresAt`.
    private static func request(_ id: String, transport: FlowTransport, startedAt: Int64, expiresAt: Int64? = nil) throws -> FlowSummary {
        let phase = VerificationPhase.requested(
            RequestInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: startedAt), buffered: []))
        return FlowSummary(
            StoredFlow(
                identity: FlowIdentity(
                    id: try FlowID(id), transport: transport, role: .responder, peerUser: try UserId("@bob:example.org"), peerDevice: try DeviceId("BOBDEV"),
                    pinned: nil),
                state: VerificationFlowState(phase: phase, seen: []), startedAt: ServerInstant(milliseconds: startedAt),
                expiresAt: ServerInstant(milliseconds: expiresAt ?? startedAt + 120_000), secrets: try FlowSecrets.generate()))
    }
}

/// One account's verifications over scripted reads, with what they asked the window to show and take away.
@MainActor
private final class QueueRig {
    /// The request of the scenario.
    let request: FlowSummary
    /// The verifications under test.
    let verifications: AccountVerifications
    /// The sheets presented, in order.
    private(set) var presented: [VerificationSheetModel] = []
    /// The sheets taken away, in order.
    private(set) var dismissed: [VerificationSheetModel] = []

    /// Verifications whose window records what it is asked to do.
    init(request: FlowSummary) throws {
        self.request = request
        verifications = AccountVerifications(
            source: NoFlowSource(), feed: ChangeFeed(), commands: RecordedCommands(), time: ManualTimeSource().timeSource, languages: ["en"])
        verifications.present = { [unowned self] in presented.append($0) }
        verifications.dismiss = { [unowned self] in dismissed.append($0) }
    }
}

/// A source the tests never start the watch on: every read is fed directly.
private struct NoFlowSource: VerificationFlowSource {
    /// Nothing to read.
    func flows() async -> [FlowSummary]? {
        nil
    }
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
