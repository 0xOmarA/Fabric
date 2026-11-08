/// How a paced answer's body flows to its caller on the server clock (`MemoryHomeserver.pace(_:_:times:)`): its head
/// after `firstByte`, then `bytesPerSecond` bytes at the end of each second of the server clock until the body is
/// whole. A slow but flowing response, as a server under load or a slow link gives it (backbone 6.4, 3.3; PN 1.10.2),
/// with no real time in it: the rig's advances move it, and every chunk is counted from the body's start, so a test
/// knows to the second when the body is whole.
package struct BodyPacing: Sendable, Equatable {
    /// How long after the answer the head and the body's first byte come.
    package let firstByte: Duration
    /// How many bytes each later second of the server clock brings.
    package let bytesPerSecond: Int

    /// A pacing; `bytesPerSecond` must be positive.
    package init(firstByte: Duration, bytesPerSecond: Int) throws(BodyPacingError) {
        guard bytesPerSecond > 0, firstByte >= .zero else {
            throw .notPositive
        }
        self.firstByte = firstByte
        self.bytesPerSecond = bytesPerSecond
    }

    /// How long the whole body of `size` bytes takes from the answer: the first byte, then one second per chunk.
    package func duration(of size: Int) -> Duration {
        let chunks = size / bytesPerSecond + (size % bytesPerSecond == 0 ? 0 : 1)
        return firstByte + .seconds(max(chunks, 1))
    }
}

/// Why a `BodyPacing` was refused.
package enum BodyPacingError: Error, Equatable {
    /// The rate was not positive, or the first byte came before the answer.
    case notPositive
}

/// A part of a paced answer as it reaches the caller before the answer itself.
package enum ServerProgress: Sendable, Equatable {
    /// The head: status and headers are on their way, and the body's first byte with them.
    case head
    /// This many more body bytes arrived.
    case bytes(Int)
}

/// One paced answer as the server saw it flow: what an oracle of "never cut" reads.
package struct PacedBody: Sendable, Equatable {
    /// The exchange it answered.
    package let exchange: ServerExchangeID
    /// The body's size in bytes.
    package let size: Int
    /// The body bytes handed to the caller so far.
    package let delivered: Int
    /// Where it stands.
    package let flow: PacedFlow
    /// The server clock when its answer was decided and its body began to flow.
    package let began: Duration
    /// The server clock when it completed or was cut; absent while it flows.
    package let ended: Duration?
}

/// The paced bodies of a server read together: how many flowed at once.
extension [PacedBody] {
    /// The most bodies that flowed at one instant of the server clock: a body counts from `began` until `ended`, and
    /// one that ends at the instant another begins does not overlap it.
    package var peakFlowing: Int {
        var changes: [(at: Duration, delta: Int)] = []
        for body in self {
            changes.append((body.began, 1))
            if let ended = body.ended {
                changes.append((ended, -1))
            }
        }
        changes.sort { $0.at == $1.at ? $0.delta < $1.delta : $0.at < $1.at }
        var current = 0
        var peak = 0
        for change in changes {
            current += change.delta
            peak = Swift.max(peak, current)
        }
        return peak
    }
}

/// Where a paced answer stands.
package enum PacedFlow: Sendable, Equatable {
    /// Its body is still flowing.
    case flowing
    /// Its whole body reached the caller and the answer completed.
    case completed
    /// Its caller withdrew it before its body was whole: Fabric cut it.
    case cut
}

/// A pacing rule: the answers to the next `remaining` requests `match` names flow as `pacing` says.
struct PacingRule: Sendable {
    /// The requests it paces.
    let match: RequestPattern
    /// The pacing.
    let pacing: BodyPacing
    /// How many more answers it paces.
    var remaining: Int
}

/// Where the pacing of one request stands, by its ticket.
enum PacerState: Sendable {
    /// The request is paced and not answered yet.
    case awaitingAnswer
    /// Its caller withdrew it after the server decided its answer and before the body began to flow.
    case withdrawnBeforeFlow
    /// Its body flows in this task, recorded as `PacedBody` number `record`.
    case flowing(Task<Void, Never>, record: Int)
}

/// The record of a paced body in the server's state, before it is read out.
struct PacedRecord: Sendable {
    /// The exchange it answered.
    let exchange: ServerExchangeID
    /// The body's size.
    let size: Int
    /// Bytes delivered so far.
    var delivered = 0
    /// Where it stands.
    var flow = PacedFlow.flowing
    /// The server clock when it began.
    let began: Duration
    /// The server clock when it ended.
    var ended: Duration?

    /// The record as tests read it.
    var body: PacedBody {
        PacedBody(exchange: exchange, size: size, delivered: delivered, flow: flow, began: began, ended: ended)
    }
}
