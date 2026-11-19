import Foundation
import Synchronization

/// The URLSession delegate's network transactions for the read burst, without request data.
final class ReadPoolTrace: Sendable {
    /// Session numbers and the transactions they've reported.
    private let state = Mutex(State())

    /// Keeps the session, local socket and the part of its lifetime visible to the requesting task.
    func record(_ session: ObjectIdentifier, _ metrics: URLSessionTaskTransactionMetrics) {
        state.withLock { (state: inout State) -> Void in
            let number = state.sessions[session] ?? state.sessions.count
            state.sessions[session] = number
            state.transactions.append(
                Transaction(
                    session: number, port: metrics.localPort, reused: metrics.isReusedConnection,
                    connected: metrics.connectEndDate?.timeIntervalSinceReferenceDate,
                    sent: metrics.requestStartDate?.timeIntervalSinceReferenceDate,
                    ended: metrics.responseEndDate?.timeIntervalSinceReferenceDate,
                    closing: (metrics.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Connection") == "close"))
        }
    }

    /// Counts reuse and the maximum overlap of socket lifetimes observed in the metrics.
    func census() -> Census {
        let (sessions, transactions) = state.withLock { ($0.sessions.count, $0.transactions) }
        let observed = transactions.filter { $0.port != nil && $0.sent != nil && $0.ended != nil }
        let sockets = Dictionary(grouping: observed, by: \.port)
        var edges: [(at: Double, change: Int)] = []
        for socket in sockets.values {
            guard let start = socket.compactMap({ $0.connected ?? $0.sent }).min(),
                let end = socket.compactMap(\.ended).max(), start < end
            else {
                continue
            }
            edges.append((start, 1))
            edges.append((end, -1))
        }
        edges.sort { ($0.at, $0.change) < ($1.at, $1.change) }
        var live = 0
        var peak = 0
        for edge in edges {
            live += edge.change
            peak = max(peak, live)
        }
        return Census(sessions: sessions, measured: observed.count, reused: observed.filter(\.reused).count, peak: peak)
    }

    /// Summary of the read burst. Socket lifetimes run from connect to the last recorded response for each port.
    struct Census {
        /// URLSession objects that sent a request.
        let sessions: Int
        /// Transactions with a local port and both request and response timing.
        let measured: Int
        /// Transactions sent on a kept connection.
        let reused: Int
        /// The largest overlap of socket lifetimes visible in the task metrics.
        let peak: Int
    }

    /// Writes a trace when the stress job provides an output path.
    func write() throws {
        guard let path = ProcessInfo.processInfo.environment["FABRIC_READ_POOL_TRACE"] else {
            return
        }
        let transactions = state.withLock { $0.transactions }
        try JSONEncoder().encode(transactions).write(to: URL(filePath: path), options: .atomic)
    }

    /// Session numbers and finished transactions.
    private struct State: Sendable {
        /// A number for each URLSession reference.
        var sessions: [ObjectIdentifier: Int] = [:]
        /// The network transactions reported so far.
        var transactions: [Transaction] = []
    }

    /// One network load's socket and timings. A reused socket need not have a connect time on this transaction.
    private struct Transaction: Encodable, Sendable {
        /// Number of the session that started the task.
        let session: Int
        /// The localhost client port, identifying the socket to the fixture's listener.
        let port: Int?
        /// Whether URLSession marked the connection as kept.
        let reused: Bool
        /// When the connection became usable.
        let connected: Double?
        /// When the request started going out.
        let sent: Double?
        /// When the response finished coming in.
        let ended: Double?
        /// Whether the reply asked the HTTP client to close the connection.
        let closing: Bool
    }
}
