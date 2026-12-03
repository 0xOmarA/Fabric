import AppKit
import FabricAPI
import FabricAccount
import FabricPresentation
import FabricTestTime
@testable import FabricUI
import SwiftUI
import Testing

/// The Devices producer's code, expiry, retry wait, and renewal in the shared sheet.
@MainActor
@Suite(.serialized)
struct SignInCodeGalleryTests {
    /// The generated code can be copied while valid, and expiry and rate limit remove every exposed copy of it.
    @Test(arguments: DesignAppearance.allCases)
    func showsTheCodeOnlyUntilExpiryAndKeepsRenewalInTheSheet(appearance: DesignAppearance) {
        // Arrange
        DrawnTextReader.enable()
        let time = ManualTimeSource().timeSource
        let model = LoginTokenModel(issuer: GalleryCodeIssuer(), stages: UIAStageModel(time: time), time: time)
        var copied: [String] = []
        let owner = SignInCodePresentation(account: "@demo:example.org", model: model, copy: { copied.append($0) }, announce: { _ in })
        let code = LoginTokenText("EXAMPLE-123")
        model.move(to: LoginTokenState(availability: .available, activity: .showing(code, remaining: .seconds(120))))

        // Act
        let ready = Self.host(owner, appearance: appearance)
        let displayed = AgentAsksPressTests.labels(in: ready)
        let button = AgentsPanePressTests.element(labelled: SignInCodeWords.copy, in: ready)
        let copyPress = AgentsPanePressTests.press(button)
        let width = ready.contentView?.fittingSize.width
        ready.close()
        model.move(to: LoginTokenState(availability: .available, activity: .expired))
        let expired = Self.host(owner, appearance: appearance)
        let expiredWords = AgentAsksPressTests.labels(in: expired)
        expired.close()
        model.move(to: LoginTokenState(availability: .available, activity: .rateLimited(remaining: .seconds(61))))
        let limited = Self.host(owner, appearance: appearance)
        let limitedWords = AgentAsksPressTests.labels(in: limited)
        let renewWhenLimited = AgentsPanePressTests.press(AgentsPanePressTests.element(labelled: SignInCodeWords.renew, in: limited))
        limited.close()

        // Assert
        #expect(width == 440)
        #expect(displayed.contains("For @demo:example.org"), "\(displayed)")
        #expect(displayed.contains("E X A M P L E - 1 2 3"), "\(displayed)")
        #expect(displayed.contains("Expires in 2 minutes"), "\(displayed)")
        #expect(copyPress && copied == ["EXAMPLE-123"])
        #expect(expiredWords.contains(SignInCodeWords.expired) && expiredWords.contains(SignInCodeWords.renew), "\(expiredWords)")
        #expect(limitedWords.contains("Try again in 2 minutes.") && limitedWords.contains(SignInCodeWords.renew), "\(limitedWords)")
        #expect(!renewWhenLimited)
        #expect([expiredWords, limitedWords].allSatisfy { words in
            !words.contains(SignInCodeWords.copy) && !words.contains { $0.contains("EXAMPLE-123") || $0.contains("E X A M P L E") }
        })
    }

    /// The action appears in the production Devices view only while the current account may issue a code.
    @Test(arguments: [LoginTokenAvailability.available, .unavailable(.disabled), .unavailable(.signedInThroughOAuth), .unavailable(.guestAccount)])
    func devicesOfferTheCodeOnlyToTheEligibleAccount(availability: LoginTokenAvailability) async throws {
        // Arrange
        DrawnTextReader.enable()
        let clock = ManualTimeSource().timeSource
        let stages = UIAStageModel(time: clock)
        let tokens = LoginTokenModel(issuer: GalleryCodeIssuer(), stages: stages, time: clock)
        tokens.move(to: LoginTokenState(availability: availability, activity: .idle))
        let sessions = SessionsModel(manager: DeviceListFixture(listing: .listed([])), stages: stages, time: clock)
        sessions.load()
        await sessions.settled()
        let presentation = SignInCodePresentation(account: "@demo:example.org", model: tokens, copy: { _ in }, announce: { _ in })

        // Act
        let window = AgentAsksPressTests.window(SessionsView(model: sessions, open: { _ in }, signInCode: presentation))
        let button = AgentsPanePressTests.element(labelled: SignInCodeWords.open, in: window)
        let pressed = AgentsPanePressTests.press(button)
        let activityAtPress = tokens.state.activity
        window.close()
        await tokens.settled()

        // Assert
        #expect((button != nil) == (availability == .available))
        #expect(pressed == (availability == .available))
        #expect(activityAtPress == (availability == .available ? .authenticating : .idle))
    }

    /// Mounts the same sheet as Devices without ordering a window or using a pasteboard.
    private static func host(_ owner: SignInCodePresentation, appearance: DesignAppearance) -> NSWindow {
        let host = NSHostingView(rootView: SignInCodeSheet(owner, close: {}))
        host.appearance = appearance.appearance
        let window = NSWindow(contentViewController: NSViewController())
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return window
    }
}

/// An issuer for rendering explicit model states offline.
private struct GalleryCodeIssuer: LoginTokenIssuing {
    /// The test owns its published state.
    func availability() async -> LoginTokenAvailability { .available }
    /// No follower starts in a mounted gallery.
    func followAvailability(_ report: @escaping @MainActor @Sendable (LoginTokenAvailability) -> Void) async {
        await report(.available)
    }
    /// No issuing request leaves the gallery.
    func issue(responder: any UIAResponder) async -> LoginTokenIssue { .cancelled }
}
