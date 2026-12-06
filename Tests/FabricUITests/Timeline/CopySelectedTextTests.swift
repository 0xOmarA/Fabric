import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Copying selected text out of a message never ends the app (owner, 2026-11-14: Copy of a selection threw in AppKit's
/// RTF writer, which was handed Core Text's paragraph style): for a message of every kind the timeline draws, all of its
/// text selected and written out by each way a selection leaves a message (Copy, ⌘C; and the Services menu, which asks
/// the view to write its selection), nothing throws and the plain text is the message's text; no RTF is written (one
/// AppKit's writer can read is not built yet), but the whole message carries its HTML so a paste keeps the formatting. The message text has no dragging source, so no selection is
/// dragged out.
/// Every write goes to a pasteboard of the test's own, never the person's clipboard.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CopySelectedTextTests {
    /// The room.
    static let room = try! RoomId("!copy:example.org")

    /// One message of each kind, as `formatted_body` with its `body`, and a word it shows.
    static let kinds: [(name: String, body: String, html: String?, shows: String)] = [
        ("plain", "plain words", nil, "plain words"),
        ("code block", "let x = 1", "<pre><code>let x = 1\nprint(x)</code></pre>", "print(x)"),
        ("list", "one two", "<ul><li>first item</li><li>second item</li></ul>", "second item"),
        ("quote", "quoted reply", "<blockquote>quoted words</blockquote>my reply", "my reply"),
        ("block formula", "a over b", "<div data-mx-maths='\\\\frac{a}{b}'><code>a/b</code></div>", ""),
        ("inline formula", "x squared", "the area <span data-mx-maths='x^2'><code>x^2</code></span> grows", "the area"),
        ("mention", "Bob hi", "<a href='https://matrix.to/#/@bob:example.org'>Bob</a> hi there", "hi there"),
        ("emoji", "party", nil, "party 🎉 time 👍🏽"),
        ("link", "see site", "see <a href='https://example.org/x'>the site</a> now", "the site"),
        ("collapsed section", "more", "<details><summary>more words</summary>hidden words</details>", "more words"),
        ("spoiler", "secret", "a <span data-mx-spoiler>secret</span> here", "here"),
        ("right to left", "مرحبا", nil, "مرحبا بالعالم"),
    ]

    /// The message of kind `index` as the server holds it.
    static func event(_ index: Int) -> ListsMessage {
        let kind = kinds[index]
        let text = kind.html == nil ? kind.shows : kind.body
        let content =
            kind.html.map { #"{"msgtype":"m.text","body":"\#(text)","format":"org.matrix.custom.html","formatted_body":"\#($0)"}"# }
            ?? #"{"msgtype":"m.text","body":"\#(text)"}"#
        return ListsMessage("$k\(index)", in: room, from: ListsStore.alice, type: "m.room.message", content: content, at: 1_700_000_100_000 + Int64(index) * 240_000)
    }

    /// Every kind of message, all of its text selected, written out by Copy and by the Services menu: nothing throws,
    /// both write the same non-empty plain text holding what the message shows, neither writes RTF, Copy writes HTML; Look Up
    /// is handed that plain text with no attribute of Core Text's.
    @Test func everyKindOfMessageCopiesItsSelectedTextWithoutEndingTheApp() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Copy", members: [ListsStore.alice])
        try await store.sync(Self.kinds.indices.map(Self.event))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        let table = window.timeline.table
        let copied = NSPasteboard(name: NSPasteboard.Name("copy-selected-\(UUID().uuidString)"))
        let served = NSPasteboard(name: NSPasteboard.Name("services-selected-\(UUID().uuidString)"))
        var results: [(name: String, copy: String?, services: String?, rich: [Bool], wrote: Bool, lookUp: NSAttributedString?, html: String?)] = []

        // Act
        for index in Self.kinds.indices {
            guard let row = window.timeline.displayed.firstIndex(where: { $0.id == .item(.event(try! EventId("$k\(index)"))) })
                .flatMap({ table.rowView(atRow: $0, makeIfNecessary: true) as? TimelineRowView })
            else {
                results.append((Self.kinds[index].name, nil, nil, [], false, nil, nil))
                continue
            }
            let text = row.textView
            text.copyPasteboard = copied
            text.selectAll(nil)
            text.copy(nil)
            served.clearContents()
            let wrote = text.writeSelection(to: served, types: [.string, .rtf])
            let rich = [copied, served].map { $0.data(forType: .rtf) != nil }
            let lookUp = text.lookUpTextOfSelection
            let html = copied.string(forType: .html)
            results.append((Self.kinds[index].name, copied.string(forType: .string), served.string(forType: .string), rich, wrote, lookUp, html))
        }
        copied.releaseGlobally()
        served.releaseGlobally()
        window.close()
        await store.release()

        // Assert
        #expect(results.count == Self.kinds.count)
        for (index, result) in results.enumerated() {
            let shows = Self.kinds[index].shows
            #expect(result.wrote && result.copy != nil && result.copy == result.services, "\(result.name): \(result)")
            #expect(result.copy.map { !$0.isEmpty && (shows.isEmpty || $0.contains(shows)) } == true, "\(result.name): \(String(describing: result.copy))")
            #expect(result.rich == [false, false], "\(result.name): rich \(result.rich)")
            #expect(result.lookUp.map { $0.isEqual(to: NSAttributedString(string: result.copy ?? "")) } == true, "\(result.name): Look Up")
            #expect(result.html.map { shows.isEmpty || $0.contains(shows) } == true, "\(result.name): HTML \(String(describing: result.html))")
        }
    }
}
