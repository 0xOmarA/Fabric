/// Everything that can go wrong while the harness prepares, runs or talks to a counterpart.
///
/// The harness throws this one type so a failing test prints what the harness was doing and, where a child
/// process is involved, the tail of its log. Cases carry the data a person needs to act on the failure, never
/// a pre-formatted message.
package enum HarnessFailure: Error, Sendable, Equatable {
    /// A third-party tool the harness needs is missing or not executable.
    case toolMissing(name: String, path: String)
    /// A file or folder the harness must create or read could not be prepared.
    case fileSystem(operation: String, path: String, reason: String)
    /// A child process could not be started.
    case launchFailed(name: String, reason: String)
    /// A child process ended while the harness still needed it.
    case processExited(name: String, exit: ProcessExit, logTail: String)
    /// A server did not become ready within its budget.
    case notReady(name: String, reason: String, logTail: String)
    /// No usable local port could be obtained.
    case portUnavailable(reason: String)
    /// The requested variant or operation cannot work (an OAuth server without a known URL, an admin request
    /// on a server without admin room).
    case invalidVariant(reason: String)
    /// A condition did not hold within its timeout (see `eventually`).
    case timedOut(what: String)
    /// A request could not be sent or its response not read.
    case transport(reason: String)
    /// A server answered with a status the harness did not expect.
    case unexpectedStatus(status: Int, path: String, body: String)
    /// A document could not be read as the shape the harness expected.
    case malformed(what: String, reason: String)
    /// A peer or the proxy answered a command with an error.
    case counterpart(CounterpartFailure)
    /// A disk image command failed.
    case diskImage(command: String, reason: String)
}

/// The error object of a JSON-lines answer from a peer or the proxy.
package struct CounterpartFailure: Sendable, Equatable {
    /// The machine-readable class the counterpart gave (`matrix`, `unknown_command`, `RuleError`, ...).
    package let kind: String
    /// The human-readable message.
    package let message: String
    /// The Matrix error code when `kind` is `matrix`.
    package let errcode: String?
    /// The HTTP status when the counterpart saw one.
    package let status: Int?

    /// A failure with the fields of the wire object.
    package init(kind: String, message: String, errcode: String? = nil, status: Int? = nil) {
        self.kind = kind
        self.message = message
        self.errcode = errcode
        self.status = status
    }
}

/// How a child process ended.
package enum ProcessExit: Sendable, Equatable {
    /// The process called `exit` with this status.
    case exited(Int32)
    /// The process was ended by this signal.
    case signaled(Int32)
}
