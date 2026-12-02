import AppKit
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Same-looking policies retain their separate controls and acknowledgements.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityTermsRenders {
    /// Each identical translation has its own checkbox and only both enable Agree.
    @Test func identicalPolicyTranslationsEachNeedTheirOwnTick() async throws {
        // Arrange
        let server = "id.example.org"
        let shared = "Example Terms"
        let link = try #require(URL(string: "https://example.org/terms"))
        let terms = IdentityTermsShown(server: server, policies: ["privacy", "community"].map {
            IdentityTermsPolicyShown(id: IdentityTermsPolicyKey(server: server, policy: $0, version: "2"), name: shared, url: link)
        })
        let folder = try DesignRenders.folder(named: "identity-terms")
        var agreements = 0
        let view = IdentityTermsViews.sheet(terms, agree: { agreements += 1 }, decline: {})
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 420), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()

        // Act
        let outputs = try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                try SecurityRender.render(view, surface: "c-identity-terms", state: "same-translation", appearance: appearance, contrast: set.contrast, into: folder)
            }
        }
        let first = try #require(Self.buttons(in: host).first { $0.accessibilityLabel() == "\(shared) (privacy, v2)" })
        first.performClick(nil)
        await SwiftUIElements.mainQueueTurn()
        _ = SwiftUIElements.press(L10n.identityTermsAgree(), in: host)
        await SwiftUIElements.mainQueueTurn()
        let beforeSecond = agreements
        let policyLabels = Set(["\(shared) (privacy, v2)", "\(shared) (community, v2)"])
        let afterOne = Self.buttons(in: host).filter { policyLabels.contains($0.accessibilityLabel() ?? "") }
        let count = afterOne.filter { $0.state == .on }.count
        try #require(afterOne.first { $0.state == .off }).performClick(nil)
        await SwiftUIElements.mainQueueTurn()
        _ = SwiftUIElements.press(L10n.identityTermsAgree(), in: host)
        await SwiftUIElements.mainQueueTurn()
        window.close()

        // Assert
        #expect(outputs.count == 4 && outputs.allSatisfy { $0.sidecar.render.size.width == 420 })
        #expect(afterOne.count == 2 && count == 1 && beforeSecond == 0 && agreements == 1)
    }

    /// The native choices under the hosted terms.
    private static func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in [child as? NSButton].compactMap { $0 } + buttons(in: child) }
    }
}
