import AppKit
import FabricComponents
import FabricUI
import Testing

/// The conversation name keeps its room before the header's controls do (A148: at a 760 pt window the name got about
/// 85 pt, "Movin…", while six controls kept about 380). Each test names the mistake it fails on.
@MainActor
struct HeaderNameRoomTests {
    /// A room's header content named `name`, with its people, bell, find and More.
    static func room(named name: String, tail: String? = nil) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: name, kind: .privateRoom, star: .off, notEncrypted: true,
            members: HeaderMembers(faces: ["@ava:example.org", "@ben:example.org", "@maya:example.org"].map { AvatarContent.person($0) }, count: 12),
            alerts: .alerting, tabs: .all, conversation: "!room:example.org", details: .offered, find: true, call: .hidden, titleTail: tail)
    }

    /// Another room can have the same suffix. Keep the project name and
    /// the privacy wording together before spending space on portraits.
    @Test func openingAThreadKeepsTheProjectNameAndPrivacyTogether() throws {
        let content = Self.room(named: "Lantern journal", tail: "journal")
        let header = Self.header(content, width: 900)
        let whole = header.nameFrame.whole
        let badge = try #require(header.notEncryptedBadgeFrame)
        let people = header.facepileBox.frame
        for width in [490, 400, 440, 510, 900] {
            header.frame.size.width = CGFloat(width)
            header.layoutSubtreeIfNeeded()
            #expect(header.nameFrame.frame.width.rounded(.up) >= whole)
            #expect(!header.facepileBox.isHidden && !header.find.isHidden)
            let privacy = try #require(header.notEncryptedBadgeFrame)
            #expect(header.titleButton.frame.contains(privacy))
            #expect(privacy.maxX < header.facepileBox.frame.minX)
            if width >= 490 { #expect(privacy.width == badge.width) }
            if width == 900 { #expect(header.facepileBox.frame == people) }
        }
    }

    /// A header `width` wide showing `content`, laid out.
    static func header(_ content: ConversationHeaderContent, width: CGFloat) -> ConversationHeaderView {
        let header = ConversationHeaderView()
        header.frame = CGRect(x: 0, y: 0, width: width, height: ConversationHeaderView.height)
        header.show(content)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// Mistake: a long name cut to a few letters in the conversation card of a 760 pt window while every control keeps
    /// its place; or a control dropped while there is room for the name (a wide header, a short name).
    @Test func theNameKeepsItsFloorBeforeTheControlsDo() {
        let long = Self.room(named: "Moving the quarterly planning review to Thursday afternoon")
        let short = Self.room(named: "design")

        let narrow = Self.header(long, width: 470)
        let narrower = Self.header(long, width: 400)
        let wide = Self.header(long, width: 1_000)
        let shortNarrow = Self.header(short, width: 470)

        #expect(narrow.nameFrame.frame.width >= ConversationHeaderChrome.nameFloor, "\(narrow.nameFrame)")
        #expect(narrower.nameFrame.frame.width >= ConversationHeaderChrome.nameFloor, "\(narrower.nameFrame)")
        #expect(!narrow.more.isHidden && !narrower.more.isHidden)
        #expect(!wide.find.isHidden && wide.nameFrame.frame.width > ConversationHeaderChrome.nameFloor)
        #expect(!shortNarrow.find.isHidden, "a short name that fits lost find")
        #expect(shortNarrow.nameFrame.frame.width == shortNarrow.nameFrame.whole)
    }
}
