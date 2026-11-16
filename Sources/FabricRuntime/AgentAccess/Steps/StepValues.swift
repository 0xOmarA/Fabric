package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// A Fabric-side step's identity (agent access 4.7): 16 bytes, random or derived from the call's `client_request_id`,
/// from which the step's command identity is derived, so a restart between the answer and the submission still submits
/// exactly once.
package struct StepID: Sendable, Hashable {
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
    package static func random() -> StepID {
        StepID(checked: RuntimeRandom.sixteenBytes())
    }

    /// Wraps bytes known to be 16.
    private init(checked bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Lower-case hex, the step's form in associated data and URLs.
    package var hex: String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
}

/// Where a step is (agent access 4.3, 4.6, 4.7), stored as its code in `access_step.state`.
package enum StepState: Int64, Sendable, Hashable, CaseIterable {
    /// Waiting for the user's answer.
    case pending = 1
    /// The user allowed it; the command is not submitted yet.
    case allowed = 2
    /// The user chose Don't Allow.
    case refused = 3
    /// Withdrawn: the client's access changed, the cancel route withdrew it, or a check before submission failed.
    case withdrawn = 4
    /// Its command was submitted (by the agent, or by the app for a `needsConsent` kind).
    case done = 5
    /// Its 24 hours passed with no answer acted on.
    case expired = 6

    /// Whether the step is still open: an answer may still move it.
    package var isOpen: Bool {
        switch self {
        case .pending, .allowed: true
        case .refused, .withdrawn, .done, .expired: false
        }
    }
}

/// The user's answer to a step (agent access 4.7), recorded by the app in `access_control` under the account's control
/// key and read by the agent through `StepAnswerReading`.
package enum StepAnswer: Sendable, Hashable {
    /// Allow.
    case allowed
    /// Don't Allow.
    case refused
}

/// Who submits an allowed step's command (agent access 4.7): the agent, or, for a kind whose engine command needs a
/// `DestructiveConsent`, the app's `StepConsentSubmitter`.
package enum StepSubmitter: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// The agent submits it when it reads `allowed`.
    case agent
    /// The app submits it from the step sheet's Allow; the agent only marks the step done.
    case app

    /// The submitter of a kind registered with `consent`.
    package init(_ consent: ConsentRule) {
        switch consent {
        case .agentSubmits: self = .agent
        case .needsConsent: self = .app
        }
    }

    /// Decodes the name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = StepSubmitter(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.submitter")))
        }
        self = value
    }

    /// The name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// What a step's sealed body holds (agent access 4.3, 4.7): the step, what an Allow lets happen, and the SHA-256 of the
/// step's activation token. The app renders the preview from the sealed command, never from a separately stored
/// preview, and `StepConsentSubmitter` submits this very command.
package struct StepBody: Sendable, Hashable, JSONCodable {
    /// The step.
    package let step: FabricStep
    /// What an Allow lets happen.
    package let action: StepAction
    /// SHA-256 of the step's activation token (4.4, 4.8).
    package let activationTokenHash: [UInt8]

    /// A body.
    package init(step: FabricStep, action: StepAction, activationTokenHash: [UInt8]) {
        self.step = step
        self.action = action
        self.activationTokenHash = activationTokenHash
    }

    /// Decodes the body.
    package init(json: JSONView) throws(JSONDecodingError) {
        step = try json.decode(FabricStep.self, at: "step")
        action = try json.decode(StepAction.self, at: "action")
        activationTokenHash = try StepHex.bytes(of: try json.decode(String.self, at: "activation"), count: 32)
    }

    /// Encodes the body.
    package func jsonValue() -> JSONValue {
        ["step": step.jsonValue(), "action": action.jsonValue(), "activation": .string(StepHex.text(activationTokenHash))]
    }
}

