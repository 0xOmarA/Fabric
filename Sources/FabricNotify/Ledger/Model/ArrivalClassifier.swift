package import FabricCore
package import FabricStore

/// How a candidate is presented (PN 1.3.4; persisted as `notify_candidate.arrival`).
package enum ArrivalClass: Int64, PersistedCode, CaseIterable, Sendable {
    /// One individual notification with its own sound.
    case live = 1
    /// Subject to the catch-up limits of PN 1.7.5.
    case catchUp = 2
}

/// What the placing transaction knows about how long an event waited (PN 1.3.4).
package enum ArrivalEvidence: Sendable, Equatable {
    /// Placed by a sync response with this observation window and this clamped age.
    case stream(ObservationWindow, Knowledge<EventAge>)
    /// Placed by a pagination page, gap fill, bootstrap chunk or island merge: age only.
    case fetched(Knowledge<EventAge>)
}

/// The pure arrival classifier (PN 1.3.4): flood limits apply only to events that waited while nothing
/// observed the account, judged from evidence the receiving process measured itself.
///
/// A continuous observation window of at most `liveBound` proves every event of the response waited at most
/// that long, whatever its age says (tuwunel's age carries the sending server's clock skew, backbone F21).
/// Otherwise the clamped age decides, and an unknown age is catch-up, because nothing proves it is young.
///
/// ```swift
/// let arrival = ArrivalClassifier.classify(.stream(.continuous(span: .seconds(20)), age), liveBound: .seconds(120))   // .live
/// ```
package enum ArrivalClassifier {
    /// The live bound of PN 1.3.4.
    package static let liveBound: Duration = .seconds(120)

    /// Live when the window proves the event waited at most `liveBound`; otherwise by clamped age.
    package static func classify(_ evidence: ArrivalEvidence, liveBound: Duration) -> ArrivalClass {
        switch evidence {
        case .stream(.continuous(let span), _) where span <= liveBound:
            return .live
        case .stream(_, let age), .fetched(let age):
            switch age {
            case .known(let known): return known.duration <= liveBound ? .live : .catchUp
            case .confirmedAbsent, .unknown, .unavailable: return .catchUp
            }
        }
    }

    /// Whether a response with this window opens or continues a catch-up episode (PN 1.7.5): every window that
    /// is not continuous within the live bound.
    package static func opensEpisode(_ window: ObservationWindow, liveBound: Duration) -> Bool {
        switch window {
        case .continuous(let span): span > liveBound
        case .unobserved: true
        }
    }
}
