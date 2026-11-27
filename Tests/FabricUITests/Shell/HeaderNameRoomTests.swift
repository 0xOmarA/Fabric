
/// The topic beside a long name (C-414: a 70-character name took the whole header and the topic was not drawn, while a
/// short name showed it). Each test names the mistake it fails on.
@MainActor
struct HeaderTopicRoomTests {
    /// A room named `name` whose topic holds its instructions.
    static func room(named name: String) -> ConversationHeaderContent {
        ConversationHeaderContent(
            name: name, kind: .privateRoom, star: .off, notEncrypted: false, topic: "Read the pinned guide before posting: https://example.org/guide",
            members: HeaderMembers(faces: ["@ava:example.org"].map { AvatarContent.person($0) }, count: 3),
            alerts: .alerting, tabs: .all, conversation: "!room:example.org", details: .offered, find: true, call: .hidden)
    }

    /// Mistake: a long name taking all the room so the topic vanishes; or a long name cut under its floor for it; or a
    /// card under 600 pt drawing a topic.
    @Test func aLongNameLeavesTheTopicItsReserve() {
        // Arrange
        let long = Self.room(named: "Moving the quarterly planning review to Thursday afternoon with the regional leads")

        // Act
        let wide = HeaderNameRoomTests.header(long, width: 900)
        let narrow = HeaderNameRoomTests.header(long, width: 560)

        // Assert
        #expect(!wide.topic.isHidden, "a long name hid the topic")
        #expect(wide.topic.frame.width >= ConversationHeaderView.topicMinimum, "\(wide.topic.frame)")
        #expect(wide.nameFrame.frame.width >= ConversationHeaderChrome.nameFloor, "\(wide.nameFrame)")
        #expect(narrow.topic.isHidden)
    }
}