/// What a step's Allow lets happen (agent access 4.7, 7.7).
package enum StepAction: Sendable, Hashable, JSONCodable {
    /// Submit a prepared command: a body's step.
    case submit(StepSubmission)
    /// Read one file from this Mac through the client's bridge: the framework's `file_from_this_mac` step, which
    /// submits nothing itself.
    case readFile(FileReadApproval)

    /// The class the allow check reads again.
    package var actionClass: ActionClass {
        switch self {
        case .submit(let submission): submission.actionClass
        case .readFile(let approval): approval.actionClass
        }
    }

    /// The conversation the allow check resolves again, when there is one.
    package var room: RoomId? {
        switch self {
        case .submit(let submission): submission.room
        case .readFile(let approval): approval.room
        }
    }

    /// Decodes `{submit}` or `{read_file}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let submission = try json.decodeIfPresent(StepSubmission.self, at: "submit") {
            self = .submit(submission)
        } else {
            self = .readFile(try json.decode(FileReadApproval.self, at: "read_file"))
        }
    }

    /// Encodes the action under its kind.
    package func jsonValue() -> JSONValue {
        switch self {
        case .submit(let submission): ["submit": submission.jsonValue()]
        case .readFile(let approval): ["read_file": approval.jsonValue()]
        }
    }
}

/// A body step's command and what the allow check needs of it (agent access 4.7).
package struct StepSubmission: Sendable, Hashable, JSONCodable {
    /// The command, with its step-derived identity and origin.
    package let command: StepCommand
    /// The class the payload resolved to when the step was stored (a sender-dependent class after its store read).
    package let actionClass: ActionClass
    /// Who submits the command once allowed.
    package let submitter: StepSubmitter
    /// The conversation the command acts in.
    package let room: RoomId?

    /// A submission.
    package init(command: StepCommand, actionClass: ActionClass, submitter: StepSubmitter, room: RoomId?) {
        self.command = command
        self.actionClass = actionClass
        self.submitter = submitter
        self.room = room
    }

    /// Decodes `{command, class, submitter, room?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(StepCommand.self, at: "command")
        actionClass = try json.decode(ActionClass.self, at: "class")
        submitter = try json.decode(StepSubmitter.self, at: "submitter")
        room = try json.decodeIfPresent(RoomId.self, at: "room")
    }

    /// Encodes the submission.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["command": command.jsonValue(), "class": actionClass.jsonValue(), "submitter": submitter.jsonValue()]
        if let room {
            object["room"] = room.jsonValue()
        }
        return .object(object)
    }
}

/// The file a `file_from_this_mac` step allows (agent access 7.7): its identity as the bridge's stat returned it, so a
/// file swapped after the Allow is refused as `changed`, and the class and conversation of the tool that takes it.
package struct FileReadApproval: Sendable, Hashable, JSONCodable {
    /// The tool's class, which takes files.
    package let actionClass: ActionClass
    /// The conversation the file goes to, when the tool has a room gate.
    package let room: RoomId?
    /// The file system's device number.
    package let device: Int64
    /// The inode, as decimal text (it is unsigned 64-bit).
    package let inode: String
    /// The size in bytes.
    package let size: Int64
    /// The modification time's whole seconds since 1970.
    package let modifiedSeconds: Int64
    /// The nanoseconds within that second.
    package let modifiedNanoseconds: Int64

    /// An approval.
    package init(
        actionClass: ActionClass, room: RoomId?, device: Int64, inode: String, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64
    ) {
        self.actionClass = actionClass
        self.room = room
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    /// Decodes the approval.
    package init(json: JSONView) throws(JSONDecodingError) {
        actionClass = try json.decode(ActionClass.self, at: "class")
        room = try json.decodeIfPresent(RoomId.self, at: "room")
        device = try json.decode(Int64.self, at: "device")
        inode = try json.decode(String.self, at: "inode")
        size = try json.decode(Int64.self, at: "size")
        modifiedSeconds = try json.decode(Int64.self, at: "modified_seconds")
        modifiedNanoseconds = try json.decode(Int64.self, at: "modified_nanoseconds")
    }

    /// Encodes the approval.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = [
            "class": actionClass.jsonValue(), "device": device.jsonValue(), "inode": .string(inode), "size": size.jsonValue(),
            "modified_seconds": modifiedSeconds.jsonValue(), "modified_nanoseconds": modifiedNanoseconds.jsonValue(),
        ]
        if let room {
            object["room"] = room.jsonValue()
        }
        return .object(object)
    }
}

