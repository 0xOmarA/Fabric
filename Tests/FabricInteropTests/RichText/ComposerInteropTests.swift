import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What Fabric's composer sends, as an independent client reads it (ES 4.1 "Rich text out, Markdown shortcuts,
/// mentions"; C98).
///
/// The composer's text goes through `MarkdownShortcuts` (as typed) and `OutgoingText`; the resulting content
/// is sent to tuwunel with the sender's token over raw HTTP (Fabric's send pipeline is a later package), and
/// a nio user in the room reads the events back from tuwunel. nio's own event parser supplies `body`, and the
/// spec's `m.room.message$m.text` schema (Python `jsonschema`) checks every event as received. The body is the visible
/// text for every draft but a spoiler's, whose body is the spec's `[Spoiler]` fallback (`SpoilerInteropTests`).
@Suite(.scratchDirectory) struct ComposerInteropTests {
    /// The C98 corpus and a few formatted drafts, none with a spoiler, sent by Fabric and read by nio: nio receives
    /// exactly the visible text as `body`, plain drafts carry no `format`, formatted drafts carry `matrix.to` links for
    /// pills and the pill's user in `m.mentions`, and every event validates against the spec schema.
    ///
    /// The 100 KB run of `(` is typed in full by the unit test `adversarialComposerTextIsSentExactlyAsTyped`;
    /// here its longest prefix that fits a 64 KiB event (60,000 characters) goes over the wire.
    @Test func adversarialComposerCorpusSendsVisibleText() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "richtext")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let room = try await nio.createRoom(name: "composer", invite: [alice.userID])
            try await ComposerTraffic.join(room, as: alice, on: instance)
            let typed = ["%(message)s", "[a]:[b]", "<client>", "$5 and $10", "$$x$$", String(repeating: "(", count: 60_000)]
            let drafts =
                typed.map { ComposerDraft(draft: MarkdownShortcuts.document(typing: $0, settings: .standard), visible: $0) } + [
                    ComposerDraft(draft: MarkdownShortcuts.document(typing: "**bold** and snake_case_name", settings: .standard), visible: "bold and snake_case_name"),
                    ComposerDraft(
                        draft: RichDocument(blocks: [.paragraph([.text("hi "), .mention(.user(bob.userID), [.text("Bob")]), .text(" see https://example.org/a_b")])]),
                        visible: "hi Bob see https://example.org/a_b"),
                ]
            let contents = drafts.map { OutgoingText(draft: $0.draft, names: NoMentionNames()).messageContent(.text).jsonValue() }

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
            for (draft, event) in zip(drafts, sent) {
                let message = try #require(byEvent[event.rawValue])
                #expect(message.nioBody == draft.visible, "nio body for \(draft.visible.prefix(40))")
            }
            for event in sent.prefix(typed.count) {
                let content = try #require(byEvent[event.rawValue]?.source[member: "content"])
                #expect(content[member: "format"] == nil)
                #expect(content[member: "formatted_body"] == nil)
            }
            let pill = try #require(sent.last.flatMap { byEvent[$0.rawValue] })
            #expect(pill.source[member: "content"]?[member: "m.mentions"] == ["user_ids": [.string(bob.userID.rawValue)]])
            let formatted = try #require(pill.source[member: "content"]?[member: "formatted_body"])
            #expect(formatted == .string("hi <a href=\"https://matrix.to/#/\(bob.userID.rawValue)\">Bob</a> see <a href=\"https://example.org/a_b\">https://example.org/a_b</a>"))
            #expect(verdicts.count == received.count)
            #expect(verdicts.allSatisfy { $0.isEmpty }, "\(verdicts.filter { !$0.isEmpty }.prefix(3))")
        }
    }

    /// The owner's report of 2026-11-23: quotes the message box makes reach nio as quotes. Own text, an empty line and a
    /// quote; a quote whose last line is empty; a quote between two lines of own text with empty lines around it: each
    /// arrives with `<blockquote>` in `formatted_body` and its quoted line starting with `> ` in nio's `body`, and
    /// validates against the spec schema.
    @Test func quotesReachThePeerAsQuotes() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "richtext")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let room = try await nio.createRoom(name: "quotes", invite: [alice.userID])
            try await ComposerTraffic.join(room, as: alice, on: instance)
            let drafts: [(draft: RichDocument, body: String, html: String)] = [
                (MarkdownShortcuts.document(typing: "mine\n\n> quoted", settings: .standard), "mine\n\n> quoted", "<p>mine</p><blockquote>quoted</blockquote>"),
                (RichDocument(blocks: [.quote([.paragraph([.text("quoted"), .lineBreak])])]), "> quoted", "<blockquote>quoted</blockquote>"),
                (
                    RichDocument(blocks: [.paragraph([.text("Hi,"), .lineBreak]), .quote([.paragraph([.text("quoted"), .lineBreak])]), .paragraph([.text("mine")])]),
                    "Hi,\n\n> quoted\n\nmine", "<p>Hi,</p><blockquote>quoted</blockquote><p>mine</p>"
                ),
            ]

            // Act
            var sent: [EventId] = []
            for draft in drafts {
                let content = OutgoingText(draft: draft.draft, names: NoMentionNames()).messageContent(.text).jsonValue()
                sent.append(try await ComposerTraffic.send(content, to: room, as: alice, on: instance))
            }
            try await nio.syncOnce()
            let received = try await ComposerTraffic.messages(in: room, nio: nio)
            let verdicts = try ComposerTraffic.schemaVerdicts(received.map(\.source))
            await nio.stop()

            // Assert
            let byEvent = Dictionary(received.map { ($0.eventId, $0) }, uniquingKeysWith: { first, _ in first })
            for (draft, event) in zip(drafts, sent) {
                let message = try #require(byEvent[event.rawValue])
                #expect(message.nioBody == draft.body)
                #expect(message.source[member: "content"]?[member: "format"] == .string("org.matrix.custom.html"))
                #expect(message.source[member: "content"]?[member: "formatted_body"] == .string(draft.html))
            }
            #expect(verdicts.allSatisfy { $0.isEmpty }, "\(verdicts.filter { !$0.isEmpty }.prefix(3))")
        }
    }

    /// A pasted tab keeps a message's formatting (owner-1123-B): a quote with a table row and bold, inline code and a
    /// code block each holding a tab reach nio with the tab in `formatted_body` and in nio's `body`.
    @Test func tabsReachThePeerInsideFormattedText() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "richtext")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let room = try await nio.createRoom(name: "tabs", invite: [alice.userID])
            try await ComposerTraffic.join(room, as: alice, on: instance)
            let drafts: [(draft: RichDocument, body: String, html: String)] = [
                (
                    RichDocument(blocks: [.quote([.paragraph([.styled(.bold, [.text("name")]), .text("\tvalue")])])]), "> name\tvalue",
                    "<blockquote><strong>name</strong>\tvalue</blockquote>"
                ),
                (RichDocument(blocks: [.paragraph([.styled(.code, [.text("a\tb")])])]), "a\tb", "<code>a\tb</code>"),
                (RichDocument(blocks: [.codeBlock(.unspecified, UserText("\tindented"))]), "```\n\tindented\n```", "<pre><code>\tindented</code></pre>"),
            ]

            // Act
            var sent: [EventId] = []
            for draft in drafts {
                let content = OutgoingText(draft: draft.draft, names: NoMentionNames()).messageContent(.text).jsonValue()
                sent.append(try await ComposerTraffic.send(content, to: room, as: alice, on: instance))
            }
            try await nio.syncOnce()
            let received = try await ComposerTraffic.messages(in: room, nio: nio)
            await nio.stop()

            // Assert
            let byEvent = Dictionary(received.map { ($0.eventId, $0) }, uniquingKeysWith: { first, _ in first })
            for (draft, event) in zip(drafts, sent) {
                let message = try #require(byEvent[event.rawValue])
                #expect(message.nioBody == draft.body)
                #expect(message.source[member: "content"]?[member: "formatted_body"] == .string(draft.html))
            }
        }
    }
}

