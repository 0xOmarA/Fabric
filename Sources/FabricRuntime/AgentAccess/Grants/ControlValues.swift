package import FabricCore
package import FabricStore

/// One control request's identity: 16 random bytes the app draws (agent access 11).
package struct ControlRequestID: Sendable, Hashable {
    /// Exactly 16 bytes.
    package let bytes: [UInt8]

    /// Wraps 16 bytes; any other count is refused.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// A fresh random identity.
    package static func random() -> ControlRequestID {
        ControlRequestID(checked: RuntimeRandom.sixteenBytes())
    }

    /// Wraps bytes known to be 16.
    private init(checked bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// What a control row asks of the agent (agent access 4.7, 11). A clear or a forget names the `agent.sqlite` file it
/// was made against (`agent_file.file_id`, new at every recreate) instead of a time: no local instant is persisted
/// (Law 14), and a request saved earlier and written back after the file was recreated names a file that no longer
/// exists, so it erases nothing (11's "applied once, also with `agent.sqlite` recreated").
package enum ControlAction: Sendable, Hashable {
    /// The user's answer to a Fabric-side step.
    case stepAnswer(StepID, StepAnswer)
    /// Clear History…: delete the activity rows of the named file below `beforeSeq`.
    case clearActivity(file: AgentFileID, beforeSeq: Int64)
    /// Forget All Apps…: delete every request, step, operation, quota and activity row of the named file.
    case forgetAll(file: AgentFileID)
    /// Remove… on one app: delete the request rows of `client` in the named file, so the app leaves Settings › Agents
    /// until it asks again.
    case forgetClient(file: AgentFileID, client: ClientKey)

    /// The stored kind code.
    var code: Int64 {
        switch self {
        case .stepAnswer: 1
        case .clearActivity: 2
        case .forgetAll: 3
        case .forgetClient: 4
        }
    }
}

/// One `access_control` row with its MACs, as read (agent access 4.3, 11).
package struct ControlRequest: Sendable, Hashable {
    /// The request.
    package let id: ControlRequestID
    /// What it asks.
    package let action: ControlAction
    /// The module generation it names.
    package let generation: Int64
    /// One MAC per account it covers.
    package let macs: [AccountKey: AccessMAC]

    /// A request.
    package init(id: ControlRequestID, action: ControlAction, generation: Int64, macs: [AccountKey: AccessMAC]) {
        self.id = id
        self.action = action
        self.generation = generation
        self.macs = macs
    }

    /// The message each account's control key authenticates for a clear or forget (11): (kind, request id, file,
    /// bound, module generation). A step answer's MAC covers its terms, which the row does not hold
    /// (`StepAnswerTerms.message(answering:)`, checked by `verifiesAnswer(to:under:)`); its message here names no terms,
    /// no writer MACs it, and `verifies(for:)` refuses a step answer whatever it carries.
    package var message: [UInt8] {
        switch action {
        case .stepAnswer(let step, let answer):
            Array("fabric.agentAccess.stepAnswer.unbound|\(step.hex)|\(answer.name)".utf8)
        case .clearActivity(let file, let before):
            Array("fabric.agentAccess.control|clear_activity_before|\(Hexadecimal.encode(id.bytes))|\(Hexadecimal.encode(file.bytes))|\(before)|\(generation)".utf8)
        case .forgetAll(let file):
            Array("fabric.agentAccess.control|forget_all|\(Hexadecimal.encode(id.bytes))|\(Hexadecimal.encode(file.bytes))|\(generation)".utf8)
        case .forgetClient(let file, let client):
            Array(
                "fabric.agentAccess.control|forget_client|\(Hexadecimal.encode(id.bytes))|\(Hexadecimal.encode(file.bytes))|\(client.hex)|\(generation)".utf8)
        }
    }

    /// Whether the MAC of every account in `covered` is present and verifies (11: the agent acts on a request only
    /// when the MAC of every account it covers verifies). An account whose key cannot be read fails.
    package func verifies(for covered: [AccessKeyring]) -> Bool {
        if case .stepAnswer = action {
            return false
        }
        let message = message
        for keys in covered {
            guard let mac = macs[keys.account], (try? keys.verifies(mac, .control, over: message)) == true else {
                return false
            }
        }
        return true
    }

    /// Whether this is an answer to the step `terms` describe whose MAC verifies under `keys` (4.7): the answer covers
    /// the step row the person was shown, so an answer recorded for another row of the same step id never verifies.
    package func verifiesAnswer(to terms: StepAnswerTerms, under keys: AccessKeyring) -> Bool {
        guard case .stepAnswer(let step, let answer) = action, step == terms.step, keys.account == terms.account, let mac = macs[keys.account] else {
            return false
        }
        return (try? keys.verifies(mac, .control, over: terms.message(answering: answer))) == true
    }
}

extension StepAnswer {
    /// The answer's name in a MAC's message.
    var name: String {
        switch self {
        case .allowed: "allowed"
        case .refused: "refused"
        }
    }

    /// The stored code.
    var code: Int64 {
        switch self {
        case .allowed: 1
        case .refused: 2
        }
    }

    /// The answer of a stored code.
    init?(code: Int64) {
        switch code {
        case 1: self = .allowed
        case 2: self = .refused
        default: return nil
        }
    }
}
