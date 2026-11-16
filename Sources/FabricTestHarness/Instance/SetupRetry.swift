internal import Foundation

/// The harness's set-up calls straight at a test server (registering a user, joining, sending, operator commands and the
/// raw requests of a tenant), tried again when the request never got an answer: a transport failure only, never an HTTP
/// answer, three tries in all with a short growing pause between them.
///
/// On 2026-11-16 three candidates of `develop` failed only at tests' set-up, with `POST /_matrix/client/v3/register`
/// losing its connection (`NSURLErrorDomain -1005`) while ten test jobs used the shared test server at once. A set-up
/// call that cannot reach the server is not the app's failure, so it is tried again, and once the tries are spent the
/// test fails with `HarnessFailure.testServerDidNotAnswer`, which says so.
///
/// What is safe to send again: a `GET`; a `PUT` (a send carries its own transaction ID, so the server keeps one event;
/// an operator command is such a send); a `DELETE`; and a `POST` to a `join` path, which joining twice leaves joined.
/// A registration is begun again from its first step under a new user name, so a first try that registered the user
/// before its answer was lost leaves only an unused account. Not sent again: every other `POST` (`createRoom`, `invite`,
/// `kick`, `ban`, `login`, a media upload and the like), since a lost answer cannot tell whether the server did it;
/// those fail at their first transport failure as before. The app's own requests never go through this.
///
/// ```swift
/// let answer = try await SetupRetry.standard.run(request.method.rawValue + " " + request.path) { _ throws(HarnessFailure) in
///     try await http.send(request, bearer: token)
/// }
/// ```
package struct SetupRetry: Sendable {
    /// How many times a call is sent in all.
    package static let attempts = 3
    /// How far a registration's number moves for each new try (`TestTenant.registerUser`), so a later registration of the
    /// same test never takes a name a lost first try may have registered.
    package static let retryNumberStep = 1_000
    /// The pause before each try after the first, growing.
    package static let pauses: [Duration] = [.milliseconds(200), .milliseconds(600)]

    /// How a pause is waited.
    private let pause: @Sendable (Duration) async -> Void

    /// A retry that waits each pause with `pause`; a test of the retry records the pauses instead of waiting.
    package init(pause: @escaping @Sendable (Duration) async -> Void) {
        self.pause = pause
    }

    /// The harness's own: pauses on the real clock, since the server it waits for runs on it.
    package static let standard = SetupRetry { duration in
        try? await Task.sleep(for: duration)
    }

    /// Whether `request` may be sent again after a transport failure without doing twice what the test asked once.
    package static func isRepeatable(_ request: RawAdminRequest) -> Bool {
        switch request.method {
        case .get, .put, .delete: true
        case .post: request.path.hasSuffix("/join") || request.path.contains("/join/")
        }
    }

    /// Runs `call` (given the try's number, 1 first) until it returns or fails with anything but a transport failure;
    /// after `attempts` transport failures it throws `testServerDidNotAnswer` naming `what`, the tries and the last
    /// failure's reason.
    package func run<Value>(
        _ what: String, isolation: isolated (any Actor)? = #isolation, _ call: (Int) async throws(HarnessFailure) -> Value
    ) async throws(HarnessFailure) -> Value {
        var lastReason = ""
        for attempt in 1...Self.attempts {
            if attempt > 1 {
                await pause(Self.pauses[min(attempt - 2, Self.pauses.count - 1)])
            }
            do {
                return try await call(attempt)
            } catch .transport(let reason) {
                lastReason = reason
            }
        }
        throw .testServerDidNotAnswer(request: what, attempts: Self.attempts, lastReason: lastReason)
    }

    /// Sends `request` through `http` as `bearer`, again on a transport failure when it is repeatable
    /// (`isRepeatable`), once otherwise.
    package func send(_ request: RawAdminRequest, bearer: String?, through http: HarnessHTTP) async throws(HarnessFailure) -> RawJSONResponse {
        guard Self.isRepeatable(request) else {
            return try await http.send(request, bearer: bearer)
        }
        return try await run("\(request.method.rawValue) \(request.path)") { _ throws(HarnessFailure) in
            try await http.send(request, bearer: bearer)
        }
    }
}
