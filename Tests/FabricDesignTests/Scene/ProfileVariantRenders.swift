import AppKit
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Resting and updated profiles at the minimum panel width, plus a guest's actual card and member menu.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileVariantRenders {
    /// The profile fits long identity text with a generated portrait and retains any Message action during a clock tick.
    @Test(arguments: [false, true])
    func narrowProfileRendersBeforeAndAfterTheClockUpdates(offersMessage: Bool) throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let size = DesignSize(width: 320, height: 680)
        let user = try UserId("@mara-avery-montgomery-mara-avery-montgomery:example.org")
        let buttons: [ProfileButton] = offersMessage ? [.message, .overflow] : [.overflow]
        let content = ProfileContent(
            context: .room(name: "Design Review", isPublic: true), photo: .defaultAvatar(userID: user),
            name: "Mara Avery Montgomery Mara Avery Montgomery", userID: user.rawValue, isVerified: false, presence: .online,
            status: "Reviewing the next release with two teams. Free after the final review.",
            localTime: ProfileLocalTime(time: "4:25 PM"), buttons: buttons, cards: [])
        let panel = ProfilePanelController(content: content, focusConversation: {}) { _ in }
        let window = Self.window(size: size)
        window.contentView = panel.view
        defer { window.close() }

        // Act
        let state = offersMessage ? "person-panel-narrow-message" : "person-panel-narrow-no-message"
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            panel.show(content)
            let before = try RenderKey(surface: "s13", state: state, appearance: appearance, size: size)
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: before), into: folder))
            panel.show(content.with(presence: .away, status: content.status, localTime: ProfileLocalTime(time: "4:26 PM")))
            let after = try RenderKey(surface: "s13", state: state + "-updated", appearance: appearance, size: size)
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: after), into: folder))
        }

        // Assert
        #expect(outputs.count == 4)
        for output in outputs {
            #expect(output.sidecar.render.size.width == 320)
            let text = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("Mara Avery", in: text))
            #expect(RenderedText.contains(L10n.detailsMessage(), in: text) == offersMessage)
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        #expect(panel.body.status.frame.height > panel.body.presence.frame.height)
        #expect(panel.body.localTime.stringValue.contains("4:26 PM"))
    }

    /// The live guest sees an own card and can inspect a member, whose adjacent menu has the same Message availability.
    @Test func guestCardAndMemberMenuRenderTogether() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")

        // Act
        let run = try await DesignScene.run(cloning: .guest) { scene, corpus in
            let session = corpus.session
            let window = try #require(scene.composition.window)
            let room = try #require(corpus.manifest.rooms[.openLounge])
            let member = try UserId(CorpusPerson.sam.userID)
            await scene.show(room, in: session)
            try await scene.settle("Open Lounge in the conversation") { window.headerFacts != nil }
            await scene.operate("scene.guestMembers") { window.openConversationDetails(tab: .members) }
            try await scene.settle("Sam in the shown list") {
                window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == member } == true
            }
            let sheet = try #require(window.details.sheet)
            let menu = try #require(sheet.members.memberMenu?(member))
            await scene.operate("scene.closeGuestMembers") { window.perform(.toggleInspector) }
            let openCard: (UserId) async throws -> ProfileCardContent = { person in
                await scene.operate("scene.openGuestProfileCard") {
                    window.showProfileCard(of: person, in: session, at: CGPoint(x: 380, y: 300), clickedIn: room)
                }
                try await scene.settle("the requested card") { window.details.card?.content.userID == person.rawValue }
                return try #require(window.details.card).content
            }
            let other = try await openCard(member)
            let own = try await openCard(session.surface.account.userId)
            let results = try Self.renderCard(other, menu: menu, state: "person-guest-card-and-member-menu", into: folder)
                + Self.renderCard(own, menu: nil, state: "person-guest-own-card", into: folder)
            return (results, own, other, menu.items.map(\.title))
        }

        // Assert
        #expect(run.value.0.count == 4 && run.value.0.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
        #expect(run.value.1.isYou && !run.value.1.offersMessage)
        #expect(!run.value.2.isYou && !run.value.2.offersMessage)
        #expect(!run.value.3.contains(L10n.detailsMessage()))
    }

    /// The profile card of a person with a short Matrix ID beside one with a 90-character ID on a long server name, light
    /// and dark (C-341: no scene compared long IDs): the long ID is shortened in its middle on one line, so both cards
    /// keep one size.
    /// Mistake: the long ID wrapping or widening the card.
    @Test func aLongMatrixIDKeepsTheCardsSize() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let ids = ["@ava:example.org", "@ava-chen-design-systems-and-review-lead:matrix.example-university-of-long-names.example.org"]
        let cards = try ids.map { id in
            ProfileCardContent(
                name: "Ava Chen", userID: id, avatar: .defaultAvatar(userID: try UserId(id)), isVerified: false, presence: .online,
                status: nil, localTime: nil, offersMessage: true, isYou: false, role: nil)
        }

        // Act
        let short = try Self.renderCard(cards[0], menu: nil, state: "person-card-short-id", into: folder)
        let long = try Self.renderCard(cards[1], menu: nil, state: "person-card-long-id", into: folder)

        // Assert
        #expect(short.count == 2 && long.count == 2)
        #expect(short.map(\.sidecar.render.size) == long.map(\.sidecar.render.size), "\(short.map(\.sidecar.render.size)) against \(long.map(\.sidecar.render.size))")
    }

    /// Places the same app card beside a picture of its native member menu, when present.
    private static func renderCard(_ content: ProfileCardContent, menu: NSMenu?, state: String, into folder: RenderRunFolder) throws
        -> [RenderOutput]
    {
        let controller = ProfileCardController(content: content) { _ in }
        let popover = CardPopover(content: controller)
        let picture = menu.map { MenuPicture(menu: $0) }
        let gap: CGFloat = 12
        let menuSize = picture?.frame.size ?? .zero
        let width = popover.size.width + (picture == nil ? 0 : gap + menuSize.width)
        let height = max(popover.size.height, menuSize.height)
        let size = DesignSize(width: Int(width.rounded(.up)), height: Int(height.rounded(.up)))
        let window = Self.window(size: size)
        defer { window.close() }
        let frame = try #require(window.contentView)
        popover.frame.frame = CGRect(x: 0, y: height - popover.size.height, width: popover.size.width, height: popover.size.height)
        frame.addSubview(popover.frame)
        if let picture {
            picture.frame.origin = CGPoint(x: popover.size.width + gap, y: height - menuSize.height)
            frame.addSubview(picture)
        }
        return try RenderSet.a.appearances.map { appearance in
            let key = try RenderKey(surface: "s13", state: state, appearance: appearance, size: size)
            return try WindowRenderer.render(window, RenderRequest(key: key, menus: menu.map { [$0] } ?? []), into: folder)
        }
    }

    /// Hosts a measured detail surface offscreen, without a title or titlebar controls.
    private static func window(size: DesignSize) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        return window
    }
}
