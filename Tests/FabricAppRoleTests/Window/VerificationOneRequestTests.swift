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

/// One verification with the account's other devices at a time, always on screen (the owner's report of 13 November: the
/// first-run request was accepted on Element and Fabric never followed it, a chooser opened behind the waiting box, and
/// each press of Verify This Mac… sent a request that Element cancelled together with the one before). Asking while this
/// device's own request is open shows that request and sends nothing; a request left open by an earlier run is cancelled
/// at the other side; a sheet closed while its flow is open cancels it there; the other device's own request replaces this
/// device's unanswered one; and a sheet left from an earlier flow never holds back the flow just asked for. The reads are
/// fed to `AccountVerifications` as its watch feeds them and the commands are recorded as the inbox would hold them.
/// Weaker oracle: no store and no window; what the commands then do at the other device is the capability tests'.
@MainActor
struct VerificationOneRequestTests {
    /// This device's request to its own devices is open: asking again shows that request's sheet and records no command,
    /// so no second request reaches the other devices; its sheet can ask again once it ended (Try Again), one of another
    /// person's cannot.
    @Test func askingWhileThisDevicesRequestIsOpenShowsItAndSendsNothing() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let open = try Self.ownRequest("own-open", startedAt: 1_000)
        let other = try Self.incoming("bob-request", from: try UserId("@bob:example.org"), startedAt: 500)
        let second = try Self.ownRequest("own-second", startedAt: 2_000)
        rig.verifications.take([])
        rig.verifications.take([open, other])
        rig.source.set([open, other])
        rig.commands.onStart = { [source = rig.source] in source.set([open, other, second]) }
        let shownBefore = rig.verifications.shown?.flowID

        // Act
        let outcome = await rig.verifications.request(.ownDevices)

        // Assert
        #expect(shownBefore == open.id)
        #expect(outcome == .started(open.id))
        #expect(try rig.commands.recorded().isEmpty)
        #expect(rig.verifications.shown?.flowID == open.id)
        #expect(rig.verifications.shown?.restart != nil)
        #expect(rig.presented.count == 1)
    }

    /// The first read after the app started finds this device's own request still open from an earlier run, whose sheet is
    /// gone: it is cancelled at the other side (`m.user`) and never shown; another person's open request is shown.
    @Test func aRequestLeftOpenByAnEarlierRunIsCancelledAtTheFirstRead() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let leftover = try Self.ownRequest("left-open", startedAt: 1_000)
        let incoming = try Self.incoming("bob-request", from: try UserId("@bob:example.org"), startedAt: 2_000)

        // Act
        rig.verifications.take([leftover, incoming])
        await rig.verifications.settled()
        let commands = try rig.commands.recorded()

        // Assert
        #expect(commands == [.act(leftover.id, .cancel)])
        #expect(rig.presented.map(\.flowID) == [incoming.id])
    }

    /// The user closes the sheet of a flow that is still open: the flow is cancelled at the other side, so nothing waits
    /// there for a sheet nobody sees, and the sheet is not shown again.
    @Test func closingTheSheetOfAnOpenFlowCancelsIt() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let open = try Self.ownRequest("own-open", startedAt: 1_000)
        rig.verifications.take([])
        rig.verifications.take([open])
        let sheet = try #require(rig.verifications.shown)

        // Act
        rig.verifications.closed(sheet)
        rig.verifications.take([open])
        await rig.verifications.settled()
        let commands = try rig.commands.recorded()

        // Assert
        #expect(commands == [.act(open.id, .cancel)])
        #expect(rig.verifications.shown == nil)
        #expect(rig.presented.count == 1)
    }

    /// This device's request waits unanswered when the other device asks this one itself (Element's "verify this new
    /// login"): that request is shown at once in place of the waiting one, which is withdrawn at the other side.
    @Test func theOtherDevicesRequestReplacesThisDevicesUnansweredOne() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let waiting = try Self.ownRequest("own-waiting", startedAt: 1_000)
        let fromPhone = try Self.incoming("phone-request", from: OneRequestRig.me, startedAt: 2_000)
        rig.verifications.take([])
        rig.verifications.take([waiting])

        // Act
        rig.verifications.take([waiting, fromPhone])
        await rig.verifications.settled()
        let commands = try rig.commands.recorded()

        // Assert
        #expect(rig.presented.map(\.flowID) == [waiting.id, fromPhone.id])
        #expect(rig.dismissed.map(\.flowID) == [waiting.id])
        #expect(rig.verifications.shown?.flowID == fromPhone.id)
        #expect(commands == [.act(waiting.id, .cancel)])
    }

    /// A sheet from an earlier flow is still up (another person's request the user never answered) when the user asks to
    /// verify this Mac: the new request's sheet takes its place at once, the older flow is cancelled at its other side,
    /// and the new request is the only start recorded. Before, the new flow waited behind the old sheet and the press
    /// seemed to do nothing ("the UI updates for one frame and then it's just gone").
    @Test func aSheetLeftFromAnEarlierFlowNeverHoldsBackTheRequestJustAskedFor() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let stale = try Self.incoming("bob-request", from: try UserId("@bob:example.org"), startedAt: 1_000)
        rig.verifications.take([])
        rig.verifications.take([stale])
        rig.source.set([stale])
        let fresh = try Self.ownRequest("own-fresh", startedAt: 5_000)
        rig.commands.onStart = { [source = rig.source] in source.set([stale, fresh]) }

        // Act
        let outcome = await rig.verifications.request(.ownDevices)
        await rig.verifications.settled()
        let commands = try rig.commands.recorded()

        // Assert
        #expect(outcome == .started(fresh.id))
        #expect(rig.verifications.shown?.flowID == fresh.id)
        #expect(rig.presented.map(\.flowID) == [stale.id, fresh.id])
        #expect(rig.dismissed.map(\.flowID) == [stale.id])
        #expect(commands.filter { if case .start = $0 { true } else { false } } == [.start(.ownDevices)])
        #expect(commands.contains(.act(stale.id, .cancel)))
    }

    /// The user skipped Verify This Mac while its request was being sent: once the request exists, it is withdrawn at
    /// the other devices and its sheet, shown meanwhile, is taken away and never comes back.
    @Test func aRequestSkippedWhileItWasSentIsWithdrawn() async throws {
        // Arrange
        let rig = try OneRequestRig()
        let asked = try Self.ownRequest("own-skipped", startedAt: 1_000)
        rig.verifications.take([])
        rig.verifications.take([asked])

        // Act
        rig.verifications.withdraw(asked.id)
        rig.verifications.take([asked])
        await rig.verifications.settled()
        let commands = try rig.commands.recorded()

        // Assert
        #expect(commands == [.act(asked.id, .cancel)])
        #expect(rig.dismissed.map(\.flowID) == [asked.id])
        #expect(rig.verifications.shown == nil)
        #expect(rig.presented.count == 1)
    }

    /// This device's request to its own devices, sent at `startedAt` and still unanswered.
    static func ownRequest(_ id: String, startedAt: Int64) throws -> FlowSummary {
        let phase = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: [], targets: [try DeviceId("PHONE")], origin: .sentByUs, buffered: []))
        return try summary(id, role: .initiator, peer: OneRequestRig.me, device: nil, phase: phase, startedAt: startedAt)
    }

    /// A request `user`'s device sent this device at `startedAt`.
    static func incoming(_ id: String, from user: UserId, startedAt: Int64) throws -> FlowSummary {
        let phase = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: startedAt),
                buffered: []))
        return try summary(id, role: .responder, peer: user, device: try DeviceId("OTHERDEV"), phase: phase, startedAt: startedAt)
    }

    /// A to-device flow from its parts, open for two minutes.
    private static func summary(
        _ id: String, role: FlowRole, peer: UserId, device: DeviceId?, phase: VerificationPhase, startedAt: Int64
    ) throws -> FlowSummary {
        FlowSummary(
            StoredFlow(
                identity: FlowIdentity(id: try FlowID(id), transport: .toDevice, role: role, peerUser: peer, peerDevice: device, pinned: nil),
                state: VerificationFlowState(phase: phase, seen: []), startedAt: ServerInstant(milliseconds: startedAt),
                expiresAt: ServerInstant(milliseconds: startedAt + 120_000), secrets: try FlowSecrets.generate()))
    }
}

