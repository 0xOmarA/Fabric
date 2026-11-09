import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Testing

/// An invite shares the room's encrypted history through the production composition (EI 1.30, D7; spec "Sharing room
/// keys for past messages": the inviter shares the bundle before sending the invite; the A53 repair R197): the invite is
/// submitted through the inbox submitter of the account runtime `ProcessRuntime` started, imported by its importer and
/// run by its intent engine against a `MemoryHomeserver`, so a runtime whose `OwnerAssembly` registers no
/// `ShareHistoryKind` (every such invite fails to import), or whose membership handler skips or misplaces the share,
/// is seen. No test calls `HistorySharing` itself.
@Suite(.scratchDirectory)
struct InviteHistoryShareRuntimeTests {
    /// In an encrypted room with shared history, the invite's import creates one history share and the invite depends
    /// on it with `mustAttemptFirst`; the share's bundle upload reaches the server while the invite has not, and the
    /// invite goes out only once the upload was answered.
    @Test func inviteThroughTheAppSharesHistory() async throws {
        // Arrange
        let launch = try await InviteLaunch.start(visibility: "shared")

        // Act
        let invite = try await launch.inviteBob()
        let imported = try await launch.imported(invite)
        let share = try #require(imported.shares.first)
        _ = await launch.server.awaitRequest(InviteLaunch.upload)
        let invitesWhileTheUploadWaits = launch.server.count(matching: InviteLaunch.invite)
        _ = launch.server.answer(InviteLaunch.upload, with: .ok(["content_uri": "mxc://fabric.test/bundle"]))
        _ = await launch.server.awaitRequest(InviteLaunch.invite)
        let order = launch.uploadsAndInvites()
        await launch.quit()

        // Assert
        #expect(imported.shares.count == 1)
        #expect(imported.inviteState == .pending)
        #expect(imported.dependencies == [LaunchDependency(target: share, kind: 2)])
        #expect(invitesWhileTheUploadWaits == 0)
        #expect(order == [.upload, .invite])
    }

    /// In an encrypted room whose history visibility is `joined`, the invite's import creates no history share and the
    /// invite depends on nothing; the invite reaches the server and no bundle is uploaded.
    @Test func inviteToJoinedVisibilityRoomSendsNoBundle() async throws {
        // Arrange
        let launch = try await InviteLaunch.start(visibility: "joined")

        // Act
        let invite = try await launch.inviteBob()
        let imported = try await launch.imported(invite)
        _ = await launch.server.awaitRequest(InviteLaunch.invite)
        let uploads = launch.server.count(matching: InviteLaunch.upload)
        await launch.quit()

        // Assert
        #expect(imported.shares.isEmpty)
        #expect(imported.inviteState == .pending)
        #expect(imported.dependencies.isEmpty)
        #expect(uploads == 0)
    }

    /// The server refuses the bundle's upload with 403: the share fails for good, the invite still reaches the server,
    /// the server accepts it, and once the stream shows bob invited the invite intent succeeds.
    @Test func failedShareNeverBlocksTheInvite() async throws {
        // Arrange
        let launch = try await InviteLaunch.start(visibility: "shared")
        launch.server.answerAlways(
            InviteLaunch.upload, with: .response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "uploads are not allowed")))
        launch.server.answerAlways(InviteLaunch.invite, with: .response(.ok([:])))

        // Act
        let invite = try await launch.inviteBob()
        let share = try #require(try await launch.imported(invite).shares.first)
        let accepted = try await launch.follow(invite, until: "the invite leaves pending") { $0 != .pending }
        let shareState = try await launch.state(of: share)
        try await launch.streamDeliversBobsInvite()
        let settled = try await launch.follow(invite, until: "the invite leaves awaiting observation") {
            $0 != .awaitingObservation
        }
        let uploads = launch.server.count(matching: InviteLaunch.upload)
        let invites = launch.server.count(matching: InviteLaunch.invite)
        await launch.quit()

        // Assert
        #expect(shareState == .failed)
        #expect(accepted == .awaitingObservation)
        #expect(settled == nil)
        #expect(uploads == 1)
        #expect(invites == 1)
    }
}
