@testable import FabricCallMedia
import FabricCore
import Foundation
import FabricTestTime
import FabricVoIP
import Testing

/// Keypad tones on their way to WebRTC (`TonePacer`): each pressed tone is handed over exactly once, in the order
/// pressed, whatever WebRTC's own thread does between two calls into it. The order that doubled a tone in the calls
/// suite ("1#5*0" pressed, "1##5*" heard) is forced here: a stand-in for WebRTC's buffer whose thread takes the next
/// tone right after every read of what the buffer holds, before the pacer's next call. Time is a manual clock.
@MainActor
@Suite struct TonePacerTests {
    /// WebRTC's DTMF buffer as its native sender keeps it: `insertDtmf` replaces the buffer, and its thread takes tones
    /// out of the front and plays them.
    @MainActor
    final class RacingBuffer: ToneBuffer {
        /// The tones the buffer holds.
        var held = ""
        /// The tones played, in order.
        var played = ""
        /// Whether WebRTC's thread takes a tone right after each read of the buffer: the race.
        var takesAfterEveryRead = true
        /// Whether the audio carries tones.
        var canInsertDtmf = true
        /// Whether WebRTC accepts an insert.
        var acceptsInsert = true
        /// Every insert, as handed.
        var inserts: [String] = []

        func remainingTones() -> String {
            let read = held
            if takesAfterEveryRead {
                takeOne()
            }
            return read
        }

        func insertDtmf(_ tones: String, duration: TimeInterval, interToneGap: TimeInterval) -> Bool {
            guard acceptsInsert else {
                return false
            }
            inserts.append(tones)
            held = tones
            return true
        }

        /// WebRTC's thread starts the next tone.
        func takeOne() {
            guard let next = held.first else {
                return
            }
            held.removeFirst()
            played.append(next)
        }

        /// WebRTC plays out what it holds.
        func playOut() {
            while !held.isEmpty {
                takeOne()
            }
        }
    }

    /// A pacer over `buffer` on `time`.
    private func makePacer(_ buffer: RacingBuffer, _ time: ManualTimeSource) -> TonePacer {
        let pacer = TonePacer(session: MediaSessionID(1), time: time.timeSource)
        pacer.buffer = { buffer }
        return pacer
    }

    /// Five tones pressed at once, with WebRTC taking a tone between every read and the next call, are each played
    /// exactly once in the order pressed; every insert hands WebRTC one tone, into an empty buffer.
    @Test func everyToneIsPlayedOnceInTheOrderPressedWhateverWebRTCTakesBetweenCalls() async {
        // Arrange
        let time = ManualTimeSource()
        let buffer = RacingBuffer()
        let pacer = makePacer(buffer, time)

        // Act
        for tone in [DialTone.one, .pound, .five, .star, .zero] {
            pacer.send(tone)
        }
        await time.advance(by: .seconds(2))
        buffer.playOut()

        // Assert
        #expect(buffer.played == "1#5*0")
        #expect(buffer.inserts == ["1", "#", "5", "*", "0"])
        #expect(pacer.waiting.isEmpty && pacer.givenUp.isEmpty)
    }

    /// Tones pressed one at a time while WebRTC still plays the earlier ones keep their order too.
    @Test func tonesPressedWhileOthersPlayKeepTheirOrder() async {
        // Arrange
        let time = ManualTimeSource()
        let buffer = RacingBuffer()
        let pacer = makePacer(buffer, time)

        // Act
        for tone in [DialTone.nine, .eight, .seven, .six] {
            pacer.send(tone)
            await time.advance(by: .milliseconds(30))
        }
        await time.advance(by: .seconds(2))
        buffer.playOut()

        // Assert
        #expect(buffer.played == "9876")
        #expect(buffer.inserts.allSatisfy { $0.count == 1 })
    }

    /// A buffer WebRTC never empties holds the waiting tones back, and after `patience` they are given up, all of
    /// them: nothing replaces what WebRTC holds.
    @Test func tonesWebRTCNeverTakesAreGivenUpAfterThePatience() async {
        // Arrange
        let time = ManualTimeSource()
        let buffer = RacingBuffer()
        buffer.takesAfterEveryRead = false
        buffer.held = "3"
        let pacer = makePacer(buffer, time)

        // Act
        pacer.send(.one)
        pacer.send(.two)
        await time.advance(by: .milliseconds(1900))
        let before = pacer.waiting
        await time.advance(by: .milliseconds(200))

        // Assert
        #expect(before == [.one, .two])
        #expect(pacer.waiting.isEmpty)
        #expect(pacer.givenUp == [.one, .two])
        #expect(buffer.inserts.isEmpty)
    }

    /// When the audio carries no tones, or WebRTC refuses one, the waiting tones are given up at once.
    @Test(arguments: [false, true])
    func refusedTonesAreGivenUp(audioCarriesTones: Bool) async {
        // Arrange
        let time = ManualTimeSource()
        let buffer = RacingBuffer()
        buffer.canInsertDtmf = audioCarriesTones
        buffer.acceptsInsert = false
        let pacer = makePacer(buffer, time)

        // Act
        pacer.send(.one)
        pacer.send(.two)
        await time.settle()

        // Assert
        #expect(pacer.givenUp == [.one, .two])
        #expect(pacer.handed.isEmpty)
        #expect(buffer.played.isEmpty)
    }

    /// Ending the media gives the waiting tones up and stops the loop.
    @Test func stoppingGivesTheWaitingTonesUp() async {
        // Arrange
        let time = ManualTimeSource()
        let buffer = RacingBuffer()
        let pacer = makePacer(buffer, time)

        // Act
        pacer.send(.one)
        pacer.send(.two)
        await time.settle()
        pacer.stop()
        await time.advance(by: .seconds(1))

        // Assert
        #expect(pacer.handed == [.one])
        #expect(pacer.givenUp == [.two])
        #expect(buffer.inserts == ["1"])
    }
}
