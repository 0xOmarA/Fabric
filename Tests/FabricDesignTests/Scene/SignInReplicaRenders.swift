import AppKit
import FabricAPI
@testable import FabricAccount
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Fabric's sign-in page replaying Slack's sign-in captures at each capture's own scale, for a side-by-side comparison
/// (the owner's bar: "identical with the exception of the liquid glass and the modern look"). Each page is the
/// production `SetupPages` page of the Matrix state that does the capture's job, drawn by the production
/// `SetupWindowController` at the capture's size in points, so a Slack pixel and a Fabric pixel stand for the same
/// length; the side-by-side PNG puts the capture on the left and Fabric on the right at the same height.
///
/// 1. `states/002` ("Let's find your team", 2x): step 1, which finds the user's server, its field focused and empty.
///    Slack's "OR SIGN IN WITH" and its providers have no Matrix counterpart before the server is known.
/// 2. Gallery `02-desktop-onboarding/01` (the 2026 sign-up page): step 1 with "example.org" typed and the callout of a
///    server whose settings did not load, Slack's yellow note with its "Change" link.
/// 3. `preferences/072` ("Sign in to Slack", 1x): the method page of a server offering the password and two identity
///    providers named Google and Apple, after step 1 gave a Matrix ID. Fabric puts the password first and the providers
///    under "OR", as Slack's current pages do (`states/002`); the page is taller than the capture, so it is drawn 640 pt
///    tall and the side-by-side scales it to the capture's height.
/// 4. Gallery `02-desktop-onboarding/05` and `states/012`: first run's pages as Slack's onboarding step, Keep Your
///    Messages Safe's Copy and Save to File… among them as Slack's "Copy Invite Link".
/// 5. `states/004`: Create Account's user name with its server straight after the placeholder.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignInReplicaRenders {
    /// `states/002`: step 1 with its field focused.
    @Test func findYourTeamFocused() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let page = SetupPages.page(for: .askingServer(nil), context: SetupContext())

        // Act
        let render = try Self.render(
            page, state: "step1-focused", reference: "states/002-signin-find-your-team-light.png", size: DesignSize(width: 600, height: 460), focusing: .server,
            into: folder)

        // Assert
        #expect(render.focused == .focused, "the server field's box draws \(render.focused)")
        #expect(render.primary == CGRect(x: 100, y: render.field.maxY + 19, width: 400, height: 44))
        #expect(render.field.width == 400 && render.field.height == 46)
        #expect(render.sideBySide.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? true)
    }

    /// Gallery `02-desktop-onboarding/01`: step 1 typed, with the callout under the field and Continue under it.
    @Test func signUpWithCallout() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let named = SetupContext(serverName: "example.org", values: [.server: "example.org"])
        let page = SetupPages.page(for: .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))), context: named)

        // Act
        let render = try Self.render(
            page, state: "step1-callout", reference: "gallery-2026-11/02-desktop-onboarding/01-sign-up.png", size: DesignSize(width: 826, height: 626),
            values: [.server: "example.org"], into: folder)

        // Assert
        let note = try #require(render.callout)
        #expect(note.minY - render.field.maxY == 20, "the note sits \(note.minY - render.field.maxY) pt under the field")
        #expect(render.primary.minY - note.maxY == 18, "the note sits \(render.primary.minY - note.maxY) pt over Continue")
        #expect(note.width == 400 && render.field.width == 400)
    }

    /// `preferences/072`: the method page with the password and two providers.
    @Test func signInWithProviders() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let options = SetupRenderPages.legacy([
            LoginFlow(type: .password),
            LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "google", name: UserText("Google")), IdentityProvider(id: "apple", name: UserText("Apple"))]),
        ]).applying(.offered(.email), gaveUp: false).applying(registration: .notOffered, gaveUp: false)
        var context = SetupContext(serverName: "example.org", values: [.server: "@noor:example.org"])
        context.enteredUser = "@noor:example.org"
        let page = SetupPages.page(for: .choosing(options, nil), context: context)

        // Act
        let render = try Self.render(
            page, state: "methods-providers", reference: "preferences/072-sign-in-email-entry-light.jpg", size: DesignSize(width: 840, height: 640),
            into: folder)

        // Assert
        #expect(render.methods.count == 2)
        #expect(render.methods.allSatisfy { $0.width == 400 && $0.height == 44 })
        #expect(render.methods.count == 2 && render.methods[1].minY - render.methods[0].maxY == 16)
        #expect(render.primary.maxY < (render.methods.first?.minY ?? 0))
    }

    /// Gallery `02-desktop-onboarding/05` (the 2026 desktop onboarding step, 1.39 px per pt, its window 1280 × 654 pt):
    /// first run's Get Notified as Slack's step, the kicker standing where Slack's step bars stand.
    @Test func onboardingStepDesktop() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let page = plan.page(.notify)

        // Act
        let render = try Self.render(
            page, state: "first-run-step-desktop", reference: "gallery-2026-11/02-desktop-onboarding/05-invite-teammates.png",
            size: DesignSize(width: 1280, height: 654), into: folder)

        // Assert
        #expect(render.primary.minX == 77 && render.primary.height == 44 && render.primary.width >= 200, "\(render.primary)")
        #expect(render.sideBySide.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? true)
    }

    /// Gallery `02-desktop-onboarding/05`: first run's Keep Your Messages Safe, its Copy and Save to File… as Slack's
    /// outlined step buttons beside "Copy Invite Link", its field in Slack's step radius and Later as "Skip this step".
    @Test func keepSafeStepDesktop() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let page = plan.page(.keepSafe, recoveryKey: "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd")

        // Act
        let render = try Self.render(
            page, state: "first-run-keep-safe-desktop", reference: "gallery-2026-11/02-desktop-onboarding/05-invite-teammates.png",
            size: DesignSize(width: 1280, height: 654), into: folder)

        // Assert
        #expect(render.methods.count == 2 && render.methods.allSatisfy { $0.height == 44 && $0.minX >= 77 }, "\(render.methods)")
        #expect(render.sideBySide.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? true)
    }

    /// `states/012` (Slack's "Step 2 of 4" onboarding step, 1x): first run's Verify This Mac with its kicker, the methods
    /// and the skip on the button row.
    @Test func onboardingStepWithKicker() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let page = plan.page(.verify)

        // Act
        let render = try Self.render(
            page, state: "first-run-step-kicker", reference: "states/012-onboarding-profile-name-step-light.jpg", size: DesignSize(width: 994, height: 568),
            into: folder)

        // Assert
        #expect(render.methods.count == 2 && render.methods.allSatisfy { $0.height == 44 && $0.minY == render.methods[0].minY }, "\(render.methods)")
        #expect(render.methods.first?.minX == 77)
    }

    /// `states/004` ("Sign in to your workspace", 2x): Create Account's user name with its server straight after the
    /// placeholder, focused, as Slack's ".slack.com" follows "your-workspace".
    @Test func userNameWithSuffix() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let page = SetupPages.createAccountPage(server: SetupServer(name: "example.org"), problem: nil, busy: false, context: SetupContext(serverName: "example.org"))

        // Act
        let render = try Self.render(
            page, state: "create-account-suffix", reference: "states/004-signin-workspace-url-already-signed-in-light.png",
            size: DesignSize(width: 600, height: 490), focusing: .userName, into: folder)

        // Assert
        #expect(render.focused == .focused)
        #expect(render.field.width == 400 && render.field.height == 46)
    }

    /// Renders `page` light at `size` in the production setup window, its fields holding `values` and `focusing` being
    /// edited, writes the side-by-side beside it when the capture is on this Mac, and reads the frames the checks need.
    static func render(
        _ page: SetupPage, state: String, reference: String, size: DesignSize, values: [SetupFieldID: String] = [:], focusing: SetupFieldID? = nil,
        into folder: RenderRunFolder
    ) throws -> SignInReplica {
        let controller = SetupWindowController(page: page, appIcon: SetupRenderPages.appIcon(dark: false))
        controller.pageView.apply(values)
        let window = try #require(controller.window)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
        controller.pageView.layoutSubtreeIfNeeded()
        if let focusing, let field = controller.pageView.field(focusing) {
            window.makeFirstResponder(field)
        }
        let key = try RenderKey(surface: "signin-replica", state: state, appearance: .light, size: size)
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
        _ = try DesignAudits.write([output], surface: "signin-replica-\(state)", context: .other, into: folder)
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
        var sideBySide: URL?
        if FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) {
            let url = output.png.deletingLastPathComponent().appending(path: "\(state).side-by-side.png")
            try SideBySide.write(reference: capture, render: output.png, to: url)
            sideBySide = url
        }
        let view = controller.pageView
        let fieldBox = page.fields.first.flatMap { view.box(of: $0.id) }
        let replica = SignInReplica(
            output: output, sideBySide: sideBySide, field: fieldBox?.boxFrame ?? .zero, focused: fieldBox?.look ?? .rest,
            primary: view.trailingButton?.frame ?? .zero,
            callout: view.column.subviews.lazy.compactMap { $0 as? SetupCalloutPlate }.first.map { $0.convert($0.plateRect, to: view.column) },
            methods: view.column.subviews.compactMap { $0 as? SetupMethodButton }.map(\.frame).sorted { $0.minY < $1.minY })
        window.close()
        return replica
    }
}

/// One replica render and the frames its checks read, in the column's coordinates.
struct SignInReplica {
    /// What the renderer wrote.
    let output: RenderOutput
    /// The side-by-side PNG, when the capture is on this Mac.
    let sideBySide: URL?
    /// The first field's box.
    let field: CGRect
    /// How the first field's box was drawn.
    let focused: SetupFieldBox.Look
    /// The primary.
    let primary: CGRect
    /// The callout's plate, under its pointer, when the page has one.
    let callout: CGRect?
    /// The provider buttons, top to bottom.
    let methods: [CGRect]
}