/// A step's command as sealed (agent access 4.7): every part of the inbox `Command` but its trace, which each
/// submission draws fresh.
package struct StepCommand: Sendable, Hashable, JSONCodable {
    /// The step-derived identity.
    package let id: CommandID
    /// The kind.
    package let kind: CommandKindID
    /// The payload's version.
    package let payloadVersion: PayloadVersion
    /// The import lane.
    package let lane: Lane
    /// The `.agentAccess` origin: client, tool and argument digest.
    package let origin: AgentAccessOrigin
    /// The payload.
    package let payload: JSONValue

    /// A command from its parts.
    package init(id: CommandID, kind: CommandKindID, payloadVersion: PayloadVersion, lane: Lane, origin: AgentAccessOrigin, payload: JSONValue) {
        self.id = id
        self.kind = kind
        self.payloadVersion = payloadVersion
        self.lane = lane
        self.origin = origin
        self.payload = payload
    }

    /// The inbox command, with a fresh trace.
    package var command: Command {
        Command(id: id, kind: kind, payloadVersion: payloadVersion, lane: lane, origin: .agentAccess(origin), payload: payload, trace: TraceID.random())
    }

    /// Decodes `{id, kind, version, lane?, origin, payload}`; an absent lane is the independent lane.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            id = try CommandID(bytes: try StepHex.bytes(of: try json.decode(String.self, at: "id"), count: 16))
            payloadVersion = try PayloadVersion(try json.decode(Int64.self, at: "version"))
        } catch let error as JSONDecodingError {
            throw error
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.command")))
        }
        kind = CommandKindID(try json.decode(String.self, at: "kind"))
        lane = try json.decodeIfPresent(LaneKey.self, at: "lane").map(Lane.serial) ?? .independent
        guard case .agentAccess(let origin) = try json.decode(CommandOrigin.self, at: "origin") else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.origin")))
        }
        self.origin = origin
        payload = try json.member("payload").value()
    }

    /// Encodes the command.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = [
            "id": .string(StepHex.text(id.bytes)), "kind": .string(kind.rawValue), "version": payloadVersion.value.jsonValue(),
            "origin": CommandOrigin.agentAccess(origin).jsonValue(), "payload": payload,
        ]
        if case .serial(let key) = lane {
            object["lane"] = key.jsonValue()
        }
        return .object(object)
    }
}

/// What one answer to a Fabric-side step covers (agent access 4.7): the step, and the step row the person was shown:
/// the program that asked, the account, the tool, the digest of the call's arguments (the act's person or
/// conversation and its text, or a file's path and identity) and the instant the ask lapses. The answer's MAC is made
/// over all of them, so an Allow given to one row never answers another: a row stored again under the same step id
/// (`client_request_id` reused after the first row was trimmed, `agent.sqlite` recreated, or the row deleted) has
/// another lapse, and one with other arguments another digest, and either asks again.
///
/// ```swift
/// let terms = StepAnswerTerms(row: row)
/// try await writer.record(.allowed, to: terms)
/// ```
package struct StepAnswerTerms: Sendable, Hashable {
    /// The step.
    package let step: StepID
    /// The program that asked.
    package let client: ClientKey
    /// The account the step acts on.
    package let account: AccountKey
    /// The tool whose call made it.
    package let tool: CommandTag
    /// The digest of that call's decoded input.
    package let arguments: ArgumentDigest
    /// When the ask lapses, on the account's homeserver clock.
    package let expiresAt: ServerInstant

    /// Terms of their parts.
    package init(step: StepID, client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest, expiresAt: ServerInstant) {
        self.step = step
        self.client = client
        self.account = account
        self.tool = tool
        self.arguments = arguments
        self.expiresAt = expiresAt
    }

    /// The terms of a stored step row.
    package init(row: AccessStepRow) {
        self.init(step: row.id, client: row.client, account: row.account, tool: row.tool, arguments: row.arguments, expiresAt: row.expiresAt)
    }

    /// The terms as one line of text: what the window keeps beside the ask it drew, so the answer covers that ask and
    /// not whatever row holds the step id when the button is pressed. Every part is hex, an account key, a tool tag
    /// (`[a-z0-9_]`) or a decimal number, so `|` never occurs inside one.
    package var text: String {
        "\(step.hex)|\(client.hex)|\(account.rawValue)|\(tool.rawValue)|\(StepHex.text(arguments.bytes))|\(expiresAt.milliseconds)"
    }

    /// The terms `text` names, `nil` for any other text.
    package init?(text: String) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6, let stepBytes = try? StepHex.bytes(of: parts[0], count: 16), let step = try? StepID(bytes: stepBytes),
            let clientBytes = GrantHex.bytes(of: parts[1]), let client = try? ClientKey(bytes: clientBytes),
            let account = try? AccountKey(parts[2]), let tool = try? CommandTag(parts[3]),
            let digestBytes = try? StepHex.bytes(of: parts[4], count: 32), let arguments = try? ArgumentDigest(bytes: digestBytes),
            let expires = Int64(parts[5])
        else {
            return nil
        }
        self.init(step: step, client: client, account: account, tool: tool, arguments: arguments, expiresAt: ServerInstant(milliseconds: expires))
    }

    /// The message an answer's MAC covers: the answer and every term.
    package func message(answering answer: StepAnswer) -> [UInt8] {
        Array("fabric.agentAccess.stepAnswer.terms|\(answer.name)|\(text)".utf8)
    }
}

