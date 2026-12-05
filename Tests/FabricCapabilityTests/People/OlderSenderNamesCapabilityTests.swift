import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A person who spoke only in older history shows with their name and picture, on tuwunel and on Synapse (the owner's
/// report of 2026-11-17: some people with a name showed as their Matrix ID, and their pictures did not load, though
/// their profile cards showed both). The first sync loads members lazily, so it carries only the members of the senders
/// in its window; a page scrolled back to carries its senders' members, which the app keeps for display.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OlderSenderNamesCapabilityTests {
    /// Bob, named "Robert Ross" with a picture, writes once; Carol then writes 25 messages; Alice signs in on a new Mac
    /// and scrolls back to Bob's message: it carries his name and picture, not his Matrix ID and the generated picture.
    @Test(arguments: HomeserverKind.allCases) func aSenderOfAnOlderPageShowsTheirNameAndPicture(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: bob.account)
            try await bob.setDisplayName("Robert Ross")
            try await bob.setAvatar(photo)
            let room = try await carol.createRoom(named: "Archive", members: [alice, bob.account])
            let old = try await bob.sendText("from long ago", to: room)
            for number in 1...25 {
                _ = try await carol.sendText("later message \(number)", to: room)
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await Self.scrollBack(in: app, until: "Bob's message paged in") {
                (try? app.shownHeader(of: old)) != nil
            }
            let header = try app.shownHeader(of: old)

            // Assert
            #expect(header?.senderLabel == .named(UserText("Robert Ross")))
            #expect(header?.senderAvatar?.rawValue == photo)
        }
    }

    /// Scrolls the open conversation to its top as the person does, again after each page comes in, until `done`, at most
    /// 20 times.
    static func scrollBack(in app: CapabilityApp, until what: String, _ done: () -> Bool) async throws {
        let timeline = try app.window.timeline
        for _ in 0..<20 where !done() {
            timeline.view.layoutSubtreeIfNeeded()
            timeline.scrollView.contentView.scroll(to: .zero)
            timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
            try await app.settle("a page of older messages asked for") { true }
        }
        try await app.settle(what, until: done)
    }
}
