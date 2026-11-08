import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One Fabric device in a verification: its host (an app host on its own Mac) and its account there.
struct SasParty: Sendable {
    /// The host that owns the account.
    let host: ProcessRigHost
    /// The account.
    let account: AccountKey
    /// The user at tuwunel.
    let user: TestAccount
}

/// A SAS verification between two Fabric devices on a `ProcessRig`, driven as their users drive the verification sheet:
/// the `e2ee.verification` commands of EI 1.34 written to each owner's inbox, and the flows read back through the
/// hosts' `verificationFlows` probe (EI 1.24). Fabric runs on both sides, so the codes agreeing is a weaker oracle; the
/// tests judge the result by what tuwunel then publishes. Each step waits for its phase through the rig's settles and,
/// when a settle leaves it unreached, the hosts' next deadlines (`ProcessRig.converge`), never on wall-clock time.
enum FabricSas {
    /// Verifies `responder` from `requester` by a request-less to-device start to the responder's device (the
    /// requester must know the device: the two share an encrypted room); answers both sides' final phases once both
    /// flows ended.
    static func run(_ requester: SasParty, _ responder: SasParty, in rig: ProcessRig) async throws -> SasOutcome {
        let hosts = [requester.host, responder.host]
        let target: JSONValue = ["target": "legacyDevice", "user": .string(responder.user.userID.rawValue), "device": .string(responder.user.deviceID.rawValue)]
        try await submit(requester, ["start": target])
        let answering = try await rig.converge("the responder sees the request", hosts: hosts) {
            try await flows(of: responder).first { $0.role == "responder" && $0.peer == requester.user.userID.rawValue && $0.phase == "requested" }
        }
        try await submit(responder, ["flow": .string(answering.flow), "action": "accept"])
        let shownByRequester = try await rig.converge("the requester compares", hosts: hosts) {
            try await flows(of: requester).first { $0.role == "initiator" && $0.peer == responder.user.userID.rawValue && $0.phase == "sasComparing" }
        }
        let shownByResponder = try await rig.converge("the responder compares", hosts: hosts) {
            try await flows(of: responder).first { $0.flow == answering.flow && $0.phase == "sasComparing" }
        }
        try await submit(requester, ["flow": .string(shownByRequester.flow), "action": "confirmSas"])
        try await submit(responder, ["flow": .string(answering.flow), "action": "confirmSas"])
        let requesterEnd = try await rig.converge("the requester's flow ends", hosts: hosts) {
            try await flows(of: requester).first { $0.flow == shownByRequester.flow && $0.phase.hasPrefix("done") }
        }
        let responderEnd = try await rig.converge("the responder's flow ends", hosts: hosts) {
            try await flows(of: responder).first { $0.flow == answering.flow && $0.phase.hasPrefix("done") }
        }
        return SasOutcome(
            codesAgree: shownByRequester.codes != nil && shownByRequester.codes == shownByResponder.codes, requester: requesterEnd.phase,
            responder: responderEnd.phase)
    }

    /// The flows of `party`'s store.
    static func flows(of party: SasParty) async throws -> [FlowReading] {
        try await party.host.probe("verificationFlows", account: party.account).member("flows").elements().map { flow in
            FlowReading(
                flow: try flow.decode(String.self, at: "flow"), peer: try flow.decode(String.self, at: "peer"), role: try flow.decode(String.self, at: "role"),
                phase: try flow.decode(String.self, at: "phase"), codes: try? flow.decode(String.self, at: "codes"))
        }
    }

    /// Writes an `e2ee.verification` command with `payload` to `party`'s inbox.
    private static func submit(_ party: SasParty, _ payload: JSONValue) async throws {
        try await party.host.command(
            "submit", ["account": .string(party.account.rawValue), "raw": ["kind": "e2ee.verification", "payloadVersion": 1, "payload": payload]])
    }
}

extension ProcessRig {
    /// The first value `reading` finds, each round after a settle of the rig. A settle returns only once the hosts
    /// consumed the news of every write made before it, theirs and the test's (CR-W13-165), so a round that finds none
    /// has no news left to wait for: it moves the rig's clocks to the nearest deadline `hosts` report (a delay of a
    /// host's own), and fails when none has one, or after `convergeRounds` rounds. On the rig's clocks, with no
    /// wall-clock deadline; `what` names the wait in the failure.
    func converge<Value: Sendable>(_ what: String, hosts: [ProcessRigHost], _ reading: () async throws -> Value?) async throws -> Value {
        for _ in 0..<Self.convergeRounds {
            try await settle()
            if let value = try await reading() {
                return value
            }
            var nearest: Int64?
            for host in hosts {
                if let deadline = try? await host.command("clock").decode(Int64.self, at: "nextDeadline") {
                    nearest = min(nearest ?? deadline, deadline)
                }
            }
            guard let nearest else {
                throw HarnessFailure.malformed(what: what, reason: "not reached once the rig settled, and no host has a deadline")
            }
            try await advance(by: .milliseconds(max(nearest, 1)))
        }
        throw HarnessFailure.malformed(what: what, reason: "not reached after \(Self.convergeRounds) rounds")
    }

    /// The most rounds `converge` takes: a reading that more deadlines than this do not bring about is a defect to
    /// report, not to wait out.
    static let convergeRounds = 200
}

/// One flow as a host's `verificationFlows` probe reads it.
struct FlowReading: Sendable, Equatable {
    /// The flow ID.
    let flow: String
    /// The peer user.
    let peer: String
    /// `initiator` or `responder`.
    let role: String
    /// The phase by case name (`done.verified` and the other results).
    let phase: String
    /// The SAS shown while comparing.
    let codes: String?
}

/// How a verification ended on both sides.
struct SasOutcome: Sendable, Equatable {
    /// Whether both sides showed the same codes.
    let codesAgree: Bool
    /// The requester's final phase.
    let requester: String
    /// The responder's final phase.
    let responder: String
}
