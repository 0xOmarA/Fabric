package import FabricMCP
internal import FabricRuntime
internal import Foundation

/// How a pending Fabric-side step reaches the client (agent access 4.7), decided from the `RequestPeer` of the request
/// being answered and the measured client, before anything is submitted:
///
/// | Request declared | Route |
/// |------------------|-------|
/// | 2026-07-28 with URL elicitation, from a client `InteractionQuirks` records as opening custom-scheme URLs | `modernURL`: an `InputRequiredResult` with one URL request and a sealed step `requestState` |
/// | 2025-11-25 with URL elicitation, the client recorded as above | `legacyURL`: `elicitation/create` in URL mode with a fresh `elicitationId` |
/// | anything else (2025-06-18, no URL mode, a client not so recorded) | `complete`: the waiting report with its handle |
///
/// The URL route is off by default: no production identity is recorded (AA-P17 refused by default), so every
/// production client gets the complete waiting result, the step notice and "Needs you".
package enum StepRoute: Sendable, Hashable {
    /// MRTR `input_required` with a URL request.
    case modernURL
    /// Legacy `elicitation/create` in URL mode.
    case legacyURL
    /// The complete waiting report.
    case complete

    /// The route for a request that declared `peer` from a client that renders step URLs as `rendering` says.
    package init(peer: RequestPeer, rendering: StepURLRendering) {
        guard rendering == .opensCustomSchemes, peer.capabilities.elicitation.contains(.url) else {
            self = .complete
            return
        }
        switch peer.era {
        case .modern: self = .modernURL
        case .legacy(let revision): self = revision.hasIconsAndURLElicitation ? .legacyURL : .complete
        }
    }
}

/// The URL of a step (agent access 4.7): `x-fabric-open:agents/step/<step id>?token=<activation token>`, which only lets
/// the step sheet open directly and grants nothing.
enum StepURL {
    /// Fabric's sentence beside the URL.
    static let message = "Fabric needs you to answer a request in Fabric before it goes ahead."

    /// The URL of `step` with its activation token.
    static func text(of step: StepID, token: [UInt8]) -> String {
        "x-fabric-open:agents/step/\(step.hex)?token=\(Base64URL.encode(Data(token)))"
    }
}
