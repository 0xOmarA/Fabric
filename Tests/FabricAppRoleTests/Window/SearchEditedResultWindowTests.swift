import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPlatform
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// Row H16 on the rebuilt window: a message and then its edit arrive through the app's own `/sync` from the scene's
/// homeserver, as a person's edit reaches the app, with the message searched once before the edit; afterwards the
/// edited message is found by its new word only, and its result card draws and reads its new text.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchEditedResultWindowTests {
    /// The conversation.
    nonisolated static let room = "!edit-room:fabric.test"

    /// Fails if the page draws the message it read before the edit (its card then shows and reads the old words, so a
    /// person searching the new word sees text without it), or if the engine lists the message by its old word.
    @Test func anEditedMessageIsFoundAndDrawnByItsNewText() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try SeamResultsPageWindowTests.launchEngines(time: time.timeSource)
        let scene = try AppScene(time: time, wire: .homeserver, attention: .standIn(SuiteAttention(.idle)), search: engines)
        _ = try await scene.signIn()
        let empty = ServerResponse.ok(try JSONDocument.parse(Array("{}".utf8)).root.decode(JSONValue.self))
        scene.server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/rooms/"), with: .response(empty))
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try Self.sync(next: "s0", joining: true, events: [Self.anchor])))
        await scene.settle { scene.syncParked(from: "s0") }
        let window = try #require(composition.window)
        let session = try #require(window.session)
        let messages = session.surface.messageSearch
        for _ in 0..<120 {
            if await messages.answering == .searchFile { break }
            await time.advance(by: .seconds(1))
            await scene.settled {}
        }
        let source = window.seamResultsSource(of: session)
        let search = try #require(window.search)
        let page = search.page
        #expect(scene.answerSync(from: "s0", with: try Self.sync(next: "s1", joining: false, events: [Self.original])))
        await scene.settle { scene.syncParked(from: "s1") }
        for _ in 0..<5 {
            await time.advance(by: .seconds(1))
            await scene.settled {}
        }
        let beforeEdit = Self.found(try await source.page(SearchPageRequest(text: "glacierqq", kind: .messages, sort: .newest)))
        await scene.settled { search.search(for: "glacierqq") }
        await scene.settle { if case .shown = page.model.state { true } else { false } }
        #expect(scene.answerSync(from: "s1", with: try Self.sync(next: "s2", joining: false, events: [Self.edit])))
        await scene.settle { scene.syncParked(from: "s2") }
        for _ in 0..<5 {
            await time.advance(by: .seconds(1))
            await scene.settled {}
        }

        // Act
        let byNew = Self.found(try await source.page(SearchPageRequest(text: "icebergqq", kind: .messages, sort: .newest)))
        let byOld = Self.found(try await source.page(SearchPageRequest(text: "glacierqq", kind: .messages, sort: .newest)))
        await scene.settled { search.search(for: "icebergqq") }
        await scene.settle { if case .shown = page.model.state { true } else { false } }
        let cards = page.cards.map { "\($0.result.record.event.rawValue) \($0.result.record.text)" }
        await scene.settle { page.cards.first?.drawsRow == true }
        let labels = page.cards.map { $0.accessibilityLabel() ?? "" }
        let drawn = page.cards.map { $0.row.textView.text?.attributedString.string ?? "" }
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(beforeEdit == ["$orig:fabric.test we passed the glacierqq at dawn"], "source, before the edit: \(beforeEdit)")
        #expect(byNew == ["$orig:fabric.test we passed the icebergqq at dawn"], "source, new word: \(byNew)")
        #expect(byOld == [], "source, old word: \(byOld)")
        #expect(cards == ["$orig:fabric.test we passed the icebergqq at dawn"], "page, new word: \(cards)")
        #expect(labels.count == 1 && labels.allSatisfy { $0.contains("we passed the icebergqq at dawn") }, "card labels: \(labels)")
        #expect(drawn.count == 1 && drawn.allSatisfy { $0.contains("icebergqq") && !$0.contains("glacierqq") }, "drawn: \(drawn)")
    }

    /// The messages of `page`, as `<event> <text>`.
    static func found(_ page: SearchResultsPage) -> [String] {
        page.items.compactMap { item -> String? in
            if case .message(let message) = item { "\(message.record.event.rawValue) \(message.record.text)" } else { nil }
        }
    }

    /// A message before the one searched for, so the room exists before search answers.
    nonisolated static let anchor =
        #"{"event_id":"$anchor:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000000500,"content":{"msgtype":"m.text","body":"a message before the one searched for"}}"#

    /// Alice's message.
    nonisolated static let original =
        #"{"event_id":"$orig:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000001000,"content":{"msgtype":"m.text","body":"we passed the glacierqq at dawn"}}"#

    /// Alice's edit of it.
    nonisolated static let edit =
        #"{"event_id":"$edit:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000002000,"content":{"msgtype":"m.text","body":"* we passed the icebergqq at dawn","m.new_content":{"msgtype":"m.text","body":"we passed the icebergqq at dawn"},"m.relates_to":{"rel_type":"m.replace","event_id":"$orig:fabric.test"}}}"#

    /// A `/sync` answer moving to `next` with `events` in the room, joining it when `joining`.
    nonisolated static func sync(next: String, joining: Bool, events: [String]) throws -> ServerResponse {
        let alice = AppScene.alice.rawValue
        let own = AppScene.me.rawValue
        let state =
            joining
            ? [
                #"{"event_id":"$create","type":"m.room.create","state_key":"","sender":"\#(alice)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
                #"{"event_id":"$alice-join","type":"m.room.member","state_key":"\#(alice)","sender":"\#(alice)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                #"{"event_id":"$me-join","type":"m.room.member","state_key":"\#(own)","sender":"\#(own)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
            ] : []
        let summary = joining ? #""summary":{"m.joined_member_count":2,"m.invited_member_count":0},"# : ""
        let joined =
            #""\#(room)":{\#(summary)"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(events.joined(separator: ","))],"limited":false,"prev_batch":"p-\#(next)"}}"#
        let text = #"{"next_batch":"\#(next)","rooms":{"join":{\#(joined)}}}"#
        return .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self))
    }
}
