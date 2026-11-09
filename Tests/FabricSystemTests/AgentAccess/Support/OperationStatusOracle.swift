import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One command as the host's `agentCommands` probe reads it from committed data (agent access 6.3, 17.3): its
/// registered status with the success, failure and wait it holds, beside its owner's commit, the live intent row and
/// the end kept with its payload once the engine deleted the row.
struct CommandReading: Sendable, Equatable, CustomStringConvertible {
    /// The command ID in hex.
    let command: String
    /// The command kind, `nil` when no intent or kept payload names it.
    let kind: String?
    /// The status's `KindStatus` case name, `nil` when it reads unknown.
    let status: String?
    /// The success value while succeeded.
    let result: JSONValue?
    /// The success value's kind while succeeded.
    let resultKind: String?
    /// The failure while failed: `["terminal", reason]` or `["registered", code]`.
    let failure: JSONValue?
    /// The wait reason's name while waiting or needing the user.
    let wait: String?
    /// The live intent row's state and reason.
    let intent: CommittedState?
    /// The end kept beside the payload.
    let end: CommittedState?

    /// One `commands` element of the probe's answer.
    init(_ view: JSONView) throws {
        command = try view.decode(String.self, at: "command")
        kind = try? view.decode(String.self, at: "kind")
        status = try? view.decode(String.self, at: "status")
        result = Self.present(try? view.member("result").value())
        resultKind = try? view.decode(String.self, at: "resultKind")
        failure = Self.present(try? view.member("failure").value())
        wait = try? view.decode(String.self, at: "wait")
        intent = try? CommittedState(view.member("intent"))
        end = try? CommittedState(view.member("end"))
    }

    /// `value` unless it is JSON's `null`.
    private static func present(_ value: JSONValue?) -> JSONValue? {
        value == .null ? nil : value
    }

    /// The reading as a failure message shows it.
    var description: String {
        let parts: [(String, String?)] = [
            ("kind", kind), ("status", status), ("result", result.map { String(decoding: $0.encoded(), as: UTF8.self) }), ("resultKind", resultKind),
            ("failure", failure.map { String(decoding: $0.encoded(), as: UTF8.self) }), ("wait", wait), ("intent", intent?.description),
            ("end", end?.description),
        ]
        return "\(command) {" + parts.map { "\($0.0): \($0.1 ?? "-")" }.joined(separator: ", ") + "}"
    }
}

/// What an owner committed for a command: an intent row's state (`IntentState`'s case name) or a kept end's (`none`,
/// `succeeded`, `cancelled`, `failed`), with its park or terminal reason.
struct CommittedState: Sendable, Equatable, CustomStringConvertible {
    /// The state's name.
    let state: String
    /// The reason, as stored.
    let reason: JSONValue?

    /// The probe's `{"state", "reason"}`; JSON's `null` is no state.
    init(_ view: JSONView) throws {
        state = try view.decode(String.self, at: "state")
        let stored = try? view.member("reason").value()
        reason = stored == .null ? nil : stored
    }

    /// The state and its reason.
    var description: String {
        reason.map { "\(state) \(String(decoding: $0.encoded(), as: UTF8.self))" } ?? state
    }
}

/// What AA-G23 `operationStatusMatchesTheIntent` found wrong at one of its readings (agent access 17.5): none when the
/// non-owning process read each command as its owner committed it.
enum OperationStatusFinding: Sendable, Equatable {
    /// The non-owning process read the command otherwise than the owner did over the same commits: the owner's reading,
    /// then the non-owner's.
    case readersDisagree(point: String, owner: String, nonOwner: String)
    /// The non-owner's status is not one the owner's commit allows: the commit, then the status read.
    case statusNotTheCommitted(point: String, command: String, committed: String, status: String?)
    /// The non-owner read a failure whose shared reason is not the one the intent committed.
    case failureNotTheCommitted(point: String, command: String, committed: String, failure: String)
    /// The non-owner read a success without a value, or with a value of another kind than the command's.
    case resultNotTheKinds(point: String, command: String, kind: String?, resultKind: String?)
    /// The success value names, at `member`, what the server does not hold: the value read, then the server's.
    case resultNotAtTheServer(point: String, command: String, member: String, result: String, server: String)
    /// At the last reading, once every step was allowed and every request answered, the non-owner read no status of a
    /// command the case made, or read the command not at all.
    case unreadAtTheEnd(command: String)
}