/// One account's verifications over scripted reads, with what they asked the window to show and take away and the
/// commands they recorded.
@MainActor
private final class OneRequestRig {
    /// The account's own user.
    static let me = try! UserId("@me:example.org")
    /// What the verifications read when they read the store themselves (`request`).
    let source = ScriptedFlows()
    /// The commands recorded.
    let commands = AwaitedVerificationCommands()
    /// The verifications under test.
    let verifications: AccountVerifications
    /// The sheets presented, in order.
    private(set) var presented: [VerificationSheetModel] = []
    /// The sheets taken away, in order.
    private(set) var dismissed: [VerificationSheetModel] = []

    /// Verifications of `me`'s account whose window records what it is asked to do.
    init() throws {
        verifications = AccountVerifications(
            source: source, feed: ChangeFeed(), commands: commands, time: ManualTimeSource().timeSource, languages: ["en"], ownUser: Self.me)
        verifications.present = { [unowned self] in presented.append($0) }
        verifications.dismiss = { [unowned self] in dismissed.append($0) }
    }
}

/// Flows the test sets, read as the store's.
nonisolated private final class ScriptedFlows: VerificationFlowSource, Sendable {
    /// The flows a read returns.
    private let flows = Mutex<[FlowSummary]>([])

    /// Sets what a read returns.
    func set(_ new: [FlowSummary]) {
        flows.withLock { $0 = new }
    }

    /// The flows set.
    func flows() async -> [FlowSummary]? {
        flows.withLock { $0 }
    }
}

/// The verification commands recorded, in order, as the inbox would hold them.
nonisolated private final class AwaitedVerificationCommands: CommandSubmitter, Sendable {
    /// The commands, in order.
    private let commands = Mutex<[Command]>([])
    /// Runs when a start is recorded (the store then holds its flow).
    private let startHook = Mutex<@Sendable () -> Void>({})

    /// Sets what runs when a start is recorded.
    var onStart: @Sendable () -> Void {
        get { startHook.withLock { $0 } }
        set { startHook.withLock { $0 = newValue } }
    }

    /// Nothing recorded.
    init() {}

    /// Records the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        commands.withLock { $0.append(command) }
        if let payload = try? Self.decode(command), case .start = payload {
            startHook.withLock { $0 }()
        }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }

    /// The commands' payloads so far.
    func recorded() throws -> [VerificationCommand] {
        try commands.withLock { $0 }.map(Self.decode)
    }

    /// A command's verification payload.
    private static func decode(_ command: Command) throws -> VerificationCommand {
        try VerificationCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
    }
}
