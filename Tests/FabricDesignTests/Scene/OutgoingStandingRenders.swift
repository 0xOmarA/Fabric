import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import FabricWork
import Foundation
import Testing

/// C-250: an outgoing message that cannot leave, followed in the production main window over the design corpus: a
/// message the server refuses because the account is suspended (403 M_USER_SUSPENDED) waits in its transcript row ("Waiting · Account suspended", no failure
/// mark), grey as a message on its way, light and dark.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OutgoingStandingRenders {
    /// The words of the message sent while suspended.
    static let words = "Draft agenda for Thursday"

    /// The server refuses the send as a suspending server does, and the app learns the suspension from that refusal.
    ///
    /// Mistake: the waiting message reads as failed, or as sent.
    @Test func aMessageTheServerRefusesAsSuspendedWaitsInItsTranscript() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "outgoing")
        let recipe = CorpusRecipe(parts: HealthRenders.parts, entering: false, skipping: [.catchUp])

        // Act
        let run = try await DesignScene.run(seeding: recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let refusal = ServerOutcome.response(.matrixError(status: 403, errcode: "M_USER_SUSPENDED", message: HealthRenders.reason))
            for prefix in DesignCorpus.sendPrefixes(of: room) {
                scene.worlds.org.server.answerAlways(RequestPattern(.put, pathPrefix: prefix), with: refusal)
            }
            let send = SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
                content: ["msgtype": "m.text", "body": .string(Self.words)], kind: .message, target: .none, thread: .main)
            _ = try await session.surface.sends.submit(send, origin: .ui)
            let readers = session.surface.readers
            try await scene.settle("the message queued while suspended") { () async -> Bool in
                await (try? readers.read { snapshot throws(StoreFailure) -> Bool in
                    guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                        return false
                    }
                    return summary.sendQueue != SendQueueState.empty
                }.value) ?? false
            }
            await scene.advanceFromRest(by: .seconds(3))
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let renderKey = try RenderKey(surface: "s8", state: "outgoing-waiting-suspended", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: renderKey), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 2)
        for output in run.value {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(Self.words, in: texts))
            #expect(RenderedText.contains(L10n.timelineWaitingSuspended(), in: texts), "\(texts.suffix(40))")
        }
    }

    /// The words of the message whose removal the server refuses.
    static let kept = "Moved the review to Friday"

    /// The transcript once the server refused the removal of a sent message (403 M_FORBIDDEN, as after the power levels
    /// changed), light and dark: the message keeps its row and its words.
    @Test func aRemovalTheServerRefusesKeepsTheMessage() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "outgoing")
        let recipe = CorpusRecipe(parts: HealthRenders.parts, entering: false, skipping: [.catchUp])

        // Act
        let run = try await DesignScene.run(seeding: recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let event = try await corpus.noorSends(Self.kept, in: room)
            let refusal = ServerOutcome.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "You may not remove this message."))
            for prefix in Self.redactPrefixes(of: room) {
                scene.worlds.org.server.answerAlways(RequestPattern(.put, pathPrefix: prefix), with: refusal)
            }
            try await session.actions.redact(event, in: room, reason: .none)
            let readers = session.surface.readers
            let account = try UserId(CorpusPerson.noor.userID)
            try await scene.settle("the removal refused") { () async -> Bool in
                await (try? readers.read { snapshot throws(StoreFailure) -> Bool in
                    !(try OutgoingRedactions.refusals(in: room, account: account, in: snapshot)).isEmpty
                }.value) ?? false
            }
            await scene.advanceFromRest(by: .seconds(3))
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let renderKey = try RenderKey(surface: "s8", state: "outgoing-removal-refused", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: renderKey), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 2)
        for output in run.value {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(Self.kept, in: texts), "\(texts.suffix(40))")
        }
    }

    /// The draft left in Design Review.
    static let draft = "Notes for the Friday review"

    /// A conversation holding a draft, light and dark: its list row while another conversation shows, then the draft put
    /// back into its composer once it opens again (the scene settles until the composer holds it).
    @Test func aDraftShowsInTheListAndComesBackWhenTheConversationOpens() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "outgoing")
        let recipe = CorpusRecipe(parts: HealthRenders.parts, entering: false, skipping: [.catchUp])

        // Act
        let run = try await DesignScene.run(seeding: recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            let other = try #require(corpus.manifest.rooms[.announcements])
            await scene.show(room, in: session)
            guard case .room(_, _, let composer) = session.shown else {
                throw CorpusFailure.fabric("the window shows no composer for Design Review")
            }
            composer.textView.insertText(Self.draft, replacementRange: NSRange(location: 0, length: 0))
            await scene.rest()
            await scene.advance(by: DesignCorpus.draftSaveDelay)
            let drafts = try #require(scene.drafts)
            let key = DraftKey(account: session.surface.key, room: room, thread: .main)
            try await scene.settle("the draft saved") {
                if case .saved = (try? await drafts.draft(for: key)) ?? .none { true } else { false }
            }
            await scene.show(other, in: session)
            await scene.advanceFromRest(by: .seconds(1))
            var outputs: [(RenderOutput, Bool)] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let renderKey = try RenderKey(surface: "s8", state: "draft-in-the-list", appearance: appearance)
                outputs.append((try await scene.render(RenderRequest(key: renderKey), into: folder), false))
            }
            await scene.show(room, in: session)
            guard case .room(_, _, let reopened) = session.shown else {
                throw CorpusFailure.fabric("the window shows no composer for Design Review again")
            }
            try await scene.settle("the draft put back") { reopened.textView.string == Self.draft }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let renderKey = try RenderKey(surface: "s8", state: "draft-restored", appearance: appearance)
                outputs.append((try await scene.render(RenderRequest(key: renderKey), into: folder), true))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 4)
        #expect(run.value.filter { $0.1 }.count == 2)
        for (output, _) in run.value {
            let texts = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("Design Review", in: texts), "\(texts.prefix(40))")
        }
    }

    /// The paths of `room`'s redactions, in both encodings of the room's ID.
    static func redactPrefixes(of room: RoomId) -> [String] {
        DesignCorpus.sendPrefixes(of: room).map { $0.replacingOccurrences(of: "/send/", with: "/redact/") }
    }
}