/// One case's run under AA-G23's oracle: the readings taken, each the non-owner's, and what was found wrong.
struct OperationStatusRun: Sendable {
    /// Each reading point's name with the non-owner's readings there, in order.
    let readings: [(point: String, commands: [CommandReading])]
    /// The findings.
    let findings: [OperationStatusFinding]
}

/// What `operationStatusRun` gathered so far.
private struct OperationStatusReading {
    /// The live agent-origin intents before the call.
    let before: Set<String>
    /// The commands the case made, in the order found.
    var commands: [String] = []
    /// The non-owner's readings so far.
    var readings: [(point: String, commands: [CommandReading])] = []
    /// What was found wrong so far.
    var findings: [OperationStatusFinding] = []
}

/// The holds AA-G23 puts on one host's listener (agent access 17.5): the answer of the next state-changing request of
/// each shape a command kind sends (`PUT` of a room event, state event, redaction or profile field; `POST` of a
/// membership change, a room creation or a device deletion) is held until released, so the intent is read while its
/// request is at the server. A shape no command of the case sends holds nothing.
struct OperationStatusHolds: Sendable {
    /// The hold's name.
    static let name = "aa-g23-command-request"
    /// The `PUT` requests a command sends.
    static let puts = ProxyMatch(method: .put, path: "^/_matrix/client/v3/(rooms/[^/]+/(send|state|redact)/.*|profile/[^/]+/(displayname|avatar_url))$")
    /// The `POST` requests a command sends.
    static let posts = ProxyMatch(
        method: .post, path: "^/_matrix/client/v3/(rooms/[^/]+/(invite|join|leave|forget|kick|ban|unban|knock)|join/[^/]+|knock/[^/]+|createRoom|delete_devices)$")

    /// The listener.
    let listener: FaultProxy
    /// The rules added.
    let rules: [ProxyRuleID]

    /// Holds the next request of each shape at `host`'s listener.
    static func add(at host: ProcessRigHost) async throws -> OperationStatusHolds {
        var rules: [ProxyRuleID] = []
        for match in [puts, posts] {
            rules.append(try await host.listener.addRule(match, .hold(name: name, until: .release), times: 1))
        }
        return OperationStatusHolds(listener: host.listener, rules: rules)
    }

    /// Whether a request's answer is held now.
    func held() async throws -> Bool {
        try await listener.pending().holds.contains(Self.name)
    }

    /// Releases every held answer.
    func release() async throws {
        _ = try await listener.release(name: Self.name)
    }

    /// Removes the rules, so nothing more is held.
    func remove() async throws {
        for rule in rules {
            try await listener.removeRule(rule)
        }
    }
}

/// The cases AA-G23 drives (agent access 17.5): a case whose tool submits a command; a tool that only reads or waits
/// prepares no kind, so it has no operation whose status a process could read.
enum OperationStatusCases {
    /// The served catalog's descriptors, production's and the fixtures'.
    static let descriptors: [String: AccessToolDescriptor] = {
        guard let catalog = try? AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: catalog.descriptors.map { ($0.name.rawValue, $0) })
    }()

    /// Whether `tool` submits a command (its effect is `.command`); a tool the catalog does not serve is a broken case.
    static func submitsACommand(_ tool: String) throws -> Bool {
        guard let descriptor = descriptors[tool] else {
            throw CaseRunFailure.notListed(tool)
        }
        if case .command = descriptor.effect {
            return true
        }
        return false
    }
}

