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
            for _ in 0..<Self.calls {
                samples.append(try await Self.measureOneSetup(rig))
            }
            return samples
        }

        // Assert
        #expect(samples.count == Self.calls)
        try ReportRun.record(try ReportFigure(scenario: "call.setup", durations: samples, target: Self.target))
    }

    /// One call: invite submission to first remote frame, then a hang-up and a wait until everything is released.
    private static func measureOneSetup(_ rig: CallRig) async throws -> Duration {
        let invitesBefore = rig.sender.sent.filter { $0.type == "m.call.invite" }.count
        _ = try await rig.registry.startCall(
            in: rig.room, target: .anyMember, media: .video,
            capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter)))
        let media = try await rig.mediaSession()
        let firstFrame = try await rig.firstRemoteFrame(of: media)
        let invite = try #require(rig.sender.sent.filter { $0.type == "m.call.invite" }.dropFirst(invitesBefore).first)
        await rig.registry.hangUp(in: rig.room)
        _ = try await rig.peerCall(in: "ended")
        _ = try await eventually("the registry to release the call", timeout: .seconds(10)) { () -> Bool? in
            await rig.registry.activity() == .quiescent ? true : nil
        }
        return invite.at.duration(to: firstFrame)
    }
}
