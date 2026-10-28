import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// AA-T18: the pump forwards bytes unchanged, keeps only what the agent asks for, writes drop answers at the drop,
    /// replays after a reconnect and never writes past a cut reply (agent access 3.2, 3.3).
    @Suite struct RelayPumpTests {
        /// Random bytes cut into random reads reach the agent as the same lines, and the agent's random lines, whole
        /// or chunked, reach stdout byte for byte. The shipped byte bounds divided by 1024 (`RelayLimits.standard`'s
        /// 256 KiB chunks become 256 bytes, the 5 MiB line bound 5 KiB, the 256 KiB unacknowledged budget 256 bytes)
        /// keep every edge the shipped sizes cross, and the data is sized in chunks of those bounds: lines of up to
        /// 2.75 chunks, reads of up to 1.5 chunks that split lines and chunks anywhere, lines past the unacknowledged
        /// budget, and replies cut off the chunk grid, in a few kilobytes instead of 14 MB. Built from the shipped value,
        /// so a change to it changes what this test checks; `shippedRelayLimitsAreTheAgentAccessBounds` pins the value.
        @Test func relayPumpForwardsBytesUnchanged() async throws {
            // Arrange
            let limits = RelayLimits.standard.bytesDivided(by: 1024)
            let chunk = limits.chunkBytes
            var random = SeededRandom(seed: 0x5EED)
            let lines = (0..<40).map { _ in
                Data((0..<Int.random(in: 0..<(chunk * 11 / 4), using: &random)).map { _ in random.byteExceptNewline() })
            }
            var stdin = Data()
            for line in lines {
                stdin.append(line)
                stdin.append(0x0A)
            }
            let replies = (0..<20).map { _ in
                Data((0..<Int.random(in: 1..<(chunk * 5 / 4), using: &random)).map { _ in random.byteExceptNewline() })
            }
            let session = FakeSession()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(session)]), terminal, limits: limits)
            var sent = session.sent.makeAsyncIterator()
            var written = terminal.events.makeAsyncIterator()
            let expectedOutput = replies.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }

            // Act
            async let exit = pump.run()
            var offset = 0
            while offset < stdin.count {
                let end = min(stdin.count, offset + Int.random(in: 1...(chunk * 3 / 2), using: &random))
                terminal.type(stdin[offset..<end])
                offset = end
            }
            let frames = await sentUntil(&sent) { $0 == .lineEnd(seq: LineSequence(UInt64(lines.count))) }
            for (index, reply) in replies.enumerated() {
                if index.isMultiple(of: 2) {
                    session.push(.line(bytes: reply, settles: nil))
                } else {
                    var cut = reply.startIndex
                    while cut < reply.endIndex {
                        let end = reply.index(cut, offsetBy: chunk * 2 / 7, limitedBy: reply.endIndex) ?? reply.endIndex
                        session.push(.lineChunk(bytes: reply[cut..<end]))
                        cut = end
                    }
                    session.push(.lineEnd(settles: nil))
                }
            }
            await outputLinesReach(terminal, &written, lines: replies.count)
            terminal.endInput()
            let status = await exit

            // Assert
            let received = reassembledLines(frames)
            #expect(received.count == lines.count)
            for (index, line) in lines.enumerated() {
                #expect(received[LineSequence(UInt64(index + 1))] == line, "line \(index + 1)")
            }
            #expect(frames.allSatisfy { frame in
                if case .lineChunk(_, let bytes) = frame { bytes.count <= limits.chunkBytes } else { true }
            })
            #expect(frames.first == .hello(BridgeHello(mode: .standard, parent: 4242, relay: testRelay, resumed: false)))
            #expect(terminal.output == expectedOutput)
            #expect(terminal.notices.isEmpty)
            #expect(status == .finished)
            #expect(session.wasClosed)
        }

        /// At a drop the pump writes every unsettled drop answer once, before any new session exists, and writes none
        /// of them again at a later drop; a request answered by a line that settles it, or settled after a cancel,
        /// gets none, so no id is answered twice.
        @Test func dropAnswersAreWrittenOnceAtTheDropForUnsettledRequestsOnly() async throws {
            // Arrange
            let first = FakeSession()
            let second = FakeSession()
            let gate = Gate()
            let terminal = FakeTerminal()
            let upstream = ScriptedUpstream([.session(first), .wait(gate), .session(second)])
            let pump = makePump(upstream, terminal)
            var sentFirst = first.sent.makeAsyncIterator()
            var sentSecond = second.sent.makeAsyncIterator()
            var written = terminal.events.makeAsyncIterator()
            let answers = (1...3).map { bytes(#"{"jsonrpc":"2.0","id":\#($0),"error":{"code":-31004}}"#) }

            // Act
            async let exit = pump.run()
            terminal.type(bytes("{\"id\":1}\n{\"id\":2}\n{\"id\":3}\n"))
            _ = await sentUntil(&sentFirst) { $0 == .lineEnd(seq: LineSequence(3)) }
            for (index, answer) in answers.enumerated() {
                first.push(.onDrop(seq: LineSequence(UInt64(index + 1)), bytes: answer))
            }
            first.push(.line(bytes: bytes(#"{"jsonrpc":"2.0","id":2,"result":{}}"#), settles: LineSequence(2)))
            first.push(.settled(seq: LineSequence(3)))
            first.drop()
            let expectedAtDrop = bytes(#"{"jsonrpc":"2.0","id":2,"result":{}}"#) + Data([0x0A]) + answers[0] + Data([0x0A])
            await outputReaches(terminal, &written, count: expectedAtDrop.count)
            let outputBeforeReconnect = terminal.output
            gate.open()
            _ = await nextSent(&sentSecond, count: 1)
            second.drop()
            let outputAfterSecondDrop = await afterAGiveUp(terminal, &written)
            let status = await exit

            // Assert
            #expect(outputBeforeReconnect == expectedAtDrop)
            #expect(outputAfterSecondDrop == expectedAtDrop)
            #expect(status == .unavailable)
            #expect(terminal.notices == [.agentGone])
        }

        /// Retained lines are replayed in order with their notes, then every line never acknowledged is sent again
        /// under its own number, and only then do lines typed while no agent existed flow.
        @Test func resumedSessionReplaysRetainedThenUnacknowledgedThenHeldLines() async throws {
            // Arrange
            let first = FakeSession()
            let second = FakeSession()
            let gate = Gate()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(first), .wait(gate), .session(second)]), terminal)
            var sentFirst = first.sent.makeAsyncIterator()
            var sentSecond = second.sent.makeAsyncIterator()
            let noteA = try RelayNote(bytes: Data([20]))
            let noteB = try RelayNote(bytes: Data([7]))

            // Act
            async let exit = pump.run()
            terminal.type(bytes("init\nlisten-a\nlisten-b\ncall\n"))
            _ = await sentUntil(&sentFirst) { $0 == .lineEnd(seq: LineSequence(4)) }
            first.push(.retain(seq: LineSequence(3), bytes: bytes("listen-b"), note: noteB))
            first.push(.retain(seq: LineSequence(1), bytes: bytes("init"), note: nil))
            first.push(.retain(seq: LineSequence(2), bytes: bytes("listen-a"), note: noteA))
            first.push(.release(seq: LineSequence(3)))
            first.drop()
            terminal.type(bytes("held\n"))
            gate.open()
            let resumed = await sentUntil(&sentSecond) { $0 == .lineEnd(seq: LineSequence(5)) }
            terminal.endInput()
            let status = await exit

            // Assert
            #expect(resumed == [
                .hello(BridgeHello(mode: .standard, parent: 4242, relay: testRelay, resumed: true)),
                .replay(seq: LineSequence(1), bytes: bytes("init"), note: nil),
                .replay(seq: LineSequence(2), bytes: bytes("listen-a"), note: noteA),
                .lineChunk(seq: LineSequence(4), bytes: bytes("call")),
                .lineEnd(seq: LineSequence(4)),
                .lineChunk(seq: LineSequence(5), bytes: bytes("held")),
                .lineEnd(seq: LineSequence(5)),
            ])
            #expect(status == .finished)
        }

        /// A retained listen request gets no drop answer, and its give-up answer is written only when the bridge exits
        /// without a new session; a reconnect in between writes nothing for it.
        @Test func retainedRequestIsAnsweredOnlyWhenTheBridgeGivesUp() async throws {
            // Arrange
            let first = FakeSession()
            let second = FakeSession()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(first), .unavailable, .session(second)]), terminal)
            var sentFirst = first.sent.makeAsyncIterator()
            var sentSecond = second.sent.makeAsyncIterator()
            var written = terminal.events.makeAsyncIterator()
            let giveUp = bytes(#"{"jsonrpc":"2.0","id":"l","error":{"code":-31004}}"#)

            // Act
            async let exit = pump.run()
            terminal.type(bytes("listen\n"))
            _ = await sentUntil(&sentFirst) { $0 == .lineEnd(seq: LineSequence(1)) }
            first.push(.retain(seq: LineSequence(1), bytes: bytes("listen"), note: nil))
            first.push(.onGiveUp(seq: LineSequence(1), bytes: giveUp))
            first.drop()
            let resumed = await nextSent(&sentSecond, count: 2)
            let outputAfterReconnect = terminal.output
            second.push(.onGiveUp(seq: LineSequence(1), bytes: giveUp))
            second.drop()
            let outputAtGiveUp = await afterAGiveUp(terminal, &written)
            let status = await exit

            // Assert
            #expect(resumed.last == .replay(seq: LineSequence(1), bytes: bytes("listen"), note: nil))
            #expect(outputAfterReconnect.isEmpty)
            #expect(outputAtGiveUp == giveUp + Data([0x0A]))
            #expect(status == .unavailable)
        }

        /// A drop while an outbound line is half written leaves stdout ending in that partial line: no drop answer,
        /// nothing at all, follows it, the fixed line goes to stderr and the bridge exits 69.
        @Test func dropDuringAPartialReplyWritesNothingMoreToStdout() async throws {
            // Arrange
            let session = FakeSession()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(session)]), terminal)
            var sent = session.sent.makeAsyncIterator()
            var written = terminal.events.makeAsyncIterator()

            // Act
            async let exit = pump.run()
            terminal.type(bytes("read\n"))
            _ = await sentUntil(&sent) { $0 == .lineEnd(seq: LineSequence(1)) }
            session.push(.onDrop(seq: LineSequence(1), bytes: bytes("drop-answer")))
            session.push(.lineChunk(bytes: bytes("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"blob\":\"AAAA")))
            await outputReaches(terminal, &written, count: 10)
            session.drop()
            let status = await exit

            // Assert
            #expect(terminal.output == bytes("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"blob\":\"AAAA"))
            #expect(terminal.notices == [.replyCut])
            #expect(status == .unavailable)
            #expect(status.status == 69)
        }

        /// A line too large to keep that is still unacknowledged at a drop can be neither answered nor replayed, so the
        /// bridge writes its drop answers and exits with its fixed line; an acknowledged one would not stop it.
        @Test func unacknowledgedLineTooLargeToKeepEndsTheBridgeAfterTheDropAnswers() async throws {
            // Arrange
            let limits = RelayLimits(
                chunkBytes: 8, inboundLineBytes: 1024, retainedLines: 4, retainedBytes: 64, unacknowledgedBytes: 16,
                heldLines: 4, reconnectWindow: .seconds(30), reconnectPause: .milliseconds(250))
            let session = FakeSession()
            let spare = FakeSession()
            let terminal = FakeTerminal()
            let upstream = ScriptedUpstream([.session(session), .session(spare)])
            let pump = makePump(upstream, terminal, limits: limits)
            var sent = session.sent.makeAsyncIterator()

            // Act
            async let exit = pump.run()
            terminal.type(bytes("small\n" + String(repeating: "x", count: 40) + "\n"))
            _ = await sentUntil(&sent) { $0 == .lineEnd(seq: LineSequence(2)) }
            session.push(.onDrop(seq: LineSequence(1), bytes: bytes("answer-1")))
            session.drop()
            let status = await exit

            // Assert
            #expect(terminal.output == bytes("answer-1\n"))
            #expect(terminal.notices == [.requestCut])
            #expect(status == .unavailable)
            #expect(upstream.lookups == 1)
        }

        /// The agent's close writes the reason's fixed line and ends the bridge with 69; stdin's end ends it with 0.
        @Test func agentCloseWritesItsFixedLineAndStdinEndFinishes() async throws {
            // Arrange
            let closing = FakeSession()
            let quiet = FakeSession()
            let closingTerminal = FakeTerminal()
            let quietTerminal = FakeTerminal()
            let closingPump = makePump(ScriptedUpstream([.session(closing)]), closingTerminal)
            let quietPump = makePump(ScriptedUpstream([.session(quiet)]), quietTerminal)

            // Act
            async let closedExit = closingPump.run()
            async let quietExit = quietPump.run()
            closing.push(.close(.lineTooLong))
            quietTerminal.endInput()
            let closed = await closedExit
            let finished = await quietExit

            // Assert
            #expect(closed == .unavailable)
            #expect(closingTerminal.notices == [.lineTooLong])
            #expect(finished == .finished)
            #expect(quietTerminal.notices.isEmpty)
            #expect(quiet.wasClosed)
        }

        /// No agent at the first lookup, or one failing the requirement, writes its fixed line and exits 69.
        @Test func firstLookupFailuresWriteTheirFixedLines() async throws {
            // Arrange
            let missingTerminal = FakeTerminal()
            let impostorTerminal = FakeTerminal()
            let missing = makePump(ScriptedUpstream([.unavailable]), missingTerminal)
            let impostor = makePump(ScriptedUpstream([.unverified]), impostorTerminal)

            // Act
            let missingExit = await missing.run()
            let impostorExit = await impostor.run()

            // Assert
            #expect(missingExit == .unavailable)
            #expect(missingTerminal.notices == [.unavailable])
            #expect(impostorExit == .unavailable)
            #expect(impostorTerminal.notices == [.unverified])
            #expect(missingTerminal.output.isEmpty && impostorTerminal.output.isEmpty)
        }

        /// Waits until the pump gave up (its fixed line appeared) and answers stdout at that moment.
        private func afterAGiveUp(_ terminal: FakeTerminal, _ iterator: inout AsyncStream<TerminalEvent>.Iterator) async -> Data {
            while !terminal.notices.contains(.agentGone), await iterator.next(isolation: #isolation) != nil {}
            return terminal.output
        }
    }
}

/// A small deterministic generator (SplitMix64), so a failing corpus can be reproduced from its seed.
struct SeededRandom: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from a seed.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// A random byte that is not a newline.
    mutating func byteExceptNewline() -> UInt8 {
        let byte = UInt8.random(in: .min ... .max, using: &self)
        return byte == 0x0A ? 0x0B : byte
    }
}
