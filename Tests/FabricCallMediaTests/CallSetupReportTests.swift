@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// ES-B17 `call.setup` as a release-report figure (owner decision 18, docs/TESTING.md rule 4): a video call from
/// Fabric to the aiortc call peer on loopback, no TURN, timed from the moment Fabric submits the invite to the first
/// remote frame Fabric decodes, over 20 calls. The p95 is written into the report against its 1.5 s target and
/// never fails the run; what gates is the signalling (`CallSetupSignallingTests` in FabricVoIPTests: no timer and
/// no TURN request on the setup path). The run still fails when a call does not connect or its frame never comes.
/// Only `scripts/test.sh report` runs it (`.reportRun`), from a release build.
@Suite(.scratchDirectory, .serialized, .reportRun) struct CallSetupReportTests {
    /// Calls measured.
    private static let calls = 20
    /// The BB 9.1 target of the 95th percentile, in nanoseconds.
    private static let target = FigureTarget(.p95, limit: 1_500_000_000)

    /// Twenty sequential call setups, each reaching its first remote frame, reported as `call.setup`.
    @Test func callSetupFromInviteToFirstRemoteFrameReport() async throws {
        let samples = try await CallRig.run { rig in
            // Arrange
            _ = try await rig.peer.send("configure", ["auto_answer": true, "send_video": true])
            var samples: [Duration] = []

            // Act
            for number in 1...Self.calls {
                samples.append(try await Self.measureOneSetup(rig, number: number))
            }
            return samples
        }

        // Assert
        #expect(samples.count == Self.calls)
        try ReportRun.record(try ReportFigure(scenario: "call.setup", durations: samples, target: Self.target))
    }

    /// One call: invite submission to first remote frame, then a hang-up and a wait until everything is released. The
    /// two instants are wall-clock readings of this report suite (L17 allowlist), taken as the submission and the frame
    /// wake their waits; nothing waits on the clock.
    private static func measureOneSetup(_ rig: CallRig, number: Int) async throws -> Duration {
        async let invited = Self.instant(after: { try await rig.sender.submitted("m.call.invite", count: number) })
        let call = try await rig.registry.startCall(
            in: rig.room, target: .anyMember, media: .video,
            capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)))
        let media = try await rig.mediaSession(of: call)
        for await _ in try await rig.engine.remoteVideoFrames(of: media) {
            let firstFrame = ContinuousClock.now
            _ = try await rig.hangUpAndSettle(call)
            _ = try await rig.peerCall(in: "ended", .call(call))
            return try await invited.duration(to: firstFrame)
        }
        throw CallRigFailure.sessionEnded("a remote frame")
    }

    /// The wall-clock instant `event` returned at.
    private static func instant(after event: @Sendable () async throws -> Void) async throws -> ContinuousClock.Instant {
        try await event()
        return ContinuousClock.now
    }
}
