@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// ES-B17 `call.setup`: a video call from Fabric to the aiortc call peer on loopback, no TURN, measured from the
/// moment Fabric submits the invite to the first remote frame Fabric decodes; the p95 of 20 calls stays under
/// 1.5 s (ES 1.10, backbone 9.1). A wall-clock budget, so it runs only in `scripts/test.sh bench`, from a release
/// build with no parallel tests.
@Suite(.scratchDirectory, .serialized) struct CallSetupBudgetTests {
    /// Calls measured.
    private static let calls = 20
    /// The budget of the 95th percentile.
    private static let budget = Duration.milliseconds(1500)

    /// Twenty sequential call setups stay within the p95 budget.
    @Test func callSetupFromInviteToFirstRemoteFrameStaysUnderBudget() async throws {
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
        let sorted = samples.sorted()
        let p95 = sorted[(sorted.count * 95 + 99) / 100 - 1]
        #expect(samples.count == Self.calls)
        #expect(p95 < Self.budget, "p95 \(p95), samples \(sorted)")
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
