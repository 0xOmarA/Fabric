import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The invitation's bar naming who sent it (DESIGN.md 3.15.7's state table, [C60]'s Invite row; hostile-input A6),
/// rendered in the assembled window over the design corpus's Book Club invitation, light and dark: from a known person,
/// from a stranger, and from someone posing as a known person; and a held room's bars in the same place, over the corpus's
/// held Old Office (C-102): a removal with its reason and a way back in, and a room replaced by a new one.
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
    /// The session puts the room's own invitation back on a later turn whenever what it observes changes, so each
    /// caption is shown and rendered in one turn after the scene rests.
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
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                for (state, caption, words) in states {
                    await scene.rest()
                    window.pane.showStanding(.bar(StandingBarContent(invitation: caption, buttons: [.accept, .decline])))
                    let key = try RenderKey(surface: "s15", state: state, appearance: appearance)
                    let output = try WindowRenderer.render(try #require(window.window), RenderRequest(key: key), into: folder)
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

    /// The actual invitation host fits a translated recovery instruction above its response at the window minimum.
    @Test func aLongInvitationInstructionKeepsDeclineInView() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "invitation-bar")
        let instruction = "Für diese Unterhaltung ist eine Einladung erforderlich. Bitten Sie ein Mitglied, Ihnen vor dem Beitritt eine neue Einladung zu senden."
        let size = DesignSize(width: 472, height: 480)

        // Act
        let run = try await DesignScene.run(seeding: [.row(.invites)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let native = try #require(window.window)
            await scene.show(try #require(corpus.manifest.rooms[.bookClub]), in: corpus.session)
            try await scene.settle("the invitation responds to keyboard actions") { window.pane.standingBar != nil }
            native.setContentSize(CGSize(width: size.width, height: size.height))
            var outputs: [RenderOutput] = []
            var placedBelow = true
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                await scene.rest()
                window.pane.showStanding(.bar(StandingBarContent(line: instruction, buttons: [.decline])))
                native.contentView?.layoutSubtreeIfNeeded()
                let key = try RenderKey(surface: "s15", state: "invitation-recovery-long", appearance: appearance, size: size)
                outputs.append(try WindowRenderer.render(native, RenderRequest(key: key), into: folder))
                let bar = try #require(window.pane.standingBar)
                placedBelow = placedBelow && bar.line.maximumNumberOfLines == 0 && !bar.declineButton.isHidden
                    && bar.declineButton.frame.minY >= bar.line.frame.maxY
            }
            return (outputs, placedBelow)
        }

        // Assert
        #expect(run.value.0.count == 2)
        #expect(run.value.1)
        for output in run.value.0 {
            #expect(RenderedText.contains(instruction, in: output.sidecar))
        }
    }

    /// The invitation's Join on its way (C-102: only a preview's own Join had been drawn joining), light and dark: Book
    /// Club's real invitation bar after Join is pressed with the server holding the join, "Joining…" in the bar's line
    /// in place of the inviter's caption and Accept disabled; the join request held at the server.
    @Test func anInvitationBeingJoinedSaysSo() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "invitation-bar")
        let join = RequestPattern(.post, pathPrefix: "/_matrix/client/v3/")

        // Act
        let run = try await DesignScene.run(seeding: [.row(.invites)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let world = scene.worlds.org
            world.server.hold(join) { $0.path.contains("/join") }
            await scene.show(try #require(corpus.manifest.rooms[.bookClub]), in: corpus.session)
            try await scene.settle("the invite bar") { window.pane.standingBar != nil }
            let bar = try #require(window.pane.standingBar)
            await scene.operate("scene.acceptInvite") { bar.accept(nil) }
            try await scene.settle("the join held and the bar joining") {
                world.server.parked.contains { $0.request.path.contains("/join") } && (window.pane.standingBar?.isAccepting ?? false)
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s15", state: "invitation-joining", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let acceptEnabled = window.pane.standingBar?.acceptButton.isEnabled ?? true
            _ = world.server.release(join)
            return (outputs, acceptEnabled)
        }

        // Assert
        let (outputs, acceptEnabled) = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(!acceptEnabled, "Join still enabled while the join waits")
        for output in outputs {
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(L10n.timelineWaitingJoin(), in: lines), "\(output.png.lastPathComponent): \(lines)")
        }
    }

    /// A held room's bars in the composer's place over the corpus's Old Office, which the account no longer belongs to,
    /// light and dark: its removal with the remover, the reason and Rejoin, and its replacement with Go to New Room, each
    /// bar as tall as its line and its words drawn.
    @Test func aHeldRoomsBarsSayWhyAndOfferTheWayBack() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "invitation-bar")
        let removedBy = try UserId("@sam:example.org")
        let successor = try RoomId("!new-book-club:example.org")
        let held: [(state: String, pane: PaneStanding, words: [String])] = [
            (
                "held-room-removed-may-rejoin",
                RoomStandingBar.content(of: .left(
                    DepartureLine(departure: .removed(by: removedBy, reason: UserText("Off topic")), removerName: UserText("Sam Taylor")),
                    reentry: .rejoin)),
                ["Sam Taylor", "Off topic", "Rejoin"]
            ),
            ("held-room-replaced", RoomStandingBar.replacedContent(offering: .open(successor)),
             [successor.rawValue, L10n.standingGoToNewRoom()]),
            ("held-room-successor-unavailable", RoomStandingBar.replacedContent(offering: .some(.none)),
             ["The new room is unavailable."]),
        ]

        // Act
        let run = try await DesignScene.run(seeding: [.row(.heldRooms)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.oldOffice]), in: corpus.session)
            try await scene.settle("the held room's bar") { window.pane.composerSurface.replacement != nil }
            var outputs: [(RenderOutput, [String], CGFloat)] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                for (state, pane, words) in held {
                    await scene.rest()
                    window.pane.showStanding(pane)
                    let key = try RenderKey(surface: "s15", state: state, appearance: appearance)
                    let output = try WindowRenderer.render(try #require(window.window), RenderRequest(key: key), into: folder)
                    outputs.append((output, words, window.pane.standingBar?.frame.height ?? 0))
                }
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == held.count * RenderSet.a.appearances.count)
        for (output, words, height) in run.value {
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
            #expect(height >= 44, "\(output.png.lastPathComponent)")
        }
    }
}
