import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// The 30-second window of agent access 3.3 holds even when a lookup is never answered (a registered service whose
    /// agent never checks in on `<id>.mcp`): every lookup is raced against the window's end, the first one included
    /// (CR-W12-67).
    @Suite struct LookupWindowTests {
        /// A first lookup that never answers ends the bridge with the unavailable line and 69 when the window ends,
        /// with nothing on stdout, and not a moment of virtual time before.
        @Test func firstLookupThatNeverAnswersEndsTheBridgeWhenTheWindowEnds() async throws {
            // Arrange
            let entered = Gate()
            let clock = VirtualClock()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.hang(entered: entered)]), terminal, clock: clock)

            // Act
            async let exit = pump.run()
            await entered.passed()
            clock.advance(by: .seconds(29))
            let noticesBeforeTheEnd = terminal.notices
            clock.advance(by: .seconds(1))
            let status = await exit

            // Assert
            #expect(noticesBeforeTheEnd.isEmpty)
            #expect(status == .unavailable)
            #expect(status.status == 69)
            #expect(terminal.notices == [.unavailable])
            #expect(terminal.output.isEmpty)
        }

        /// After a drop, a lookup that never answers still ends at the window's end: the retained listen request's
        /// give-up answer is written, then the fixed line, and the bridge exits 69.
        @Test func reconnectLookupThatNeverAnswersGivesUpAtTheWindowsEnd() async throws {
            // Arrange
            let entered = Gate()
            let clock = VirtualClock()
            let first = FakeSession()
            let terminal = FakeTerminal()
            let upstream = ScriptedUpstream([.session(first), .hang(entered: entered)])
            let pump = makePump(upstream, terminal, clock: clock)
            var sent = first.sent.makeAsyncIterator()
            let giveUp = bytes(#"{"jsonrpc":"2.0","id":"l","error":{"code":-31004}}"#)

            // Act
            async let exit = pump.run()
            terminal.type(bytes("listen\n"))
            _ = await sentUntil(&sent) { $0 == .lineEnd(seq: LineSequence(1)) }
            first.push(.retain(seq: LineSequence(1), bytes: bytes("listen"), note: nil))
            first.push(.onGiveUp(seq: LineSequence(1), bytes: giveUp))
            first.drop()
            await entered.passed()
            let outputWhileLookingUp = terminal.output
            clock.advance(by: .seconds(30))
            let status = await exit

            // Assert
            #expect(outputWhileLookingUp.isEmpty)
            #expect(status == .unavailable)
            #expect(terminal.output == giveUp + Data([0x0A]))
            #expect(terminal.notices == [.agentGone])
            #expect(upstream.lookups == 2)
        }
    }
}
