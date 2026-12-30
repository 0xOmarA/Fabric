import AppKit
@testable import FabricAppRole
import FabricCore
import FabricRichText
import FabricTestViews
import FabricUI
import Testing

/// A Sent row and its spoken text share the same short preview.
@MainActor
struct SentPreviewLineTests {
    static let font = NSFont.systemFont(ofSize: 15)

    /// Names Alice and the design room.
    struct Names: MentionNameLookup {
        func name(for target: MentionTarget) -> MentionName {
            switch target {
            case .user(let user) where user.rawValue == "@alice:example.org": .known(UserText("Alice"))
            case .room: .known(UserText("design"))
            default: .unknown
            }
        }
    }

    static func line(_ html: String) -> NSAttributedString {
        SentPreviewLine.text(of: RichContent.document(html: html), names: Names(), font: font, colour: .gray)
    }

    @Test func aHeadingDoesNotHideTheDetailsBelowIt() {
        let messages = [
            "<p><strong>Lists</strong> with nesting</p><ul><li>one</li></ul>",
            "<ul><li>first item</li><li>second</li></ul>",
            "<blockquote><p>Quoted line</p></blockquote><p>after</p>",
            "<pre><code>let a = 1\nlet b = 2</code></pre>",
            "Just this",
            "Top line<br>second line",
            "<strong>Screening</strong><br><br>Orbit<br>Expedition<br>Talk<br>Tea",
            #"<ol start="4"><li>Door</li><li><span data-mx-spoiler>answer</span></li></ol>"#,
            "<details><summary>Results</summary>Not yet announced</details>",
        ]

        let lines = messages.map { SentPreviewLine.plain(Self.line($0)) }

        #expect(lines == [
            "Lists with nesting\n•\u{00a0}one", "•\u{00a0}first item\n•\u{00a0}second", "Quoted line\nafter",
            "let a = 1\nlet b = 2", "Just this", "Top line\nsecond line", "Screening\nOrbit\nExpedition\nTalk…",
            "4.\u{00a0}Door\n5.\u{00a0}[Spoiler]", "Results…"
        ])
    }

    @Test func theStyledLineAndItsSpokenTextKeepSpoilersClosed() {
        let line = Self.line(#"<strong>Clue</strong> <span data-mx-spoiler="final"><code>hidden</code></span> and <span data-mx-spoiler>answer</span>"#)
        #expect(line.string == "Clue [Spoiler for final] and [Spoiler]")
        #expect(SentPreviewLine.plain(line) == line.string)
    }

    /// Bold words stay bold and inline code is a chip of its code; pills read as the transcript's, a link as its
    /// words, and a person this Mac does not know as their user ID.
    @Test func inlineStylesStayAndPillsReadAsTheTranscripts() throws {
        let html = #"<strong>Release</strong> <code>v1</code> for <a href="https://matrix.to/#/@alice:example.org">Al</a>, "#
            + #"<a href="https://matrix.to/#/@zed:example.org">Z</a> in <a href="https://matrix.to/#/#design:example.org">d</a>: "#
            + #"<a href="https://example.com">the notes</a>"#

        let line = Self.line(html)
        let runs = line.displayRuns
        let bold = try #require(runs.first?.font)
        let chips = runs.compactMap { run in
            run.attachment == nil ? nil : run.attributes[SentPreviewLine.codeKey] as? String
        }

        #expect(SentPreviewLine.plain(line) == "Release v1 for @Alice, @zed:example.org in #design: the notes")
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(chips == ["v1"])
    }
}