extension MCPScenario {
    /// Runs `toolCase` through `client` under AA-G23's oracle (agent access 17.5) and reads the case's commands at each
    /// change of their intents that the rig can hold still: after the call; while a command's request is at the server
    /// and its answer held at the owner's listener (`OperationStatusHolds`), once per request held; after the answer;
    /// and for each step the call posted, allowed through the app's writer as `annotationFindings` allows it, the same
    /// in-flight and answered readings, plus, while the agent owns alice's account, one after the app launched for the
    /// answer quit and the agent owns it again. The commands are the call's operation handle and every live agent-origin
    /// intent the owner lists that the case did not start with.
    ///
    /// Each reading reads every command twice through the `agentCommands` probe: in the process that owns alice's account
    /// and in one that does not (the agent host while an app owns it; while the agent owns it, an app host launched with
    /// its runtime held, which opens the root and the account's store but never acquires the account, and quits after
    /// the reading). The non-owner's reading must equal the owner's, whose intent row and kept end are what the intent
    /// committed; its status must be one that commit allows (`allowedStatuses`), a failure must carry the committed
    /// shared reason, and a success must hold a value of the command's own kind naming what the server holds. Once every
    /// step was allowed and every request answered, every command the case made must read a status: a probe or a reader
    /// that reads nothing would otherwise agree with itself and pass.
    func operationStatusRun(of toolCase: ToolCase, client: MCPClientPeer) async throws -> OperationStatusRun {
        let tool = try ListedTool.named(toolCase.tool, in: try await client.listing())
        let bound = try await bind(toolCase, for: tool)
        let owner = runningApp ?? agent
        var reading = OperationStatusReading(before: Set(try await liveAgentCommands(through: owner)))
        let posted = try postedSteps()
        let holds = try await OperationStatusHolds.add(at: owner)
        let answer = try await client.callTool(tool.name, arguments: bound.arguments)
        try await settle()
        if let handle = try? answer.member("structured").decode(String.self, at: "operation"), let command = Self.command(ofHandle: handle) {
            reading.commands.append(command)
        }
        try await read(at: "after the call", owner: owner, into: &reading)
        try await releaseEachHeld(holds, at: owner, point: "the call", into: &reading)
        try await holds.remove()
        var answered = Set(posted)
        for step in try postedSteps() where !answered.contains(step) {
            answered.insert(step)
            try await allow(step, point: "step \(answered.count - posted.count)", into: &reading)
        }
        let last = Dictionary((reading.readings.last?.commands ?? []).map { ($0.command, $0.status) }) { first, _ in first }
        for command in reading.commands where (last[command] ?? nil) == nil {
            reading.findings.append(.unreadAtTheEnd(command: command))
        }
        return OperationStatusRun(readings: reading.readings, findings: reading.findings)
    }

    /// Releases the request `holds` held at `owner`'s listener, settles and reads, as long as one is held: each round
    /// is one request's answer, so a command of two requests (a direct chat and its first message) is read between them.
    private func releaseEachHeld(_ holds: OperationStatusHolds, at owner: ProcessRigHost, point: String, into reading: inout OperationStatusReading) async throws {
        var round = 0
        while try await holds.held() {
            round += 1
            try await holds.release()
            try await settle()
            try await read(at: "\(point), request \(round) answered", owner: owner, into: &reading)
        }
    }

