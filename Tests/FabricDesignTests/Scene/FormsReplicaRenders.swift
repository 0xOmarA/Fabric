import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The room forms beside Slack's dialogs at the same scale (the owner's bar): New Group or Room's first two steps beside
/// Slack's Create a channel (`channel-management/005`, `006`), and Add People with a chip beside Slack's Add people
/// (`channel-management/016`), with the same name and person where the forms take them. Each render is written with a
/// side-by-side PNG: Slack's dialog cropped out of its capture and resampled from the capture's 1.85x to 2x on the left,
/// Fabric's sheet on the right, top-aligned, so a point measures the same on both sides. The captures live outside git (DESIGN.md 5.6): a Mac without them gets the renders alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FormsReplicaRenders {
    /// New Group or Room's step 1 and step 2 with Anyone chosen, named as Slack's channel is.
    @Test func newGroupBesideSlacksCreateChannel() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms-replica")
        let steps: [(state: String, step: Int, reference: String, modal: CGRect)] = [
            ("new-group-step1", 1, "channel-management/005-create-channel-modal-step1-name-light.png", CGRect(x: 54, y: 46, width: 972, height: 552)),
            ("new-group-step2", 2, "channel-management/006-create-channel-modal-step2-visibility-public-light.png", CGRect(x: 54, y: 48, width: 972, height: 548)),
        ]
        var written: [URL] = []

        // Act
        for entry in steps {
            let model = CreateRoomModel(
                creator: FormsRenderFixtures.Creator(outcome: .created(FormsRenderFixtures.room("!new:example.org"))),
                offer: RoomCreationOffer(spaceMembers: .notOffered, coCreators: .notOffered), time: ManualTimeSource().timeSource)
            let sheet = CreateRoomSheetController(model: model, context: NewRoomContext(server: "example.org"))
            let window = FormsRenderFixtures.sheetWindow(sheet)
            var draft = sheet.draft
            draft.name = "september"
            draft.rule = .public
            sheet.prefill(draft, step: entry.step, editing: entry.step == 1)
            let key = try RenderKey(surface: "s17-replica", state: entry.state, appearance: .light)
            let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
            written.append(try Self.sideBySide(output, reference: entry.reference, modal: entry.modal, state: entry.state))
        }

        // Assert
        #expect(written.count == 2)
    }

    /// Add People to a private room with one person chosen.
    @Test func addPeopleBesideSlacksAddPeople() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms-replica")
        let model = InviteModel(
            room: FormsRenderFixtures.room("!september:example.org"), inviter: FormsRenderFixtures.Inviter(), people: FormsRenderFixtures.People(),
            time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "september", glyph: .lock), server: "example.org") {}
        let window = FormsRenderFixtures.sheetWindow(sheet)

        // Act
        sheet.prefill([PersonToken(user: try UserId("@vimal:example.org"), name: "Vimal")])
        let key = try RenderKey(surface: "s17-replica", state: "add-people-chip", appearance: .light)
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
        let written = try Self.sideBySide(
            output, reference: "channel-management/016-invite-people-modal-person-selected-light.png", modal: CGRect(x: 58, y: 46, width: 1100, height: 510),
            state: "add-people-chip")

        // Assert
        #expect(FileManager.default.fileExists(atPath: output.png.path(percentEncoded: false)))
        #expect(written.lastPathComponent == "add-people-chip.side-by-side.png")
    }

    /// Writes the side-by-side PNG of `output` and the `modal` of the capture at `reference`, when the capture is on this
    /// Mac; the PNG's URL either way.
    private static func sideBySide(_ output: RenderOutput, reference: String, modal: CGRect, state: String) throws -> URL {
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
        let target = output.png.deletingLastPathComponent().appending(path: "\(state).side-by-side.png")
        if FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) {
            try CroppedSideBySide.write(reference: capture, crop: modal, scale: CroppedSideBySide.dialogCaptureScale, render: output.png, to: target)
        }
        return target
    }
}
