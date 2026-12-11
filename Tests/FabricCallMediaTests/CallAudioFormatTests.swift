import AVFoundation
@testable import FabricCallMedia
import FabricWebRTCAudio
import Testing

@Suite struct CallAudioFormatTests {
    @Test func stale192kHzPlayoutAt48kHzReproducesQuarterSpeed() throws {
        let source = try Self.clientFormat()
        let tone = SilentAudioDevice.tone(from: 0, count: Int(source.sampleRate))
        let oldOutput = try Self.playout(tone, from: source, at: 192_000)
        let newOutput = try Self.playout(tone, from: source, at: 48_000)

        let stale = Self.measure(oldOutput, hardwareRate: 48_000)
        let current = Self.measure(newOutput, hardwareRate: 48_000)
        #expect(abs(stale.seconds - 4) < 0.01)
        #expect(abs(stale.pitch - 110) < 1)
        #expect(abs(current.seconds - 1) < 0.01)
        #expect(abs(current.pitch - 440) < 2)
    }

    @Test(arguments: [8_000.0, 16_000, 24_000, 44_100, 48_000, 96_000, 192_000])
    func fixedClientFormatRetainsPitchAndDurationAcrossOutputRates(hardwareRate: Double) throws {
        let client = try Self.clientFormat()
        #expect(client.commonFormat == .pcmFormatInt16)
        #expect(client.sampleRate == 48_000)
        #expect(client.channelCount == 1)
        let tone = SilentAudioDevice.tone(from: 0, count: Int(client.sampleRate))
        let output = try Self.playout(tone, from: client, at: hardwareRate)
        let measured = Self.measure(output, hardwareRate: hardwareRate)
        #expect(abs(measured.seconds - 1) < 0.01)
        #expect(abs(measured.pitch - 440) < 2)
    }

    private static func clientFormat() throws -> AVAudioFormat {
        var pcm = FabricCallAudioFormat()
        let format = unsafe AVAudioFormat(streamDescription: &pcm)
        return try #require(format)
    }

    /// Core Audio's offline converter, with the same client PCM layout the call audio unit supplies.
    private static func playout(_ samples: [Int16], from client: AVAudioFormat, at rate: Double) throws -> [Int16] {
        let hardware = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: client, frameCapacity: AVAudioFrameCount(samples.count)))
        guard let inputData = unsafe input.int16ChannelData else {
            Issue.record("Core Audio provided no input channel")
            return []
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() {
            unsafe inputData[0][index] = sample
        }
        let converter = try #require(AVAudioConverter(from: client, to: hardware))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: hardware, frameCapacity: AVAudioFrameCount(rate * 2)))
        var sent = false
        var error: NSError?
        _ = unsafe converter.convert(to: output, error: &error) { _, status in
            guard !sent else {
                unsafe status.pointee = .endOfStream
                return nil
            }
            sent = true
            unsafe status.pointee = .haveData
            return input
        }
        if let error {
            throw error
        }
        guard let channels = unsafe output.int16ChannelData else {
            Issue.record("Core Audio provided no output channel")
            return []
        }
        return (0..<Int(output.frameLength)).map { unsafe channels[0][$0 * 2] }
    }

    private static func measure(_ samples: [Int16], hardwareRate: Double) -> (seconds: Double, pitch: Double) {
        let seconds = Double(samples.count) / hardwareRate
        let cycles = zip(samples, samples.dropFirst()).count { $0 <= 0 && $1 > 0 }
        return (seconds, Double(cycles) / seconds)
    }
}