    /// Allows `step` through the app's writer, reading as `operationStatusRun` says: under the app, the running app
    /// owns the account throughout and returns once it consumed the news an accepted request made; under the agent, an
    /// app launched for the answer takes the account over, the agent reads as the non-owner while it runs, and the agent
    /// owns it again once that app quit.
    private func allow(_ step: String, point: String, into reading: inout OperationStatusReading) async throws {
        try await settle()
        if let app = runningApp {
            let poll = try await app.parkedPoll()
            let mark = try await app.listener.logMark()
            let holds = try await OperationStatusHolds.add(at: app)
            _ = try await recordStepAnswer(step, allow: true)
            try await settle()
            try await read(at: "\(point) allowed", owner: app, into: &reading)
            try await releaseEachHeld(holds, at: app, point: point, into: &reading)
            try await holds.remove()
            let writes = try await app.listener.finishedLog(since: mark) { $0.method != "GET" && $0.path != SystemSync.path }
            if writes.contains(where: { (200..<300).contains($0.status ?? 0) }) {
                try await app.waitForAnswer(to: poll)
                try await settle()
                try await read(at: "\(point) news consumed", owner: app, into: &reading)
            }
            return
        }
        let launched = try await rig.launch(.app)
        try await settle()
        let holds = try await OperationStatusHolds.add(at: launched)
        _ = try await launched.command("answerAgentStep", ["step": .string(step), "account": .string(world.alice.key.rawValue), "allow": true])
        try await settle()
        try await read(at: "\(point) allowed", owner: launched, into: &reading)
        try await releaseEachHeld(holds, at: launched, point: point, into: &reading)
        try await holds.remove()
        try await launched.quit()
        try await settle()
        try await read(at: "\(point) after the app quit", owner: agent, into: &reading)
    }

    /// One reading: adds the live agent-origin intents `owner` lists that the case did not start with to the commands,
    /// reads them in `owner` and in a process that does not own the account, and adds what is wrong.
    private func read(at point: String, owner: ProcessRigHost, into reading: inout OperationStatusReading) async throws {
        for command in try await liveAgentCommands(through: owner) where !reading.before.contains(command) && !reading.commands.contains(command) {
            reading.commands.append(command)
        }
        let owned = try await agentCommands(reading.commands, through: owner)
        let read = try await nonOwnerReading(of: reading.commands, owner: owner)
        reading.readings.append((point, read))
        reading.findings += try await findings(at: point, owner: owned, nonOwner: read)
    }

    /// The command IDs of alice's live agent-origin intents, as `host`'s `agentOperations` probe lists them.
    func liveAgentCommands(through host: ProcessRigHost) async throws -> [String] {
        let answer = try await host.command("probe", ["probe": "agentOperations", "account": .string(world.alice.key.rawValue)])
        return try answer.member("operations").elements().map { try $0.decode(String.self, at: "command") }
    }

    /// `commands` as a process that does not own alice's account reads them while `owner` owns it: the serving agent
    /// host while an app owns it; while the agent owns it, an app host launched with its runtime held, which never
    /// acquires the account, quit once it answered.
    func nonOwnerReading(of commands: [String], owner: ProcessRigHost) async throws -> [CommandReading] {
        if owner !== agent {
            return try await agentCommands(commands, through: agent)
        }
        let reader = try await rig.launch(.app, arguments: ["--runtime", "held"])
        let read: Swift.Result<[CommandReading], any Error>
        do {
            read = .success(try await agentCommands(commands, through: reader))
        } catch {
            read = .failure(error)
        }
        try await reader.quit()
        try await rig.settle()
        return try read.get()
    }

    /// `commands` as `host`'s `agentCommands` probe reads them.
    func agentCommands(_ commands: [String], through host: ProcessRigHost) async throws -> [CommandReading] {
        let answer = try await host.command(
            "probe", ["probe": "agentCommands", "account": .string(world.alice.key.rawValue), "commands": .array(commands.map { .string($0) })])
        return try answer.member("commands").elements().map(CommandReading.init)
    }