/// What became of the person's answer to an ask (agent access 4.7, `AccessGrantWriter.answer`).
package enum StepAnswerOutcome: Sendable, Hashable {
    /// The answer was recorded; the agent acts on it.
    case recorded
    /// The ask no longer waits for an answer, so nothing was recorded.
    case notWaiting(StepEnded)
    /// No ask by that id is stored, or the one stored is not the one that was shown.
    case unknown
}

/// Why an ask no longer waits for an answer.
package enum StepEnded: String, Sendable, Hashable {
    /// The program withdrew it (`cancel_operation`), or its access ended.
    case withdrawn
    /// It lapsed unanswered.
    case lapsed
    /// It was answered already.
    case answered
}

/// The step answers the agent reads (agent access 4.7): the app records each answer in the registry's `access_control`
/// rows with an HMAC under the account's control key over the answer and the step's terms (`StepAnswerTerms`), and only
/// an answer whose MAC verifies over the terms of the row being settled is returned. W12.7d backs it; the framework
/// tests back it in memory.
package protocol StepAnswerReading: Sendable {
    /// The verified answer to the step `terms` describe, or `nil` while there is none: an answer recorded for another
    /// row of the same step id (other arguments, another lapse, another program or tool) is none.
    func answer(to terms: StepAnswerTerms) async throws(StoreFailure) -> StepAnswer?
    /// A coalesced wakeup at every change of the answers, from now on: a tracked stream, so a call waiting for an
    /// answer parks at a tracked wait and never polls.
    func changes() -> TrackedStream<Void>
}

/// Where the app records a step answer (agent access 4.7): the registry writer's `access_control` row with its MAC.
/// W12.7d backs it with the app's `AccessGrantWriter`.
package protocol StepAnswerRecording: Sendable {
    /// Records `answer` to the step row `terms` describe, the one the person was shown.
    func record(_ answer: StepAnswer, to terms: StepAnswerTerms) async throws(StoreFailure)
}

/// Lower-case hex for the byte members of step values.
enum StepHex {
    /// The hex text of `bytes`.
    static func text(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// The bytes of hex `text`, refused unless it holds exactly `count` bytes of lower-case hex.
    static func bytes(of text: String, count: Int) throws(JSONDecodingError) -> [UInt8] {
        let digits = Array(text.utf8)
        guard digits.count == count * 2 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.hex")))
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        var index = 0
        while index < digits.count {
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.hex")))
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    /// The value of one lower-case hex digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case 0x30...0x39: digit - 0x30
        case 0x61...0x66: digit - 0x61 + 10
        default: nil
        }
    }
}
