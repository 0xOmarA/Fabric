import AppKit
import FabricComponents
import FabricUI
import Testing

/// The conversation name keeps its room before the header's controls do (A148: at a 760 pt window the name got about
/// 85 pt, "Movin…", while six controls kept about 380). Each test names the mistake it fails on.
@MainActor
struct HeaderNameRoomTests {
    /// A room's header content named `name`, with its people, bell, find and More.
    static func room(named name: String) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: name, kind: .privateRoom, star: .off, notEncrypted: true, topic: "",
            members: HeaderMembers(faces: ["@ava:example.org", "@ben:example.org", "@maya:example.org"].map { AvatarContent.person($0) }, count: 12),
            alerts: .alerting, tabs: .all, conversation: "!room:example.org", details: .offered, find: true, call: .hidden)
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
        // Arrange
        let long = Self.room(named: "Moving the quarterly planning review to Thursday afternoon")
        let short = Self.room(named: "design")

        // Act
        let narrow = Self.header(long, width: 470)
        let narrower = Self.header(long, width: 400)
        let wide = Self.header(long, width: 1_000)
        let shortNarrow = Self.header(short, width: 470)

        // Assert
        #expect(narrow.nameFrame.frame.width >= ConversationHeaderChrome.nameFloor, "\(narrow.nameFrame)")
        #expect(narrower.nameFrame.frame.width >= ConversationHeaderChrome.nameFloor, "\(narrower.nameFrame)")
        #expect(!narrow.more.isHidden && !narrower.more.isHidden)
        #expect(!wide.find.isHidden && wide.nameFrame.frame.width > ConversationHeaderChrome.nameFloor)
        #expect(!shortNarrow.find.isHidden, "a short name that fits lost find")
        #expect(shortNarrow.nameFrame.frame.width == shortNarrow.nameFrame.whole)
    }
}
