import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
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

    /// C-326: Cancel Invitation… on an invited member asks first, with the optional reason field and the line under it,
    /// Keep Invitation beside the red Cancel Invitation: the window's question in the sheet its reason prompt builds
    /// (`askWithReason`: the question's words over a reason box), drawn light and dark.
    /// Mistake: the prompt loses its reason field or its Keep Invitation.
    @Test func cancelInvitationAsksForAnOptionalReason() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let question = MainWindowController.question(
            .kick, name: UserText("Ivo Invited"), room: UserText("Design review"), invitation: true,
            reasonLine: MainWindowController.reasonLine(nil))
        let words = PromptQuestion(
            title: question.message, detail: question.detail, confirm: question.confirmTitle,
            cancel: question.cancelTitle ?? L10n.moderationKeepInvitation(), destructive: question.destructive,
            defaultButton: question.defaultButton, reach: question.reach, fieldLine: question.fieldLine)
        let sheet = PromptSheet(question: words, field: FormTextBox(placeholder: L10n.moderationReasonPlaceholder()))
        _ = sheet.view
        let fitting = sheet.view.fittingSize
        let size = DesignSize(width: Int(fitting.width.rounded(.up)), height: Int(fitting.height.rounded(.up)))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: fitting), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = sheet
        defer { window.close() }

        // Act
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            outputs.append(try WindowRenderer.render(
                window, RenderRequest(key: try RenderKey(surface: "s13", state: "group-members-cancel-invitation", appearance: appearance, size: size)),
                into: folder))
        }

        // Assert
        #expect(outputs.count == 2)
        for output in outputs {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(L10n.moderationCancelInvitationConfirm(), in: texts))
            #expect(RenderedText.contains(L10n.moderationKeepInvitation(), in: texts))
            #expect(RenderedText.contains(MainWindowController.reasonLine(nil), in: texts))
        }
    }

    /// C-326: a cancellation of an email invitation the server refused is said in the window's sheet, naming the
    /// invitation, with the server's reason under it and OK, as the window says it (`inform(_:detail:on:)`, N28M-26: the
    /// same words as a refused cancellation of a Matrix ID's invitation), drawn light and dark. Mistake: the refusal names
    /// no invitation, or gives no reason.
    @Test func aRefusedRevokeSaysWhichInvitationStays() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")
        let said = L10n.moderationRefusedCancelInvitation(name: UserText("pat@example.com"))
        let reason = RoomAdminCopy.failure(.connection(.refused(.forbidden))) + " " + L10n.moderationRefusedNextStep()
        let sheet = PromptSheet(alert: said, detail: reason, ok: AppCopy.ok, other: nil)
        _ = sheet.view
        let fitting = sheet.view.fittingSize
        let size = DesignSize(width: Int(fitting.width.rounded(.up)), height: Int(fitting.height.rounded(.up)))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: fitting), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = sheet
        defer { window.close() }

        // Act
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            outputs.append(try WindowRenderer.render(
                window, RenderRequest(key: try RenderKey(surface: "s13", state: "group-members-revoke-refused", appearance: appearance, size: size)),
                into: folder))
        }

        // Assert
        #expect(outputs.count == 2)
        for output in outputs {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(said, in: texts) && RenderedText.contains(AppCopy.ok, in: texts))
            #expect(RenderedText.contains(reason, in: texts))
        }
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
