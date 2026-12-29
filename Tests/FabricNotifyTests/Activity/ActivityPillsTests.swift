import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricNotify

/// An Activity preview says where its person and room pills are, as "@Name" and "#room", and nothing a sender typed
/// passes for one.
struct ActivityPillsTests {
    @Test func anActivityPreviewKeepsListBoundariesAndALateMentionWithoutRevealingSpoilers() throws {
        let me = try UserId("@me:example.org")
        let names = ActivityPills.Names(people: [me], names: [me.rawValue: UserText("Maya Lee")], rooms: [:], own: me)
        let words = ProjectionVocabulary(spoiler: "Spoiler", hiddenSpoiler: "Hidden", quote: "Quote", codeBlock: "Code", listItem: "Item")
        let html = "<p>" + String(repeating: "🪴 Plans ", count: 24) + "courier " + String(repeating: " Plans ", count: 73) + "</p>"
            + #"<ul><li>Paper</li><li>Ink</li></ul><p><span data-mx-spoiler>Surprise</span> Ask <a href="https://matrix.to/#/@me:example.org">Maya Lee</a> today.</p>"#
        let text = PlainProjection.activityText(of: RichContent.document(html: html), vocabulary: words, names: names, near: names.ownMention)
        let (preview, pills) = ActivityPills.split(text.revealForDisplay(), names: names)
        #expect(preview.contains("courier") && preview.contains("… ") && preview.count <= 2 * PlainProjection.notificationLimit)
        #expect(preview.contains("•\u{00a0}Paper •\u{00a0}Ink"))
        #expect(!preview.contains("Surprise") && preview.contains("Spoiler"))
        let pill = try #require(pills.first)
        #expect(pill.isOwnMention && pill.target == .user(me))
        #expect((preview as NSString).substring(with: NSRange(pill.range)) == "@Maya Lee")
    }

    /// A named person reads "@Name", an unnamed one their ID, a named room its words; each lands where the text shows it,
    /// and the text keeps no mark.
    @Test func mentionsComeBackAsRangesOfTheirWords() throws {
        let html = #"<p><a href="https://matrix.to/#/@ana:example.org">Ana</a> and <a href="https://matrix.to/#/@bo:example.org">bo</a> see "#
            + #"<a href="https://matrix.to/#/!d:example.org">d</a></p>"#
        let document = RichContent.document(html: html)
        let mentioned = [try UserId("@ana:example.org"), try UserId("@bo:example.org")]
        let room = try MentionTarget.room(.id(RoomId("!d:example.org")), via: [])
        let names = ActivityPills.Names(people: mentioned, names: ["@ana:example.org": UserText("Ana Lee")], rooms: [room: UserText("#design")], own: mentioned[0])

        let marked = PlainProjection.text(of: document, for: .searchResult, names: names)
        let (message, pills) = ActivityPills.split(.text(marked), names: names)
        let text = if case .text(let words) = message { words.revealForDisplay() } else { "" }
        let pillWords = pills.map { (text as NSString).substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }

        #expect(text == "@Ana Lee and @bo:example.org see #design")
        #expect(pillWords == ["@Ana Lee", "@bo:example.org", "#design"])
        #expect(pills.map(\.isOwnMention) == [true, false, false])
        #expect(pills.map(\.target) == [.user(mentioned[0]), .user(mentioned[1]), room])
    }

    @Test func peopleWithTheSameNameKeepTheirOwnMentionStyles() throws {
        let alice = try UserId("@alice:example.org")
        let other = try UserId("@other:example.org")
        let names = ActivityPills.Names(people: [other, alice], names: [alice.rawValue: UserText("Alex"), other.rawValue: UserText("Alex")], rooms: [:], own: alice)
        let document = RichContent.document(html: #"<a href="https://matrix.to/#/@other:example.org">Alex</a> and <a href="https://matrix.to/#/@alice:example.org">Alex</a>"#)
        let marked = PlainProjection.text(of: document, for: .searchResult, names: names)
        let (plain, pills) = ActivityPills.split(marked.revealForDisplay(), names: names)

        #expect(plain == "@Alex and @Alex")
        #expect(pills == [.init(range: 0..<5, isOwnMention: false, target: .user(other)), .init(range: 10..<15, isOwnMention: true, target: .user(alice))])
    }

    /// Marks a sender typed around other words draw no pill and leave the text; a pill the length cut short still
    /// starts one.
    @Test func typedMarksDrawNothingAndACutPillStillShows() throws {
        let ana = try UserId("@ana:example.org")
        let names = ActivityPills.Names(people: [ana], names: [ana.rawValue: UserText("Ana Lee")], rooms: [:], own: nil)
        let forged = "\u{E100}fake\u{E001} hi"
        let cut = "hi \u{E100}@Ana"

        let (forgedText, forgedPills) = ActivityPills.split(forged, names: names)
        let (cutText, cutPills) = ActivityPills.split(cut, names: names)

        #expect(forgedText == "fake hi" && forgedPills.isEmpty)
        #expect(cutText == "hi @Ana" && cutPills == [.init(range: 3..<7, isOwnMention: false, target: .user(ana))])
    }
}
