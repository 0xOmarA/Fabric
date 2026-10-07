import FabricAccount
import FabricCore
import Synchronization

@testable import FabricUI

/// One call a scripted security gateway received.
struct SecurityCall: Equatable {
    /// The action.
    let action: SecurityAction
    /// The consent that came with it.
    let consent: DestructiveConsent?
}

/// A security gateway whose behaviour the test scripts per call, recording every call.
final class ScriptedSecurityGateway: SecurityOperating, Sendable {
    /// How the gateway behaves for one call.
    typealias Behaviour = @Sendable (SecurityAction, any UIAResponder) async -> SecurityResult

    /// The behaviour.
    private let behaviour: Behaviour
    /// The calls so far.
    private let log = Mutex<[SecurityCall]>([])

    /// A gateway behaving as `behaviour` says.
    init(_ behaviour: @escaping Behaviour) {
        self.behaviour = behaviour
    }

    /// A gateway that answers every call with `result`.
    convenience init(returning result: SecurityResult) {
        self.init { _, _ in result }
    }

    /// The calls so far, in order.
    var calls: [SecurityCall] {
        log.withLock { $0 }
    }

    /// Records the call and behaves.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        log.withLock { $0.append(SecurityCall(action: action, consent: consent)) }
        return await behaviour(action, responder)
    }
}
