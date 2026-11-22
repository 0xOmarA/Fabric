import FabricPresentation
import FabricTestScratchTesting
import Testing

/// A voice message is told from an audio file by its own event (C-417): the `org.matrix.msc3245.voice` marker and the
/// waveform of `org.matrix.msc1767.audio`, scaled to 0...1. An uploaded audio file carries no voice clip.
@MainActor
@Suite(.scratchDirectory)
struct VoiceClipTimelineTests {
    /// A recorded note carries its waveform; an uploaded .m4a does not count as one.
    @Test(arguments: [(VoiceClipFixtures.voiceNote, true), (VoiceClipFixtures.audioFile, false)])
    func aVoiceNoteCarriesItsWaveformAndAnAudioFileDoesNot(_ content: String, _ isVoice: Bool) async throws {
        // Arrange
        let store = try await MediaCaptionTests.store(content)

        // Act
        let media = await MediaCaptionTests.media(in: store)

        // Assert
        #expect(media?.kind == .audio)
        #expect((media?.voice != nil) == isVoice)
        if isVoice {
            #expect(media?.voice?.waveform == [0, 0.5, 1, 1])
        }
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum VoiceClipFixtures {
    /// A four-second note with a waveform whose last level is above the scale and one level mistyped.
    static let voiceNote = #"{"msgtype":"m.audio","body":"Voice message","url":"mxc://example.org/note","info":{"mimetype":"audio/ogg","duration":4000},"org.matrix.msc3245.voice":{},"org.matrix.msc1767.audio":{"duration":4000,"waveform":[0,512,1024,"loud",2048]}}"#
    /// An uploaded 75-second recording.
    static let audioFile = #"{"msgtype":"m.audio","body":"interview.m4a","url":"mxc://example.org/interview","info":{"mimetype":"audio/mp4","duration":75000,"size":1200000}}"#
}
