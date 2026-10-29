import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// AA-T1's over-long line through the shipped splitter (agent access 3.2 step 3, 3.7): the bridge abandons a line
    /// once when it passes the inbound bound, swallows the rest of it up to its newline across later reads, and never
    /// ends it, so the agent answers it exactly once (its abandonment) and the next line starts clean.
    @Suite struct LineSplitterTests {
        /// A line that passes the bound in its second read is abandoned once; its third read and its newline produce
        /// nothing, and the next line is chunked and ended under the next number.
        @Test func overLongLineIsAbandonedOnceAndItsNewlineEndsNothing() {
            // Arrange
            let limits = RelayLimits(
                chunkBytes: 4, inboundLineBytes: 10, retainedLines: 4, retainedBytes: 64, unacknowledgedBytes: 64, heldLines: 4,
                reconnectWindow: .seconds(30), reconnectPause: .milliseconds(250))
            var splitter = LineSplitter(limits: limits)

            // Act
            let first = splitter.consume(bytes("abcdefgh"))
            let second = splitter.consume(bytes("ijklmnop"))
            let third = splitter.consume(bytes("qr\nok\n"))

            // Assert
            let one = LineSequence(1)
            let two = LineSequence(2)
            #expect(first == [.chunk(seq: one, bytes: bytes("abcd")), .chunk(seq: one, bytes: bytes("efgh"))])
            #expect(second == [.abandoned(seq: one)])
            #expect(third == [.chunk(seq: two, bytes: bytes("ok")), .end(seq: two)])
        }

        /// A line exactly at the bound is kept whole and ended; one byte more is abandoned, also when the bound is
        /// passed inside a single read that also holds the newline.
        @Test func lineAtTheBoundIsKeptAndOneByteMoreIsAbandoned() {
            // Arrange
            let limits = RelayLimits(
                chunkBytes: 4, inboundLineBytes: 10, retainedLines: 4, retainedBytes: 64, unacknowledgedBytes: 64, heldLines: 4,
                reconnectWindow: .seconds(30), reconnectPause: .milliseconds(250))
            var splitter = LineSplitter(limits: limits)

            // Act
            let events = splitter.consume(bytes("0123456789\n0123456789X\nz\n"))

            // Assert
            let one = LineSequence(1)
            #expect(events == [
                .chunk(seq: one, bytes: bytes("0123")), .chunk(seq: one, bytes: bytes("4567")), .chunk(seq: one, bytes: bytes("89")),
                .end(seq: one), .abandoned(seq: LineSequence(2)), .chunk(seq: LineSequence(3), bytes: bytes("z")),
                .end(seq: LineSequence(3)),
            ])
        }
    }
}
