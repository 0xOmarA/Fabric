import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The invitation's bar naming who sent it (DESIGN.md 3.15.7's state table, [C60]'s Invite row; hostile-input A6),
/// rendered in the assembled window over the design corpus's Book Club invitation, light and dark: from a known person,
/// from a stranger, and from someone posing as a known person.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitationBarRenders {
    /// Each state of 3.15.7's table with the caption it shows and the words it must draw.
    static func states() throws -> [(state: String, caption: InvitationCaption, words: [String])] {
        let sam = try UserId("@sam:example.org")
        let mallory = try UserId("@mallory:evil.org")
        return [
            (
                "invitation-from-a-known-person", InvitationCaption(inviter: InviterName(user: sam, name: UserText("Sam Taylor")), resembles: nil, firstContact: false),
                ["Sam Taylor", "@sam:example.org", "invited you"]
            ),
            (
                "invitation-from-a-stranger", InvitationCaption(inviter: InviterName(user: sam, name: UserText("Sam Taylor")), resembles: nil, firstContact: true),
                ["@sam:example.org", "You have no conversations with this person."]
            ),
            (
                "invitation-posing-as-a-known-person",
                InvitationCaption(inviter: InviterName(user: mallory, name: UserText("Alice Smith")), resembles: UserText("Alice Smith"), firstContact: true),
                ["@mallory:evil.org", "This is not the Alice Smith you know. Their ID is @mallory:evil.org.", "You have no conversations with this person."]
            ),
        ]
    }

    /// `invitationBarNamesItsSender`: each state in the composer's place under Book Club's invitation, light and dark, its
    /// lines drawn with the inviter's ID, the bar as tall as its lines, its caption's frame inside the bar.
    @Test func invitationBarNamesItsSender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "invitation-bar")
        let states = try Self.states()

        // Act
        let run = try await DesignScene.run(seeding: [.row(.invites)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.bookClub]), in: corpus.session)
            try await scene.settle("the invite bar") { window.pane.composerSurface.replacement != nil }
            var outputs: [(RenderOutput, [String], CGFloat)] = []
            // Each caption is shown after the appearance change, so nothing the change starts can replace it before its render.
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                for (state, caption, words) in states {
                    await scene.operate("scene.invitationBar") {
                        window.pane.showStanding(.bar(StandingBarContent(invitation: caption, buttons: [.accept, .decline])))
                    }
                    let key = try RenderKey(surface: "s15", state: state, appearance: appearance)
                    let output = try await ComposerRenders.renderWithoutRows(RenderRequest(key: key), of: try #require(window.window), in: scene, into: folder)
                    outputs.append((output, words, window.pane.standingBar?.frame.height ?? 0))
                }
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 6)
        for (output, words, height) in run.value {
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
            #expect(height >= 44, "\(output.png.lastPathComponent)")
            if words.count > 3 || words.contains("You have no conversations with this person.") {
                #expect(height >= 64, "\(output.png.lastPathComponent): \(height)")
            }
        }
    }
}
