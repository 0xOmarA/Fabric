import FabricMCPRelay
import Testing

extension FabricMCPRelaySuite {
    /// The shipped relay bounds are the ones agent access 3.2, 3.3 and 12.2 define, so tests that scale them down for
    /// speed still check the sizes the bridge ships with.
    @Suite struct RelayLimitsTests {
        /// `RelayLimits.standard` holds 256 KiB chunks, the 5 MiB inbound line bound, 40 lines and 256 KiB retained,
        /// 256 KiB unacknowledged, 64 held lines and the 30-second reconnect window with a lookup every 250 ms; a
        /// changed shipped value fails here even where a scaled test still passes.
        @Test func shippedRelayLimitsAreTheAgentAccessBounds() {
            // Arrange
            let shipped = RelayLimits.standard

            // Act
            let scaled = shipped.bytesDivided(by: 1024)

            // Assert
            #expect(shipped.chunkBytes == 256 * 1024)
            #expect(shipped.inboundLineBytes == 5 * 1024 * 1024)
            #expect(shipped.retainedLines == 40)
            #expect(shipped.retainedBytes == 256 * 1024)
            #expect(shipped.unacknowledgedBytes == 256 * 1024)
            #expect(shipped.heldLines == 64)
            #expect(shipped.reconnectWindow == .seconds(30))
            #expect(shipped.reconnectPause == .milliseconds(250))
            #expect(scaled == RelayLimits(
                chunkBytes: 256, inboundLineBytes: 5 * 1024, retainedLines: 40, retainedBytes: 256, unacknowledgedBytes: 256,
                heldLines: 64, reconnectWindow: .seconds(30), reconnectPause: .milliseconds(250)))
        }
    }
}

extension RelayLimits {
    /// These bounds with every byte size divided by `divisor` and the counts and durations kept, so a test moves
    /// kilobytes across the same chunk and bound edges the shipped sizes put megabytes across.
    func bytesDivided(by divisor: Int) -> RelayLimits {
        RelayLimits(
            chunkBytes: chunkBytes / divisor, inboundLineBytes: inboundLineBytes / divisor, retainedLines: retainedLines,
            retainedBytes: retainedBytes / divisor, unacknowledgedBytes: unacknowledgedBytes / divisor, heldLines: heldLines,
            reconnectWindow: reconnectWindow, reconnectPause: reconnectPause)
    }
}