    /// What is wrong with the non-owner's readings at `point`, measured against the owner's.
    private func findings(at point: String, owner: [CommandReading], nonOwner: [CommandReading]) async throws -> [OperationStatusFinding] {
        var findings: [OperationStatusFinding] = []
        for (owned, read) in zip(owner, nonOwner) {
            if owned != read {
                findings.append(.readersDisagree(point: point, owner: owned.description, nonOwner: read.description))
            }
            let committed = owned.intent ?? owned.end
            if let allowed = Self.allowedStatuses(intent: owned.intent, end: owned.end), !allowed.contains(read.status) {
                findings.append(.statusNotTheCommitted(point: point, command: read.command, committed: committed?.description ?? "nothing", status: read.status))
            }
            if read.status == "failed", case .array(let failure)? = read.failure, failure.first == "terminal", failure.count == 2,
                let committed, committed.state == "failed", committed.reason != failure[1]
            {
                findings.append(
                    .failureNotTheCommitted(
                        point: point, command: read.command, committed: committed.description, failure: String(decoding: failure[1].encoded(), as: UTF8.self)))
            }
            if read.status == "succeeded" {
                if read.result == nil || read.resultKind == nil || read.resultKind != read.kind {
                    findings.append(.resultNotTheKinds(point: point, command: read.command, kind: read.kind, resultKind: read.resultKind))
                }
                if let result = read.result {
                    findings += try await serverFindings(of: result, point: point, command: read.command)
                }
            }
        }
        if owner.count != nonOwner.count {
            findings.append(.readersDisagree(point: point, owner: "\(owner.count) commands", nonOwner: "\(nonOwner.count) commands"))
        }
        return findings
    }

    /// The statuses an owner's commit allows (agent access 6.3's reader): a live intent that is pending or awaits its
    /// observation reads running, waiting, needing the user or, once its kind sees its success already, succeeded; a
    /// parked one needs the user or waits; a succeeded, failed or cancelled row, or a kept end of one, reads exactly that;
    /// a command with no row and no kept payload reads unknown, or cancelled when it was withdrawn before import. A kept
    /// end of `none` (the kind's import was its effect) leaves the status to the kind: `nil`, no constraint.
    static func allowedStatuses(intent: CommittedState?, end: CommittedState?) -> Set<String?>? {
        if let intent {
            switch intent.state {
            case "pending", "awaitingObservation": return ["running", "waiting", "needsUser", "succeeded"]
            case "parked": return ["needsUser", "waiting"]
            default: return [intent.state]
            }
        }
        guard let end else {
            return [nil, "cancelled"]
        }
        return end.state == "none" ? nil : [end.state]
    }

    /// What the server holds against the members of a success value it names (agent access 6.3's successes): an event
    /// of a room is in it as alice reads it; a person's membership of a room is the one the value names; alice's display
    /// name is the value's.
    private func serverFindings(of result: JSONValue, point: String, command: String) async throws -> [OperationStatusFinding] {
        let text: (String) -> String? = { key in
            guard case .object(let object) = result, case .string(let value)? = object[JSONKey(key)] else {
                return nil
            }
            return value
        }
        let found: (String, String, String) -> OperationStatusFinding = { member, value, server in
            .resultNotAtTheServer(point: point, command: command, member: member, result: value, server: server)
        }
        var findings: [OperationStatusFinding] = []
        if let room = text("room"), let event = text("event") {
            let response = try await rig.tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room)/event/\(event)"), as: world.alice.user)
            if !(200..<300).contains(response.status) {
                findings.append(found("event", event, "status \(response.status)"))
            }
        }
        if let room = text("room"), let person = text("person"), let membership = text("membership") {
            let held = try await self.membership(of: try UserId(person), in: try RoomId(room))
            if held != membership {
                findings.append(found("membership", membership, held ?? "none"))
            }
        }
        if let name = text("display_name") {
            let response = try await rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(world.alice.user.userID.rawValue)/displayname"), as: world.alice.user)
            let held = try? response.document().root.decode(String.self, at: "displayname")
            if held != name {
                findings.append(found("display_name", name, held ?? "none"))
            }
        }
        return findings
    }

    /// The command ID in hex an operation handle names (`op_` and the command's 16 bytes in base64url), `nil` for any
    /// other text.
    static func command(ofHandle handle: String) -> String? {
        guard handle.hasPrefix("op_") else {
            return nil
        }
        var base64 = String(handle.dropFirst(3)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64 += "="
        }
        guard let bytes = Data(base64Encoded: base64), bytes.count == 16 else {
            return nil
        }
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0f)]] })
    }
}
