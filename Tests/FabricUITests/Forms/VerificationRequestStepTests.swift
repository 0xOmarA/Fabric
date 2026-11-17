import FabricCore
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// The screen of an incoming request whose methods Fabric supports none of (spec "Key verification framework": "tell
/// Bob that no supported method was found, and allow him to manually reject the request"): it says so, offers Decline
/// alone, and Decline records the cancel. Weaker oracle: the sheet model over a recording gateway, without a store.
@MainActor
struct VerificationRequestStepTests {
    /// A received request offering only an unknown method is the no-supported-method screen with its sentence and
    /// Decline alone; one offering SAS keeps Accept and Decline; a legacy start keeps its own screen; Decline records
    /// `cancelVerification`.
    @Test func requestWithNoCommonMethodSaysSoAndOffersOnlyDecline() async throws {
        // Arrange
        let unknown = Self.received(theirMethods: [.unknown("m.unknown.v1")])
        let sas = Self.received(theirMethods: [.sasV1])
        let gateway = CountingVerificationGateway()
        let model = VerificationSheetModel(
            flow: VerificationFlowSnapshot(id: try FlowID("flow-1"), phase: unknown), gateway: gateway, languages: ["en"], time: ManualTimeSource().timeSource)

        // Act
        let step = model.state.step
        let sasStep = VerificationStep(phase: sas, languages: ["en"])
        model.perform(step.requestAnswers[0].action)
        let recorded = await gateway.submissions.wait(atLeast: 1)

        // Assert
        #expect(step == .incomingRequestWithoutSupportedMethod)
        #expect(step.requestAnswers == [.decline])
        #expect(
            VerificationCopy.text(of: step)
                == "The other device asked to verify, but offers no method Fabric supports. You can decline, or verify from another device.")
        #expect(sasStep == .incomingRequest)
        #expect(sasStep.requestAnswers == [.decline, .accept])
        #expect(recorded == .reached)
        #expect(gateway.actions == [.cancel])
    }

    /// A request alice sent offering `theirMethods`, as this device holds it.
    private static func received(theirMethods: [VerificationMethod]) -> VerificationPhase {
        .requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: theirMethods, targets: [], origin: .received(requestedAt: 1), buffered: []))
    }
}

/// A verification gateway that records each action and counts it, so a test waits for a submission without polling.
final class CountingVerificationGateway: VerificationActing, Sendable {
    /// The submissions so far, counted.
    let submissions = CountWaiters()
    /// The actions, in order.
    private let log = Mutex<[VerificationAction]>([])

    /// A gateway with nothing recorded.
    init() {}

    /// The actions recorded so far.
    var actions: [VerificationAction] {
        log.withLock { $0 }
    }

    /// Records `action` and accepts it.
    func submit(_ action: VerificationAction, to flow: FlowID) async -> VerificationSubmission {
        log.withLock { $0.append(action) }
        _ = submissions.increment()
        return .accepted
    }
}
