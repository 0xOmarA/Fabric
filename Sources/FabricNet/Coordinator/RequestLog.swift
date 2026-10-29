import FabricAPI
import FabricCore
internal import os

/// The one `info` line per completed request (ES 1.3.9, backbone 7.1, 7.2): operation, rate class, status or
/// failure case, duration, bytes in and out, the request trace and attempt. Never the URL or path (they hold
/// identifiers), never a header or a body; every interpolated value is a Fabric-generated or enum value,
/// logged `.public`.
enum RequestLog {
    /// Logs a completed attempt.
    static func completed(_ request: PreparedRequest, verdict: Classified, wire: WireResult) {
        let result: String =
            switch verdict {
            case .success(let response): String(response.status)
            case .failure(let failure): failure.logName
            }
        let role: String =
            switch wire.role {
            case .leader: "sent"
            case .joined: "joined"
            }
        Log.network.info(
            "\(request.operation.rawValue, privacy: .public) \(request.rateClass.rawValue, privacy: .public) \(result, privacy: .public) \(role, privacy: .public) in \(wire.duration.description, privacy: .public), \(wire.receivedBytes, privacy: .public) bytes in, \(request.bodyByteCount, privacy: .public) bytes out, trace \(wire.trace.id.description, privacy: .public) attempt \(wire.trace.attempt, privacy: .public)"
        )
    }
}

/// Failure case names for logs and tests.
extension NetworkFailure {
    /// The case and its key payload as text without server strings, logged `.public`.
    package var logName: String {
        switch self {
        case .connectivity(let reason): "connectivity.\(reason.logName)"
        case .outcomeUnknown(let cause): "outcomeUnknown.\(cause.logName)"
        case .rateLimited: "rateLimited"
        case .serverUnavailable(let status): "serverUnavailable.\(status)"
        case .authentication(let failure): "authentication.\(failure.logName)"
        case .interactiveAuthRequired: "interactiveAuthRequired"
        case .rejected(_, let status): "rejected.\(status)"
        case .protocolViolation: "protocolViolation"
        case .cancelled: "cancelled"
        case .localFault: "localFault"
        }
    }
}

/// Connectivity reason names.
extension ConnectivityFailure {
    /// The case name.
    fileprivate var logName: String {
        switch self {
        case .noPath: "noPath"
        case .dns: "dns"
        case .refused: "refused"
        case .tls: "tls"
        case .connectTimeout: "connectTimeout"
        case .lostAfterSend: "lostAfterSend"
        case .networkChanged: "networkChanged"
        }
    }
}

/// Outcome-unknown cause names.
extension OutcomeUnknownCause {
    /// The case name.
    fileprivate var logName: String {
        switch self {
        case .timedOutAfterSend: "timedOutAfterSend"
        case .connectionLostAfterSend: "connectionLostAfterSend"
        case .truncatedResponse: "truncatedResponse"
        }
    }
}

/// Authentication failure names.
extension AuthenticationFailure {
    /// The case name.
    fileprivate var logName: String {
        switch self {
        case .tokenRejected: "tokenRejected"
        case .refreshRejected: "refreshRejected"
        case .accountRestricted: "accountRestricted"
        case .notSignedIn: "notSignedIn"
        case .identityTokenRejected: "identityTokenRejected"
        }
    }
}
