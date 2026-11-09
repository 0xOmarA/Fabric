import FabricCore
import FabricJSON
import FabricTestHarness

/// What AA-G4 `annotationsTellTheTruth` found wrong with one case (agent access 17.5): none when the tool's listed hints
/// hold for what its call did.
enum AnnotationFinding: Sendable, Equatable {
    /// A read-only tool's call sent these state-changing requests.
    case readSentRequests([String])
    /// A read-only tool's call left this many new agent operations.
    case readAddedOperations(Int)
    /// The case's effect probe changed by this much over the first call and its allowed steps, not by exactly one, so
    /// the call did not act once as a person sees it, or the probe reads the wrong thing.
    case effectNotSeenOnce(Int)
    /// An idempotent tool's second identical call posted this many new steps, asking the user again for a state the
    /// first call already reached; the oracle leaves them unanswered.
    case repeatPostedSteps(Int)
    /// An idempotent tool's second identical call sent these state-changing requests.
    case repeatSentRequests([String])
    /// An idempotent tool's second identical call changed the case's effect probe by this much.
    case repeatChangedEffect(Int)
    /// The call's answer did not hold the value the case's `.answer` probe names at its member: it held this, or nothing.
    case answerDiffers(member: String, found: String?)
}

extension MCPScenario {
    /// Runs `toolCase` through `client` under AA-G4's oracle and returns what it found (agent access 17.5): a tool the
    /// listing calls read-only sends no state-changing request and leaves no agent operation; any other tool's first call,
    /// with every step it posts allowed through the app's writer, changes the case's effect probe by exactly one when the
    /// case names one; the first call's answer holds what a case's `.answer` probe names; and a tool the listing calls
    /// idempotent, called again with the same arguments, posts no step, sends no state-changing request and changes no
    /// probe. A step the second call posts is left unanswered, so the case fails at once instead of waiting on news a
    /// repeated write may never make.
    func annotationFindings(of toolCase: ToolCase, client: MCPClientPeer) async throws -> [AnnotationFinding] {
        let tool = try ListedTool.named(toolCase.tool, in: try await client.listing())
        let bound = try await bind(toolCase, for: tool)
        let operations = try await agentOperationTools().count
        let before = try await reading(of: toolCase.effect, rooms: bound.rooms)
        let mark = try await requestMark()
        let answer = try await callAllowingSteps(tool.name, arguments: bound.arguments, client: client)
        let sent = try await stateChangingRequests(since: mark)
        var findings = answerFindings(of: toolCase.effect, in: answer)
        if tool.readOnly {
            if !sent.isEmpty {
                findings.append(.readSentRequests(sent))
            }
            let added = try await agentOperationTools().count - operations
            if added != 0 {
                findings.append(.readAddedOperations(added))
            }
            return findings
        }
        let after = try await reading(of: toolCase.effect, rooms: bound.rooms)
        if let before, let after, after - before != 1 {
            findings.append(.effectNotSeenOnce(after - before))
        }
        guard tool.idempotent == true else {
            return findings
        }
        let repeatMark = try await requestMark()
        let posted = try postedSteps()
        _ = try await client.callTool(tool.name, arguments: bound.arguments)
        try await settle()
        let asked = Set(try postedSteps()).subtracting(posted).count
        if asked != 0 {
            findings.append(.repeatPostedSteps(asked))
        }
        let repeated = try await stateChangingRequests(since: repeatMark)
        if !repeated.isEmpty {
            findings.append(.repeatSentRequests(repeated))
        }
        let again = try await reading(of: toolCase.effect, rooms: bound.rooms)
        if let after, let again, again != after {
            findings.append(.repeatChangedEffect(again - after))
        }
        return findings
    }

    /// What an `.answer` probe finds wrong with the call's `answer`: nothing for any other probe, or when the answer's
    /// structured content holds the probe's value at its member.
    private func answerFindings(of probe: EffectProbe, in answer: JSONView) -> [AnnotationFinding] {
        guard case .answer(let member, let expected) = probe else {
            return []
        }
        let found = try? answer.member("structured").decode(String.self, at: JSONKey(member))
        return found == value(of: expected) ? [] : [.answerDiffers(member: member, found: found)]
    }

    /// Calls `tool` and allows, through the app's writer, every step the call posted (agent access 17.4's step driver),
    /// returning the call's answer once the app consumed the news each allowed command made at the server.
    @discardableResult
    private func callAllowingSteps(_ tool: String, arguments: JSONObject, client: MCPClientPeer) async throws -> JSONView {
        let posted = try postedSteps()
        let answer = try await client.callTool(tool, arguments: arguments)
        try await settle()
        var answered = Set(posted)
        for step in try postedSteps() where !answered.contains(step) {
            answered.insert(step)
            try await answerStepAndReadItsNews(step)
        }
        return answer
    }
}
