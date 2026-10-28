package import Foundation

/// What the bridge keeps between the agent's frames (agent access 3.3): inbound lines not yet acknowledged, lines the
/// agent asked it to retain, and the answers to write at a drop or when it gives up. It is a value the pump owns, so
/// every rule here is tested without sessions or pipes.
package struct RelayJournal: Sendable {
    /// One inbound line forwarded or held but not yet acknowledged.
    package struct Unacknowledged: Sendable, Hashable {
        /// The line.
        package let seq: LineSequence
        /// Its bytes so far, or none once it outgrew what may be kept.
        package var kept: Kept
        /// Whether its newline (or its abandonment) was seen.
        package var complete: Bool
    }

    /// Whether a line's bytes are kept.
    package enum Kept: Sendable, Hashable {
        /// Every byte of the line so far.
        case bytes(Data)
        /// Too large to keep (or abandoned): forwarded once, never replayable.
        case notKept
    }

    /// One retained line.
    package struct Retained: Sendable, Hashable {
        /// The line.
        package let seq: LineSequence
        /// Its bytes, as the agent sent them back.
        package let bytes: Data
        /// The agent's note.
        package let note: RelayNote?
    }

    /// The bounds.
    private let limits: RelayLimits
    /// Unacknowledged lines in sequence order.
    package private(set) var unacknowledged: [Unacknowledged] = []
    /// Retained lines in sequence order.
    package private(set) var retained: [Retained] = []
    /// Drop answers not yet settled, by line.
    private var dropAnswers: [LineSequence: Data] = [:]
    /// Give-up answers of retained lines, by line.
    private var giveUpAnswers: [LineSequence: Data] = [:]

    /// An empty journal.
    package init(limits: RelayLimits) {
        self.limits = limits
    }

    /// Bytes of unacknowledged lines currently kept.
    package var keptBytes: Int {
        unacknowledged.reduce(0) { total, line in
            if case .bytes(let bytes) = line.kept { total + bytes.count } else { total }
        }
    }

    /// Whether `event` can be journaled without dropping bytes that were never forwarded: while no session exists the
    /// pump waits instead of reading on when this is false.
    package func canHold(_ event: InboundEvent) -> Bool {
        switch event {
        case .chunk(let seq, let bytes):
            let isNew = unacknowledged.last?.seq != seq
            if isNew && unacknowledged.count >= limits.heldLines {
                return false
            }
            return keptBytes + bytes.count <= limits.unacknowledgedBytes
        case .end, .abandoned:
            return unacknowledged.last?.seq == event.seq || unacknowledged.count < limits.heldLines
        }
    }

    /// Journals one inbound event: a new line starts unacknowledged, bytes are kept while the budget allows.
    package mutating func record(_ event: InboundEvent) {
        let seq = event.seq
        if unacknowledged.last?.seq != seq {
            unacknowledged.append(Unacknowledged(seq: seq, kept: .bytes(Data()), complete: false))
        }
        let position = unacknowledged.count - 1
        switch event {
        case .chunk(_, let bytes):
            guard case .bytes(let sofar) = unacknowledged[position].kept else {
                return
            }
            if keptBytes + bytes.count <= limits.unacknowledgedBytes {
                unacknowledged[position].kept = .bytes(sofar + bytes)
            } else {
                unacknowledged[position].kept = .notKept
            }
        case .end:
            unacknowledged[position].complete = true
        case .abandoned:
            unacknowledged[position].kept = .notKept
            unacknowledged[position].complete = true
        }
    }

    /// The agent acknowledged `seq` without asking for anything kept.
    package mutating func acknowledge(_ seq: LineSequence) {
        unacknowledged.removeAll { $0.seq == seq }
    }

    /// The agent asked for `seq` to be retained; refused (and only acknowledged) past the retained bounds.
    package mutating func retain(_ seq: LineSequence, bytes: Data, note: RelayNote?) {
        acknowledge(seq)
        retained.removeAll { $0.seq == seq }
        let total = retained.reduce(0) { $0 + $1.bytes.count }
        guard retained.count < limits.retainedLines, total + bytes.count <= limits.retainedBytes else {
            return
        }
        retained.append(Retained(seq: seq, bytes: bytes, note: note))
        retained.sort { $0.seq < $1.seq }
    }

    /// The agent released retained line `seq`.
    package mutating func release(_ seq: LineSequence) {
        retained.removeAll { $0.seq == seq }
        giveUpAnswers[seq] = nil
    }

    /// The agent gave the drop answer of request `seq`, which is also its acknowledgement.
    package mutating func storeDropAnswer(_ seq: LineSequence, bytes: Data) {
        acknowledge(seq)
        dropAnswers[seq] = bytes
    }

    /// The agent gave the give-up answer of retained request `seq`.
    package mutating func storeGiveUpAnswer(_ seq: LineSequence, bytes: Data) {
        giveUpAnswers[seq] = bytes
    }

    /// Request `seq` was answered.
    package mutating func settle(_ seq: LineSequence) {
        dropAnswers[seq] = nil
    }

    /// The drop answers to write now, in sequence order; each is written at most once, so they are removed.
    package mutating func takeDropAnswers() -> [Data] {
        let answers = dropAnswers.sorted { $0.key < $1.key }.map(\.value)
        dropAnswers = [:]
        return answers
    }

    /// The give-up answers of the retained lines, in sequence order, removed as they are taken.
    package mutating func takeGiveUpAnswers() -> [Data] {
        let answers = retained.compactMap { giveUpAnswers[$0.seq] }
        giveUpAnswers = [:]
        return answers
    }

    /// Whether an unacknowledged line was forwarded without its bytes kept, so it can be neither answered nor
    /// replayed after a drop (3.3 step 3).
    package var holdsALineItCannotReplay: Bool {
        unacknowledged.contains { $0.kept == .notKept }
    }

    /// The frames that rebuild a resumed session after its hello: every retained line as a replay, then every
    /// unacknowledged line as an ordinary line under its own number, in chunks.
    package func resumeFrames() -> [BridgeFrame] {
        var frames = retained.map { BridgeFrame.replay(seq: $0.seq, bytes: $0.bytes, note: $0.note) }
        for line in unacknowledged {
            guard case .bytes(let bytes) = line.kept else {
                continue
            }
            var offset = bytes.startIndex
            while offset < bytes.endIndex {
                let end = bytes.index(offset, offsetBy: limits.chunkBytes, limitedBy: bytes.endIndex) ?? bytes.endIndex
                frames.append(.lineChunk(seq: line.seq, bytes: Data(bytes[offset..<end])))
                offset = end
            }
            if line.complete {
                frames.append(.lineEnd(seq: line.seq))
            }
        }
        return frames
    }
}
