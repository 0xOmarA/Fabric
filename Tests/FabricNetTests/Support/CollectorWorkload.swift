import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import Foundation
import Synchronization

/// A response head for the collector tests (backbone 2.1; BB-A22).
enum CollectorWorkload {
    /// A 200 response to a `/sync` request carrying `fields`.
    static func response(fields: [String: String]) throws -> HTTPURLResponse {
        guard
            let url = URL(string: "https://example.org/_matrix/client/v3/sync"),
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields)
        else {
            throw CollectorWorkloadError.unbuildableResponse
        }
        return response
    }
}

/// A transport observer that keeps the completion and the received byte count.
final class RecordingObserver: TransportObserver {
    /// What was reported.
    private let state = Mutex(RecordedExchange())

    /// The completion, once reported.
    var completion: TransportCompletion? { state.withLock { $0.completion } }
    /// The body bytes reported so far.
    var receivedBytes: Int { state.withLock { $0.receivedBytes } }

    /// The head arrived; nothing to keep.
    func transportReceivedHead() {}

    /// Adds `byteCount` to the received bytes.
    func transportReceived(byteCount: Int) {
        state.withLock { $0.receivedBytes += byteCount }
    }

    /// Uploads are not observed here.
    func transportSent(totalBytes: Int64) {}

    /// Keeps the completion.
    func transportFinished(_ completion: TransportCompletion) {
        state.withLock { $0.completion = completion }
    }
}

/// The mutable part of a `RecordingObserver`.
private struct RecordedExchange {
    /// The completion, once reported.
    var completion: TransportCompletion?
    /// The body bytes reported so far.
    var receivedBytes = 0
}

/// Why the workload could not run.
enum CollectorWorkloadError: Error {
    /// Foundation refused the test response.
    case unbuildableResponse
}
