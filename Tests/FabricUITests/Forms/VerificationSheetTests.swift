import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import Synchronization
import FabricTestTime
import Testing

@testable import FabricUI

/// A verification gateway that answers as scripted and records what it was asked.
final class ScriptedVerificationGateway: VerificationActing, Sendable {
    /// What every submission answers; it may wait at a gate.
    private let answer: @Sendable () async -> VerificationSubmission
    /// The submissions so far.
    private let log = Mutex<[VerificationAction]>([])

    /// A gateway answering with `answer`.
    init(_ answer: @escaping @Sendable () async -> VerificationSubmission) {
        self.answer = answer
    }

    /// The actions submitted so far.
    var actions: [VerificationAction] {
        log.withLock { $0 }
    }

    /// Records the action and answers.
    func submit(_ action: VerificationAction, to flow: FlowID) async -> VerificationSubmission {
        log.withLock { $0.append(action) }
        return await answer()
    }
}

/// Holds every submission that waits on it until the test opens it.
private actor SubmissionGate {
    /// Whether it was opened.
    private var opened = false
    /// The submissions waiting.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Returns once the gate is open.
    func wait() async {
        guard !opened else {
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Opens the gate: every waiting submission goes on.
    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// The screen of every verification phase, and the sheet's actions and waits.
@MainActor
struct VerificationSheetTests {
    /// The flow of the scenarios.
    private static let flowID = try! FlowID("flow-1")

    /// The key bytes of the scenarios: a valid X25519 point (the base point).
    private static let point = try! Curve25519PublicKey(validating: [9] + Array(repeating: 0, count: 31))

    /// A requested phase started by `origin`, offering SAS.
    private static func requested(_ origin: RequestOrigin) -> VerificationPhase {
        .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: origin, buffered: []))
    }

    /// A phase showing the SAS of `codes`.
    private static func comparing(_ codes: SasCodes) -> VerificationPhase {
        let agreement = SasAgreement(
            side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji, .decimal], canonicalStart: [])
        return .sasComparing(SasDisplay(agreement: agreement, theirKey: point, codes: codes, earlyMac: nil))
    }

    /// The emoji of the six bytes 0 to 5 and the numbers of five bytes.
    private static let codes = SasCodes(
        emoji: SasEmojiCode(bytes: [0, 1, 2, 3, 4, 5]), decimals: SasDecimalCode(bytes: [1, 2, 3, 4, 5]))

    /// A sheet over `gateway` showing `phase`.
    private static func sheet(
        _ phase: VerificationPhase, gateway: ScriptedVerificationGateway, time: ManualTimeSource = ManualTimeSource()
    ) -> VerificationSheetModel {
        VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: flowID, phase: phase), gateway: gateway, languages: ["en"], time: time.timeSource)
    }

    /// The camera's failure is said while the person chooses how to verify, and left behind once they compare emoji or
    /// the check ends (N28L-25: the finished sheet still showed it under Verified.).
    @Test func theCameraProblemLeavesWithTheStepItBelongsTo() throws {
        // Arrange
        let ready = VerificationPhase.ready(
            ReadyInfo(ourMethods: [.sasV1, .qrCodeScanV1], theirMethods: [.sasV1, .qrCodeShowV1], shownCode: nil))
        let model = Self.sheet(ready, gateway: ScriptedVerificationGateway { .accepted })
        let verified = VerificationPhase.done(.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil)))

        // Act
        model.cameraFailed(.notAllowed)
        let whileChoosing = model.showsCameraProblem
        model.update(VerificationFlowSnapshot(id: Self.flowID, phase: Self.comparing(Self.codes)))
        let whileComparing = model.showsCameraProblem
        model.update(VerificationFlowSnapshot(id: Self.flowID, phase: verified))
        let whenVerified = model.showsCameraProblem

        // Assert
        #expect(whileChoosing)
        #expect(!whileComparing)
        #expect(!whenVerified)
    }

    /// Every phase of a flow has its screen, with the choices the readiness allows; a scan held for the other device's
    /// keys shows the work going on, and the other device's scan held for them is not yet put to the user.
    @Test func everyPhaseHasItsScreen() throws {
        // Arrange
        let ready = VerificationPhase.ready(
            ReadyInfo(ourMethods: [.sasV1, .qrCodeScanV1], theirMethods: [.sasV1, .qrCodeShowV1], shownCode: nil))
        let shown = try VerificationQRCode(
            mode: .selfVerifyingTrustedMaster, flowId: "flow-1", firstKey: QRCodeKey(validating: Array(repeating: 1, count: 32)),
            secondKey: QRCodeKey(validating: Array(repeating: 2, count: 32)), sharedSecret: QRSharedSecret(validating: Array(repeating: 3, count: 16)))
        let showing = VerificationPhase.ready(ReadyInfo(ourMethods: [.qrCodeShowV1], theirMethods: [.qrCodeScanV1], shownCode: shown))
        let phases: [VerificationPhase] = [
            Self.requested(.sentByUs), Self.requested(.received(requestedAt: 0)), ready, showing, Self.comparing(Self.codes),
            .qrExchanging(QRExchange(shownCode: shown)),
            .done(.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil))), .done(.timedOut),
            .qrHeld(.scan(shown)), .qrHeld(.reciprocate(QRExchange(shownCode: shown))),
        ]

        // Act
        let steps = phases.map { VerificationStep(phase: $0, languages: ["en"]) }

        // Assert
        #expect(steps[0] == .waitingForPeer)
        #expect(steps[1] == .incomingRequest)
        #expect(steps[2] == .choosingMethod(VerificationChoices(canCompare: true, shownCode: nil, canScan: true)))
        #expect(steps[3] == .choosingMethod(VerificationChoices(canCompare: false, shownCode: shown.encoded, canScan: false)))
        #expect(steps[5] == .peerScanned)
        #expect(steps[6] == .finished(.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil))))
        #expect(steps[7] == .finished(.timedOut))
        #expect(steps[8] == .finishing)
        #expect(steps[9] == .negotiating)
    }

    /// The comparison shows the seven emoji of the spec's table with their names, and the numbers when no emoji exist.
    @Test func comparisonShowsTheSpecsEmojiWithTheirNamesOrTheNumbers() {
        // Arrange
        let numbersOnly = Self.comparing(SasCodes(emoji: nil, decimals: SasDecimalCode(bytes: [1, 2, 3, 4, 5])))

        // Act
        let withEmoji = VerificationStep(phase: Self.comparing(Self.codes), languages: ["en"])
        let german = VerificationStep(phase: Self.comparing(Self.codes), languages: ["de"])
        let numbers = VerificationStep(phase: numbersOnly, languages: ["en"])

        // Assert
        let expected = SasEmojiCode(bytes: [0, 1, 2, 3, 4, 5]).emoji
        #expect(expected.count == 7)
        guard case .comparing(let comparison) = withEmoji, case .comparing(let translated) = german, case .comparing(let plain) = numbers else {
            Issue.record("the SAS phase must show the comparison")
            return
        }
        #expect(comparison.symbols.map(\.emoji) == expected.map(\.emoji))
        #expect(comparison.symbols.map(\.name) == expected.map(\.name))
        #expect(translated.symbols.map(\.name) == expected.map { $0.name(preferring: ["de"]) })
        #expect(translated.symbols.map(\.name) != comparison.symbols.map(\.name))
        #expect(plain.symbols.isEmpty)
        #expect(plain.numbers.count == 3)
    }

    /// An action is recorded, its buttons wait, and the flow moving ends the wait.
    @Test func recordedActionWaitsUntilTheFlowMoves() async {
        // Arrange
        let time = ManualTimeSource()
        let gateway = ScriptedVerificationGateway { .accepted }
        let model = Self.sheet(Self.requested(.received(requestedAt: 0)), gateway: gateway, time: time)

        // Act
        model.perform(.accept)
        await model.settled()
        await time.settle()
        let waiting = model.state
        let waitsWhilePending = time.sleeperCount
        model.update(VerificationFlowSnapshot(id: Self.flowID, phase: .done(.timedOut)))
        await time.settle()

        // Assert
        #expect(waiting.pending == .accept)
        #expect(waiting.step == .incomingRequest)
        #expect(waitsWhilePending == 1)
        #expect(model.state == VerificationSheetState(step: .finished(.timedOut), pending: nil, notice: nil, camera: .closed))
        #expect(gateway.actions == [.accept])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// An action the inbox could not record ends its wait at once with the typed reason.
    @Test func unrecordedActionEndsItsWaitWithTheReason() async {
        // Arrange
        let gateway = ScriptedVerificationGateway { .failed(.storage(.full)) }
        let model = Self.sheet(Self.comparing(Self.codes), gateway: gateway)

        // Act
        model.perform(.confirmSas)
        await model.settled()
        let state = model.state

        // Assert
        #expect(state.notice == .submissionFailed(.storage(.full)))
        #expect(state.pending == nil)
    }

    /// A recorded action the flow never reacts to ends as no response after the wait, never as a spinner.
    @Test func actionTheFlowNeverReactsToEndsAsNoResponse() async {
        // Arrange
        let time = ManualTimeSource()
        let model = Self.sheet(Self.requested(.received(requestedAt: 0)), gateway: ScriptedVerificationGateway { .accepted }, time: time)
        model.perform(.accept)
        await model.settled()
        await time.settle()

        // Act
        await time.advance(by: VerificationSheetModel.responseWait - .seconds(1))
        let beforeWait = model.state
        await time.advance(by: .seconds(1))
        let state = model.state

        // Assert
        #expect(beforeWait.pending == .accept)
        #expect(beforeWait.notice == nil)
        #expect(state.notice == .noResponse)
        #expect(state.pending == nil)
        #expect(time.sleeperCount == 0)
    }

    /// A second action while one waits is not taken, and the sheet says why its buttons are off; once the flow moves
    /// the line goes.
    @Test func secondActionWhileOneWaitsIsNotTakenAndTheSheetSaysWhy() async {
        // Arrange
        let gateway = ScriptedVerificationGateway { .accepted }
        let model = Self.sheet(Self.comparing(Self.codes), gateway: gateway)
        let idle = model.waitingLine
        model.perform(.confirmSas)
        await model.settled()

        // Act
        model.perform(.rejectSas)
        let waiting = model.waitingLine
        model.update(VerificationFlowSnapshot(id: Self.flowID, phase: .done(.timedOut)))

        // Assert
        #expect(idle == nil)
        #expect(waiting == VerificationCopy.waiting)
        #expect(gateway.actions == [.confirmSas])
        #expect(model.waitingLine == nil)
    }

    /// A press whose recording never ends (the inbox's write never answers): its wait still ends as no response after
    /// `responseWait` from the press, the buttons come back, and the next press is taken. Without the bound from the
    /// press, Confirm would leave a sheet whose buttons never come back.
    @Test func aPressWhoseRecordingNeverEndsStillEndsItsWait() async {
        // Arrange
        let time = ManualTimeSource()
        let gate = SubmissionGate()
        let gateway = ScriptedVerificationGateway {
            await gate.wait()
            return .accepted
        }
        let model = Self.sheet(Self.comparing(Self.codes), gateway: gateway, time: time)
        model.perform(.confirmSas)
        await time.settle()

        // Act
        await time.advance(by: VerificationSheetModel.responseWait)
        let afterWait = model.state
        model.perform(.confirmSas)
        let again = model.state.pending
        await gate.open()
        await model.settled()

        // Assert
        #expect(afterWait.notice == .noResponse)
        #expect(afterWait.pending == nil)
        #expect(again == .confirmSas)
        #expect(gateway.actions == [.confirmSas, .confirmSas])
    }
}