/// A composer draft and the text it shows.
struct ComposerDraft: Sendable {
    /// The composer's document.
    let draft: RichDocument
    /// What the composer shows, which the receiver must get as `body`.
    let visible: String
}

/// One message as nio read it.
struct ReceivedMessage: Sendable {
    /// The event ID.
    let eventId: String
    /// The `body` nio's parser produced.
    let nioBody: String?
    /// The event as received.
    let source: JSONValue
}

/// The raw traffic of the composer test.
enum ComposerTraffic {
    /// Joins `room` as `account`.
    static func join(_ room: RoomId, as account: TestAccount, on instance: TuwunelInstance) async throws {
        let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/join"
        _ = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: account).requiring(status: 200..<300, path: path)
    }

    /// Sends `content` as an `m.room.message` and returns its event ID.
    static func send(_ content: JSONValue, to room: RoomId, as account: TestAccount, on instance: TuwunelInstance) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/send/m.room.message/\(UUID().uuidString)"
        return try await instance.request(RawAdminRequest(method: .put, path: path, body: content), as: account)
            .requiring(status: 200..<300, path: path).document().root.decode(EventId.self, at: "event_id")
    }

    /// The `m.room.message` events of `room` as nio reads them, newest first.
    static func messages(in room: RoomId, nio: NioPeer) async throws -> [ReceivedMessage] {
        let result = try await nio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 50])
        return try result.member("events").elements().compactMap { event in
            guard (try? event.decode(String.self, at: "type")) == "m.room.message" else {
                return nil
            }
            return ReceivedMessage(
                eventId: try event.decode(String.self, at: "event_id"), nioBody: try? event.decode(String.self, at: "body"),
                source: try event.member("source").value())
        }
    }

    /// The schema errors of each event against `m.room.message$m.text.yaml`, empty when it validates.
    static func schemaVerdicts(_ events: [JSONValue]) throws -> [[String]] {
        let environment = HarnessEnvironment.current
        let input = try TestScratch.newFolder(named: "composer-events").appending(path: "events.json")
        try Data(JSONValue.array(events).encoded()).write(to: input)
        let process = Process()
        process.executableURL = environment.python
        process.arguments = ["-c", schemaScript, environment.specDirectory.path(percentEncoded: false), input.path(percentEncoded: false)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return try JSONDocument.parse(Array(data)).root.elements().map { try $0.decode([String].self) }
    }

    /// Validates events against the spec schema with `$ref`s resolved relative to the schema files.
    private static let schemaScript = """
        import json, os, sys, yaml
        from jsonschema import Draft202012Validator
        from referencing import Registry, Resource
        from referencing.jsonschema import DRAFT202012

        spec, path = sys.argv[1], sys.argv[2]
        base = os.path.join(spec, 'event-schemas/schema')

        def retrieve(uri):
            with open(uri[len('file://'):]) as handle:
                return Resource.from_contents(yaml.safe_load(handle), default_specification=DRAFT202012)

        validator = Draft202012Validator({'$ref': 'file://' + os.path.join(base, 'm.room.message$m.text.yaml')}, registry=Registry(retrieve=retrieve))
        with open(path) as handle:
            events = json.load(handle)
        json.dump([sorted(e.message[:200] for e in validator.iter_errors(event))[:5] for event in events], sys.stdout)
        """

    /// One percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// Member access on materialised JSON.
extension JSONValue {
    /// The member `key` of an object, or `nil` for a missing member or a value that is not an object.
    subscript(member key: JSONKey) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[key]
    }
}
