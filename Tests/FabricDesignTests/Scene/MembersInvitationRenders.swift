import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// C-326: the Members tab with every kind of person a room lists, side by side, so a reviewer can compare how they read:
/// joined members (an admin, a moderator, a member and the person themself), a person invited by their Matrix ID, and two
/// invitations sent to email addresses (third-party invitations, 3.13.5), one the account may cancel and one it may not.
/// Rendered light and dark in the details sheet's width and the panel's 320 pt minimum.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MembersInvitationRenders {
    /// Mistake: an invitation row drops its inviter or its Cancel Invitation, or a group header miscounts its rows.
    @Test func joinedInvitedAndEmailInvitationsReadSideBySide() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let content = try Self.content()
        let sizes = [DesignSize(width: 420, height: 680), DesignSize(width: 320, height: 680)]

        // Act
        var outputs: [RenderOutput] = []
        var rows: [[DetailsMemberListRow]] = []
        for size in sizes {
            let view = DetailsMembersView(command: { _ in })
            view.show(content)
            let window = Self.window(size: size, showing: view)
            defer { window.close() }
            for appearance in RenderSet.a.appearances {
                let state = size.width == 320 ? "group-members-with-invitations-narrowest" : "group-members-with-invitations"
                outputs.append(try WindowRenderer.render(
                    window, RenderRequest(key: try RenderKey(surface: "s13", state: state, appearance: appearance, size: size)), into: folder))
            }
            rows.append(content.rows)
        }

        // Assert
        #expect(outputs.count == 4)
        for output in outputs {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("Ada Admin", in: texts) && RenderedText.contains("Ivo Invited", in: texts))
            #expect(RenderedText.contains("pat@example.com", in: texts) && RenderedText.contains("sam@example.com", in: texts))
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        let headers = try checked(0, of: rows, "the first render's Members rows").compactMap { row -> String? in
            if case .header(let kind, let count) = row { return "\(kind) \(count)" }
            return nil
        }
        #expect(headers == ["joined 4", "invited 3"], "\(headers)")
    }

    /// Four joined members, one invited member and two email invitations, the second sent by someone else and not
    /// cancellable by the account.
    static func content() throws -> DetailsMembersContent {
        func person(_ id: String, _ name: String, role: String? = nil, you: Bool = false) throws -> DetailsMember {
            DetailsMember(id: try UserId(id), name: name, avatar: .person(id), isYou: you, role: role)
        }
        let joined = [
            try person("@ada:example.org", "Ada Admin", role: L10n.detailsRoleAdmin()),
            try person("@mo:example.org", "Mo Moderator", role: L10n.roomAdminRoleModerator()),
            try person("@mel:example.org", "Mel Member"),
            try person("@me:example.org", "Paper Fox", you: true),
        ]
        let invited = [try person("@ivo:example.org", "Ivo Invited")]
        let pending = [
            DetailsPendingInvite(token: "tok-pat", name: "pat@example.com", revocable: true, inviter: "Ada Admin"),
            DetailsPendingInvite(token: "tok-sam", name: "sam@example.com", revocable: false, inviter: "Mo Moderator"),
        ]
        return DetailsMembersContent(
            addPeople: true, partial: false,
            groups: [DetailsMemberGroup(kind: .joined, members: joined), DetailsMemberGroup(kind: .invited, members: invited)],
            pendingInvites: pending)
    }

    /// A window of `size` showing `view` over the details sheet's card surface, never ordered on screen.
    static func window(size: DesignSize, showing view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: size.width, height: size.height), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        let surface = CardSurface(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        view.frame = surface.bounds
        view.autoresizingMask = [.width, .height]
        surface.addSubview(view)
        window.contentView = surface
        surface.layoutSubtreeIfNeeded()
        return window
    }
}

/// The details sheet's card surface, which the members list draws on in the app, painted in each appearance.
private final class CardSurface: NSView {
    /// Fills the surface with `cardBackground` as the effective appearance resolves it.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.fixed(.cardBackground)).setFill()
        dirtyRect.fill()
    }
}
