package import Foundation

/// One step of an inbound line as the splitter cuts stdin (agent access 3.2 step 3).
package enum InboundEvent: Sendable, Hashable {
    /// Bytes of line `seq`, at most one chunk.
    case chunk(seq: LineSequence, bytes: Data)
    /// The newline of line `seq`.
    case end(seq: LineSequence)
    /// Line `seq` passed the inbound bound; its rest up to the newline is discarded and no `end` follows.
    case abandoned(seq: LineSequence)

    /// The line the event belongs to.
    package var seq: LineSequence {
        switch self {
        case .chunk(let seq, _), .end(let seq), .abandoned(let seq): seq
        }
    }
}

/// Cuts stdin bytes into numbered lines without ever holding a whole line: each read becomes chunks of at most
/// `chunkBytes`, a newline ends the line, and a line longer than `inboundLineBytes` is abandoned once and swallowed up
/// to its newline. Bytes are never inspected except for the newline byte.
package struct LineSplitter: Sendable {
    /// The bounds.
    private let limits: RelayLimits
    /// The line the next bytes belong to.
    private var current = LineSequence(1)
    /// Bytes of the current line seen so far.
    private var length = 0
    /// Whether the current line was abandoned and is being swallowed.
    private var swallowing = false

    /// A splitter whose first line is number 1.
    package init(limits: RelayLimits) {
        self.limits = limits
    }

    /// The events of one read, in order.
    package mutating func consume(_ bytes: Data) -> [InboundEvent] {
        var events: [InboundEvent] = []
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let newline = bytes[start...].firstIndex(of: 0x0A)
            let stop = newline ?? bytes.endIndex
            appendPart(bytes[start..<stop], into: &events)
            guard let newline else {
                break
            }
            if !swallowing {
                events.append(.end(seq: current))
            }
            current = current.next
            length = 0
            swallowing = false
            start = bytes.index(after: newline)
        }
        return events
    }

    /// Adds the bytes of the current line between two newlines (or a read's edge), in chunks.
    private mutating func appendPart(_ part: Data, into events: inout [InboundEvent]) {
        guard !swallowing, !part.isEmpty else {
            return
        }
        guard length + part.count <= limits.inboundLineBytes else {
            swallowing = true
            events.append(.abandoned(seq: current))
            return
        }
        length += part.count
        var offset = part.startIndex
        while offset < part.endIndex {
            let end = part.index(offset, offsetBy: limits.chunkBytes, limitedBy: part.endIndex) ?? part.endIndex
            events.append(.chunk(seq: current, bytes: Data(part[offset..<end])))
            offset = end
        }
    }
}
