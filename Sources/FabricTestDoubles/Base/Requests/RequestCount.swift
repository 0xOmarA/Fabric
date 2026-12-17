package import FabricNet
internal import Synchronization

/// Count actual requests to the test server, including ones still owned by a previous episode.
package final class RequestCount: Sendable {
    private let pending = Atomic<Int>(0)
    package init() {}

    package var current: Int { pending.load(ordering: .acquiring) }

    package func observing(_ transport: any HTTPTransport) -> any HTTPTransport {
        TrackedTransport(base: transport, count: self)
    }

    private struct TrackedTransport: HTTPTransport {
        let base: any HTTPTransport
        let count: RequestCount

        func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
            count.pending.add(1, ordering: .releasing)
            return base.start(request, observer: Observer(base: observer, count: count))
        }

        func flushConnections() async { await base.flushConnections() }
    }

    private final class Observer: TransportObserver {
        let base: any TransportObserver
        let count: RequestCount

        init(base: any TransportObserver, count: RequestCount) {
            self.base = base
            self.count = count
        }

        var cancelling: Bool { base.cancelling }
        func transportReceivedHead() { base.transportReceivedHead() }
        func transportReceived(byteCount: Int) { base.transportReceived(byteCount: byteCount) }
        func transportSent(totalBytes: Int64) { base.transportSent(totalBytes: totalBytes) }
        func transportFinished(_ completion: TransportCompletion) {
            base.transportFinished(completion)
            count.pending.subtract(1, ordering: .releasing)
        }
    }
}
