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

    /// A tone pressed while Turn On Camera is being negotiated goes to the engine, since the audio keeps flowing (it was
    /// dropped without a word before), and the registry says the call took it; a tone pressed while a hold is being
    /// negotiated is not sent, and the registry says so, so the window can tell the person.
    @Test func aToneDuringACameraChangeIsSentAndOneDuringAHoldIsReportedNotSent() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let media = ConnectedCalls.media
        await harness.registry.deliver(.keypad(.available), from: media)

        // Act
        let upgrading = await harness.registry.requestChange(.turnOnCamera(CameraSource.synthetic(.frameCounter)), in: room)
        let renegotiating = await harness.registry.sessions().first.map { if case .renegotiating = $0.phase { true } else { false } }
        let duringCamera = await harness.registry.sendTone(.four, in: room)
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", video: "recvonly")),
            in: room)
        _ = await upgrading.settledOutcome()
        let holding = await harness.registry.requestChange(.hold, in: room)
        let duringHold = await harness.registry.sendTone(.two, in: room)
        await harness.registry.hangUp(in: room)
        _ = await holding.settledOutcome()
        let afterEnd = await harness.registry.sendTone(.three, in: room)

        // Assert
        #expect(renegotiating == true)
        #expect(duringCamera == .taken)
        #expect(duringHold == .notSent)
        #expect(afterEnd == .notSent)
        #expect(harness.engine.operations.filter(Self.isTone) == [.sendTone(media, .four)])
    }

    /// Whether `operation` sent a tone.
    private static func isTone(_ operation: EngineOperation) -> Bool {
        if case .sendTone = operation { true } else { false }
    }
}
