import FabricCore
import FabricStore
@testable import FabricSync
import FabricWork

/// Runs one send's steps in the order the intent engine runs them, each local step in its own commit and each remote step
/// against the harness's server with its recording in a commit, and stops before a named step: the test then changes the
/// world (the room turns encrypted, the store stops answering) at exactly that point and runs the step itself. The order
/// is the kind's own (`StepResult.next`), never one a test writes, so a send that reaches the step does so the way the app
/// would.
///
/// ```swift
/// let stepper = try await SendStepper.start(send.transaction, in: harness)
/// let frozen = try await stepper.run(until: .transmit)
/// ```
struct SendStepper {
    /// The harness.
    let harness: SendHarness
    /// The kind, over the harness's context.
    let kind: SendRoomEventKind
    /// The send's intent.
    let intent: IntentID

    /// The most steps a send takes before the one a test stops at: every step once, an expired media ID and a re-plan.
    static let stepBound = 40

    /// The stepper of the send whose row is `transaction`.
    static func start(_ transaction: TransactionId, in harness: SendHarness) async throws -> SendStepper {
        guard case .found(let record) = try await harness.outgoing(transaction) else {
            throw SendStepperError.noRow(transaction.rawValue)
        }
        return SendStepper(harness: harness, kind: SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds)), intent: record.intent)
    }

    /// The payload committed for the send now.
    func payload() async throws -> SendRoomEventPayload {
        let intent = intent
        let lookup = try await harness.read { snapshot throws(StoreFailure) in
            try IntentRecords.payload(of: intent, as: SendRoomEventKind.self, in: snapshot)
        }
        guard case .found(let payload) = lookup else {
            throw SendStepperError.noPayload
        }
        return payload
    }

    /// Runs the steps from `step` with `payload` until the next step is `stop`, and returns the payload that step would
    /// run with; throws when the send ends, parks or waits on the way, naming the step and its result.
    func run(from step: SendRoomEventStep = .prepare, _ start: SendRoomEventPayload? = nil, until stop: SendRoomEventStep) async throws
        -> SendRoomEventPayload
    {
        var step = step
        var payload: SendRoomEventPayload
        if let start {
            payload = start
        } else {
            payload = try await self.payload()
        }
        for _ in 0..<Self.stepBound {
            if step == stop {
                return payload
            }
            let result = try await self.step(step, payload)
            guard case .next(let next, let carried) = result else {
                throw SendStepperError.stopped(at: step.rawValue, result: "\(result)")
            }
            step = next
            payload = carried
        }
        throw SendStepperError.stopped(at: step.rawValue, result: "more than \(Self.stepBound) steps")
    }

    /// Runs one step as the engine would: a local one in a commit, a remote one against the server and its recording in a
    /// commit.
    func step(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload) async throws -> StepResult<SendRoomEventStep, SendRoomEventPayload> {
        let kind = kind
        switch kind.placement(of: step) {
        case .local:
            return try await harness.write { txn throws(StoreFailure) in try kind.runLocal(step, payload, in: &txn) }
        case .remote:
            let response = try await kind.runRemote(step, payload, trace: TraceID.random())
            return try await harness.write { txn throws(StoreFailure) in try kind.record(step, response, payload, in: &txn) }
        }
    }
}

/// Why a stepper stopped before its step.
enum SendStepperError: Error {
    /// No outgoing row has the transaction.
    case noRow(String)
    /// The intent has no payload.
    case noPayload
    /// The send did not go on to a next step.
    case stopped(at: String, result: String)
}
