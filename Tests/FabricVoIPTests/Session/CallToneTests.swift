import FabricCore
import FabricVoIP
import Testing

/// Keypad tones (v1.19 `voip_events.md` "DTMF"): the session hands a tone to the engine only in a connected call whose
/// engine reported that the audio carries tones, so a peer without a `telephone-event` codec, a call still connecting
/// and a hold being negotiated send nothing.
@Suite struct CallToneTests {
    /// The room of every test.
    private let room = TestIDs.room("tones")

    /// A tone asked for before the engine reports tones is dropped; once it reports them each tone reaches the engine in
    /// order, and once it reports them gone again (a renegotiation without the codec) a tone is dropped again.
    @Test func tonesReachTheEngineOnlyWhileTheAudioCarriesThem() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let media = ConnectedCalls.media

        // Act
        await harness.registry.sendTone(.nine, in: room)
        let beforeReport = harness.engine.operations.filter(Self.isTone)
        await harness.registry.deliver(.keypad(.available), from: media)
        await harness.registry.sendTone(.one, in: room)
        await harness.registry.sendTone(.pound, in: room)
        await harness.registry.deliver(.keypad(.unavailable), from: media)
        await harness.registry.sendTone(.zero, in: room)

        // Assert
        #expect(beforeReport.isEmpty)
        #expect(harness.engine.operations.filter(Self.isTone) == [.sendTone(media, .one), .sendTone(media, .pound)])
    }

    /// The more menu's question (`recheckKeypad(in:)`) reads the media again, where tones can have arrived without a
    /// report: its answer is applied to the call as the media's report would be, so the next tone is sent.
    @Test func recheckingTheKeypadAppliesWhatTheMediaSaysNow() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let media = ConnectedCalls.media
        harness.engine.keypadNow = .available

        // Act
        await harness.registry.sendTone(.nine, in: room)
        let beforeCheck = harness.engine.operations.filter(Self.isTone)
        let answer = await harness.registry.recheckKeypad(in: room)
        await harness.registry.sendTone(.one, in: room)

        // Assert
        #expect(beforeCheck.isEmpty)
        #expect(answer == .available)
        #expect(harness.engine.operations.filter(Self.isTone) == [.sendTone(media, .one)])
    }

    /// While Hold Call is being negotiated the call sends no tone, even though the engine reported tones before.
    @Test func noToneIsSentWhileAHoldIsNegotiated() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.keypad(.available), from: ConnectedCalls.media)

        // Act
        let holding = await harness.registry.requestChange(.hold, in: room)
        await harness.registry.sendTone(.five, in: room)
        await harness.registry.hangUp(in: room)
        _ = await holding.settledOutcome()

        // Assert
        #expect(harness.engine.operations.filter(Self.isTone).isEmpty)
    }

    /// Whether `operation` sent a tone.
    private static func isTone(_ operation: EngineOperation) -> Bool {
        if case .sendTone = operation { true } else { false }
    }
}
