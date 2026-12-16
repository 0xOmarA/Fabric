import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestServer
import Foundation
import Synchronization

/// A homeserver that accepts every `PUT /sendToDevice`, records its target and body, and refuses everything else.
final class RecordingToDeviceServer: SingleAttemptRequestSender {
    /// The recorded requests.
    private let recorded = Mutex<[RecordedPut]>([])

    /// An empty server.
    init() {}

    /// Every recorded `PUT`, in order.
    var puts: [RecordedPut] {
        recorded.withLock { $0 }
    }

    /// Records a `PUT /sendToDevice` and answers `{}`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .sendToDevice, case .json(let body) = endpoint.body else {
            throw .rejected(.unrecognized, status: 400)
        }
        recorded.withLock { $0.append(RecordedPut(target: endpoint.target, body: body.bytes)) }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array("{}".utf8))))
            return Received(
                value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }
}

/// One recorded `PUT`.
struct RecordedPut: Sendable, Equatable {
    /// The request target.
    let target: String
    /// The body bytes.
    let body: [UInt8]
}
