import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A spoiler Fabric sends, as an independent client reads it (`instant_messaging.md` 308 to 343; ES 1.7.6; R110): nio's
/// `body` is the spec's fallback, `[Spoiler]` or `[Spoiler for <reason>]`, never the hidden text, which only the
/// formatted body carries; every event validates against the spec's `m.room.message$m.text` schema. Spoilers are the
/// one exception to `ComposerInteropTests`'s "the body is the visible text".
@Suite(.scratchDirectory) struct SpoilerInteropTests {
    /// An unstated spoiler and one with a reason, sent by Fabric and read by nio.
    @Test func spoilerBodyIsTheFallbackForAnIndependentClient() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "spoiler")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let room = try await nio.createRoom(name: "spoilers", invite: [alice.userID])
            try await ComposerTraffic.join(room, as: alice, on: instance)
            let drafts = [
                RichDocument(blocks: [.paragraph([.text("the end: "), .spoiler(.unstated, [.text("they win")])])]),
                RichDocument(blocks: [.paragraph([.text("the end: "), .spoiler(.stated(UserText("plot")), [.text("they win")])])]),
            ]
            let contents = drafts.map { OutgoingText(draft: $0, names: NoMentionNames()).messageContent(.text).jsonValue() }

            // Act
            var sent: [EventId] = []
            for content in contents {
                sent.append(try await ComposerTraffic.send(content, to: room, as: alice, on: instance))
            }
            try await nio.syncOnce()
            let received = try await ComposerTraffic.messages(in: room, nio: nio)
            let verdicts = try ComposerTraffic.schemaVerdicts(received.map(\.source))
            await nio.stop()

            // Assert
            let byEvent = Dictionary(received.map { ($0.eventId, $0) }, uniquingKeysWith: { first, _ in first })
            let bodies = sent.map { byEvent[$0.rawValue]?.nioBody }
            #expect(bodies == ["the end: [Spoiler]", "the end: [Spoiler for plot]"])
            #expect(bodies.allSatisfy { $0?.contains("they win") == false })
            let formatted = sent.map { byEvent[$0.rawValue]?.source[member: "content"]?[member: "formatted_body"] }
            #expect(formatted.first == .string("the end: <span data-mx-spoiler>they win</span>"))
            #expect(verdicts.count == received.count)
            #expect(verdicts.allSatisfy { $0.isEmpty }, "\(verdicts.filter { !$0.isEmpty }.prefix(3))")
        }
    }
}
