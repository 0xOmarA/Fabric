package import FabricAPI
package import FabricCore
package import Foundation

/// URL loading's collection of a response, for a transport that receives each answer whole (backbone 2.1, 6.4; ES
/// 1.13; CR-W13-133): the in-process `MemoryTransport` of the test rigs. It hands the answer to a `ResponseCollector`,
/// as `URLSessionTransport` hands it each task's, in deliveries of at most `deliveryBytes` as a network delivers a
/// body, so a `/sync` body above the spill threshold goes to the account's spill file and the census meters
/// (`net.responseBody`, `files.open`) move exactly as they move for an exchange of the shipped transport.
///
/// ```swift
/// let collection = AnswerCollection(census: census)
/// collection.report(status: 200, headers: headers, body: bytes, url: request.url, destination: request.destination, to: observer)
/// ```
package struct AnswerCollection: Sendable {
    /// The largest delivery of a body: a network hands URL loading a large body in buffers of about this size.
    package static let deliveryBytes = 65_536

    /// The census meters every collector of the transport moves, taken from its census once.
    private let meters: CollectorMeters

    /// A collection counting in `census`, which the transport is built for.
    package init(census: ResourceCensus) {
        meters = CollectorMeters(in: census)
    }

    /// Reports the answer `status`, `headers` and `body` of the request for `url` to `observer`, as URL loading reports
    /// a response it collected into `destination`: the head, the body in deliveries of at most `deliveryBytes`, one
    /// completion. Once `cancelled` says the exchange was cancelled (its last caller left, a deadline, a bound), no
    /// further delivery comes and the task ends as cancelled, as a cancelled URL-loading task ends.
    package func report(
        status: Int, headers: ResponseHeaders, body: [UInt8], url: URL, destination: BodyDestination, to observer: any TransportObserver,
        cancelled: () -> Bool = { false }
    ) {
        let collector = ResponseCollector(observer: observer, destination: destination, meters: meters)
        let fields = Dictionary(headers.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        guard let head = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields) else {
            collector.finished(error: URLError(.badServerResponse))
            return
        }
        collector.recorded(start: .started)
        collector.received(head: head)
        var offset = 0
        while offset < body.count {
            guard !cancelled() else {
                collector.finished(error: URLError(.cancelled))
                return
            }
            let end = offset &+ min(Self.deliveryBytes, body.count &- offset)
            collector.received(data: Data(body[offset..<end]))
            offset = end
        }
        collector.finished(error: nil)
    }
}
