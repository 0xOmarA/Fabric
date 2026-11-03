import FabricNotify
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// A silent owner posts no health notice (agent access 2.4, CR-W12-93): the agent serving agent access on demand with
/// background delivery off follows `OwnershipPlan.posting` in its health notices as its ledger does.
@Suite(.scratchDirectory)
struct SilentHealthNoticeTests {
    /// With the account's sync stalled, a standard pass shows its notice; once the process posts silently a pass
    /// withdraws it and adds nothing for the problem still reported; posting as usual again shows it again.
    @Test func silentProfileWithdrawsAndWithholdsHealthNotices() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        let standard = await rig.noticer.pass()

        // Act
        await rig.noticer.post(as: .silent)
        let silent = await rig.noticer.pass()
        let silentAgain = await rig.noticer.pass()
        let deliveredWhileSilent = try await rig.center.delivered().map(\.identifier)
        await rig.noticer.post(as: .standard)
        let restored = await rig.noticer.pass()

        // Assert
        let identifier = try rig.identifier
        #expect(standard.added == [identifier])
        #expect(silent.removed == [identifier])
        #expect(silent.added.isEmpty)
        #expect(silentAgain.added.isEmpty)
        #expect(!deliveredWhileSilent.contains(identifier))
        #expect(restored.added == [identifier])
    }
}
