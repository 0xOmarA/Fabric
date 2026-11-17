package import FabricTestScratch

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
    /// A condition did not hold within its timeout: a bounded wait of an opt-in or report suite, or a server or process
    /// that did not get ready.
    case timedOut(what: String)
    /// A wait that has no deadline ended because its task was cancelled (the test's time limit or the run's
    /// watchdog); `what` names what it waited for.
    case cancelled(what: String)
    /// A command or wait reached a peer of a `PeerHost` after the test closed that peer (`JSONLinePeer.stop()`); the
    /// host itself still runs. `name` is the peer's name on its host.
    case peerClosed(name: String)
    /// A request could not be sent or its response not read.
    case transport(reason: String)
    /// The test server did not answer a set-up call of the harness (`SetupRetry`): `request` lost its connection or
    /// could not connect on every one of its `attempts`, the last time for `lastReason`. A fault of the shared test
    /// server or of the Mac's load, not of the app.
    case testServerDidNotAnswer(request: String, attempts: Int, lastReason: String)
    /// A test's read of a store by the system's `sqlite3` (`StoreToolRead`) failed: the tool exited `status` reading
    /// `query` in `file`, saying `reason` (a lock held past the read's wait says "database is locked").
    case storeReadFailed(query: String, file: String, status: Int32, reason: String)
    /// A server answered with a status the harness did not expect.
    case unexpectedStatus(status: Int, path: String, body: String)
    /// A document could not be read as the shape the harness expected.
    case malformed(what: String, reason: String)
    /// A peer or the proxy answered a command with an error.
    case counterpart(CounterpartFailure)
    /// A disk image command failed.
    case diskImage(command: String, reason: String)
    /// A test asked `ServerFarm` for a tenant of a configuration no shared server may have
    /// (`ServerConfiguration.sharing`); such a test owns its server through `TuwunelInstance.start`.
    case unshareable(ExclusiveReason)
    /// A tenant's operator command named a user or room the tenant neither registered nor claimed
    /// (`TestTenant.operatorCommand`), which on a shared server may be another test's.
    case outsideTenant(identifier: String)
    /// The test scratch facility could not provide the folder of this process, where the run folder lives when
    /// no runner named one.
    case scratchUnavailable(ScratchFailure)
    /// A paged read reached the most pages it may read and would have asked for another: `what` names the read (the
    /// room whose history it was), `pages` how many it read, `token` the one the next page would have started from.
    case pagedPast(what: String, pages: Int, token: String)
}

/// The error object of a JSON-lines answer from a peer or the proxy.
package struct CounterpartFailure: Sendable, Equatable {
    /// The machine-readable class the counterpart gave.
    package let kind: Kind
    /// The human-readable message.
    package let message: String
    /// The Matrix error code when `kind` is `matrix`.
    package let errcode: String?
    /// The HTTP status when the counterpart saw one.
    package let status: Int?

    /// A failure with the fields of the wire object.
    package init(kind: Kind, message: String, errcode: String? = nil, status: Int? = nil) {
        self.kind = kind
        self.message = message
        self.errcode = errcode
        self.status = status
    }

    /// The `kind` of a JSON-lines error object.
    ///
    /// The nio peer and the proxy name the failures they raise on purpose; any other value is the class name
    /// of a Python exception the peer did not anticipate and is kept verbatim in `unknown`.
    package enum Kind: Sendable, Equatable {
        /// The homeserver answered with a Matrix error (`errcode` and `status` are set).
        case matrix
        /// The peer does not know the command.
        case unknownCommand
        /// The peer could not read the command line.
        case badRequest
        /// The command needs a login the peer has not done.
        case notLoggedIn
        /// The peer is already logged in.
        case alreadyLoggedIn
        /// The proxy rejected a rule, profile or command.
        case ruleError
        /// The spec checker (`check_spec.py`) failed to run.
        case checkSpec
        /// The proxy refused a listener's counters: its shared server ends its `/sync` long polls
        /// (`LongPollMode.realLongPoll(reason:)`), so the counts could be another tenant's doing.
        case syncCountsRefused
        /// A kind this harness does not know, with the wire value.
        case unknown(String)

        /// The kind for the wire value `name`.
        package init(wire name: String) {
            self =
                switch name {
                case "matrix": .matrix
                case "unknown_command": .unknownCommand
                case "bad_request": .badRequest
                case "not_logged_in": .notLoggedIn
                case "already_logged_in": .alreadyLoggedIn
                case "RuleError": .ruleError
                case "check_spec": .checkSpec
                case "SyncCountsRefused": .syncCountsRefused
                default: .unknown(name)
                }
        }
    }
}

/// How a child process ended.
package enum ProcessExit: Sendable, Equatable {
    /// The process called `exit` with this status.
    case exited(Int32)
    /// The process was ended by this signal.
    case signaled(Int32)
}
