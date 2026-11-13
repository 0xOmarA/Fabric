import FabricCore
import FabricVoIP
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// A call media failure reaches a log line as its case (requirement 8, "Logging"; backbone 7.2): WebRTC's message can
/// quote the other side's session description, whose candidates carry network addresses, and never appears in clear.
struct CallMediaFailureLogTests {
    /// A failed negotiation whose engine message quotes a candidate line logs `negotiationFailed(EngineMessage)`, as the
    /// call sites write it (`a call change was undone: \(cases: failure)`): the public text holds neither the address nor
    /// the candidate.
    @Test func negotiationFailureLogsItsCaseAndNoSessionDescription() async {
        // Arrange
        let message = "Failed to set remote answer sdp: a=candidate:1 1 udp 2130706431 203.0.113.77 54400 typ host planted-sdp-3V"
        let failure = CallMediaFailure.negotiationFailed(EngineMessage(message))

        // Act
        let lines = await LogTap.listen { tap in
            Log.voip.notice("a call change was undone: \(cases: failure)")
            return tap.records.filter { $0.category == .voip && $0.text.hasPrefix("a call change was undone: negotiationFailed") }
        }

        // Assert
        #expect(lines.map(\.publicText) == ["a call change was undone: negotiationFailed(EngineMessage)"])
    }
}
#endif
