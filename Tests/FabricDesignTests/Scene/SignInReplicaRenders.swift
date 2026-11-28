import AppKit
import FabricAPI
@testable import FabricAccount
import FabricComponents
import FabricCore
import FabricMedia
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import ImageIO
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
///    providers named Google and Apple, each with the picture the server serves for it (as matrix.org's providers
///    have), after step 1 gave a Matrix ID. Fabric puts the providers first, each picture before its name, then "OR" and
///    the password, as Slack's sign-in page does; the page is taller than the capture, so it is drawn 640 pt tall and
///    the side-by-side scales it to the capture's height.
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
        let google = try MxcUri("mxc://example.org/google")
        let apple = try MxcUri("mxc://example.org/apple")
        let options = SetupRenderPages.legacy([
            LoginFlow(type: .password),
            LoginFlow(
                type: .sso,
                identityProviders: [
                    IdentityProvider(id: "google", name: UserText("Google"), icon: google), IdentityProvider(id: "apple", name: UserText("Apple"), icon: apple),
                ]),
        ]).applying(registration: .notOffered, gaveUp: false)
            .applying(picture: ProviderPictures.picture(.google), of: google).applying(picture: ProviderPictures.picture(.apple), of: apple)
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
        #expect((render.methods.last?.maxY ?? .infinity) < render.primary.minY, "the providers come before the password, as Slack's do")
        #expect(page.methods.allSatisfy { if case .picture = $0.image { true } else { false } }, "each provider leads with its picture")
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

    /// Gallery `02-desktop-onboarding/05`: first run's Keep Your Messages Safe, its Copy and Save to File… as compact
    /// outlined file actions, its field in Slack's step radius and Later as "Skip this step".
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
        #expect(render.methods.count == 2 && render.methods.allSatisfy { $0.height == 36 && $0.minX >= 77 }, "\(render.methods)")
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

    /// `preferences/072` beside the registration token stage (3.22.12): a sign-in step of the same anatomy as Slack's,
    /// the server's tile, the Lato title, the 46 pt field the column's width and the aubergine Continue 19 pt under it.
    @Test func registrationTokenStageBesideSlacksSignIn() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let page = try #require(try SetupRenderPages.stages().first { $0.0 == "stage-token" }?.1)

        // Act
        let render = try Self.render(
            page, state: "stage-token", reference: "preferences/072-sign-in-email-entry-light.jpg", size: DesignSize(width: 840, height: 640), into: folder)

        // Assert
        #expect(render.field.width == 400 && render.field.height == 46)
        #expect(render.primary == CGRect(x: 220, y: render.field.maxY + 19, width: 400, height: 44), "\(render.primary)")
    }

    /// `states/005` ("Check your email for a code", 1x) beside the texted code's stage: the code in its centred field
    /// with Resend Code under it and Continue.
    @Test func phoneCodeStageBesideSlacksCodePage() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let page = try #require(try SetupRenderPages.stages().first { $0.0 == "stage-phone-code-refused" }?.1)

        // Act
        let render = try Self.render(
            page, state: "stage-phone-code-refused", reference: "states/005-magic-code-entry-check-email-light.jpg", size: DesignSize(width: 813, height: 603),
            into: folder)

        // Assert
        #expect(render.field.width == 400 && render.field.height == 46)
        #expect(render.primary.width == 400 && render.primary.minY > render.field.maxY)
    }

    /// `preferences/072` beside the re-authentication page (3.22.10): the server's browser button over "OR", then the
    /// password and Sign In, as Slack's providers sit over its email form.
    @Test func reauthenticationBesideSlacksSignIn() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "signin-replica")
        let options = try SetupRenderPages.oauth(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)])
        let server = SetupServer(name: "example.org")
        let page = SetupReauthPages.page(.choosing(nil), options: options, server: server, context: SetupContext(serverName: "example.org"), attempt: nil, account: "@noor:example.org")

        // Act
        let render = try Self.render(
            page, state: "reauth", reference: "preferences/072-sign-in-email-entry-light.jpg", size: DesignSize(width: 840, height: 640), into: folder)

        // Assert
        #expect(render.methods.count == 1 && render.methods.allSatisfy { $0.width == 400 && $0.height == 44 })
        #expect((render.methods.last?.maxY ?? .infinity) < render.field.minY && render.field.maxY < render.primary.minY)
    }

    /// Renders `page` light at `size` in the production setup window, its fields holding `values` and `focusing` being
    /// edited, writes the side-by-side beside it when the capture is on this Mac, and reads the frames the checks need.
    static func render(
        _ page: SetupPage, state: String, reference: String, size: DesignSize, values: [SetupFieldID: String] = [:], focusing: SetupFieldID? = nil,
        into folder: RenderRunFolder
    ) throws -> SignInReplica {
        let controller = SetupWindowController(page: page, appIcon: SetupRenderPages.appIcon(dark: false), options: .fixed(.standard))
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

/// The pictures a server serves for its identity providers (`sso_login_flow.yaml`'s `icon`), drawn for the renders as
/// matrix.org's providers carry theirs: Fabric draws a provider's picture only when the server sends one, never from
/// `brand` (owner decision 16, answer 1), so a render with pictures needs a server that sends them.
enum ProviderPictures {
    /// The providers the renders picture.
    enum Mark {
        /// A four-colour ring with its bar, Google's colours.
        case google
        /// A black disc with a leaf, Apple's black.
        case apple
        /// A near-black disc, GitHub's.
        case github
        /// An orange diamond, GitLab's.
        case gitlab
    }

    /// The decoded picture of `mark`, 36 px square, painted pixel by pixel as the corpus paints its media.
    static func picture(_ mark: Mark) -> DecodedImage? {
        let bytes = CorpusFileBytes.png(width: 36, height: 36) { pixel in
            let dx = Double(pixel.x) - 17.5
            let dy = Double(pixel.y) - 17.5
            let distance = (dx * dx + dy * dy).squareRoot()
            let clear = CorpusColour(red: 0, green: 0, blue: 0, alpha: 0)
            switch mark {
            case .google:
                if dx > 0, abs(dy) < 3, distance < 16 {
                    return CorpusColour(red: 66, green: 133, blue: 244)
                }
                guard distance >= 9, distance < 16 else {
                    return clear
                }
                let angle = atan2(dy, dx) * 180 / .pi
                switch angle {
                case -40..<0: return clear
                case 0..<45: return CorpusColour(red: 66, green: 133, blue: 244)
                case 45..<135: return CorpusColour(red: 52, green: 168, blue: 83)
                case -135 ..< -40: return CorpusColour(red: 234, green: 67, blue: 53)
                default: return CorpusColour(red: 251, green: 188, blue: 5)
                }
            case .apple:
                let leaf = Double(pixel.x) > 18 && Double(pixel.x) < 24 && pixel.y < 7
                return distance < 13 && pixel.y > 6 || leaf ? CorpusColour(red: 0, green: 0, blue: 0) : clear
            case .github:
                return distance < 17 ? CorpusColour(red: 36, green: 41, blue: 46) : clear
            case .gitlab:
                return abs(dx) + abs(dy) < 17 ? CorpusColour(red: 226, green: 67, blue: 41) : clear
            }
        }
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return DecodedImage(image: image)
    }
}
