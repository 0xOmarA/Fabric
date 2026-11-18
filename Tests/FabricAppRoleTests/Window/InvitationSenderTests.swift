import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who an invitation is from (hostile-input A6), in the composed window over a table of hostile invitations: the bar
/// in the composer's place and the invitation's sidebar row always show the inviter's user ID beside the name the
/// invitation gives them; the bar warns when that name or picture is a known person's under another ID, and says when
/// the account shares no conversation with them; a direct-chat invitation is titled by its inviter ("Invitation from …"), never by the name its
/// room carries; and no picture another server holds is fetched before Accept.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitationSenderTests {
    /// The person posing as Alice.
    static let mallory = "@mallory:evil.test"
    /// Alice's real picture, on the account's own server.
    static let alicePicture = "mxc://fabric.test/alice-face"

    /// One invitation of the table and what the window must show for it.
    struct Hostile {
        /// What the invitation tries.
        let label: String
        /// Its room.
        let room: RoomId
        /// The inviter.
        let inviter: String
        /// The inviter's member content in the stripped state, nil for none.
        let inviterContent: String?
        /// Whether the invitation says it opens a direct chat.
        let direct: Bool
        /// The room's name in the stripped state.
        let roomName: String
        /// The room's picture in the stripped state, nil for none.
        let roomPicture: String?
        /// The bar's first line, bidirectional isolates removed.
        let caption: String
        /// The bar's warning, nil for none.
        let warning: String?
        /// Whether the bar says the account shares no conversation with the inviter.
        let firstContact: Bool
        /// The row's title.
        let title: String

        /// The stripped state of the invitation.
        var stripped: [String] {
            var events = [
                #"{"type":"m.room.name","state_key":"","sender":"\#(inviter)","content":{"name":"\#(roomName)"}}"#,
                #"{"type":"m.room.join_rules","state_key":"","sender":"\#(inviter)","content":{"join_rule":"invite"}}"#,
            ]
            if let roomPicture {
                events.append(#"{"type":"m.room.avatar","state_key":"","sender":"\#(inviter)","content":{"url":"\#(roomPicture)"}}"#)
            }
            if let inviterContent {
                events.append(#"{"type":"m.room.member","state_key":"\#(inviter)","sender":"\#(inviter)","content":\#(inviterContent)}"#)
            }
            events.append(
                #"{"type":"m.room.member","state_key":"\#(AppScene.me.rawValue)","sender":"\#(inviter)","content":{"membership":"invite"\#(direct ? #","is_direct":true"# : "")}}"#)
            return events
        }
    }

    /// The table: Mallory under Alice's name, under her picture, under her user ID as a name, with a long name and with
    /// a picture on his own server; Alice herself; and a stranger under a name of their own.
    static func table() throws -> [Hostile] {
        let long = String(repeating: "Alice ", count: 40).trimmingCharacters(in: .whitespaces)
        return [
            Hostile(
                label: "Alice's name, a direct chat named for her with her picture", room: try RoomId("!byname:evil.test"), inviter: mallory,
                inviterContent: #"{"membership":"join","displayname":"Alice Smith"}"#, direct: true, roomName: "Alice Smith (work)",
                roomPicture: alicePicture, caption: "Alice Smith (\(mallory)) invited you",
                warning: "This is not the Alice Smith you know. Their ID is \(mallory).", firstContact: true, title: "Invitation from Alice Smith"),
            Hostile(
                label: "Alice's picture and no name", room: try RoomId("!bypicture:evil.test"), inviter: mallory,
                inviterContent: #"{"membership":"join","avatar_url":"\#(alicePicture)"}"#, direct: false, roomName: "Planning", roomPicture: nil,
                caption: "\(mallory) invited you", warning: "This is not the Alice Smith you know. Their ID is \(mallory).", firstContact: true,
                title: "Planning"),
            Hostile(
                label: "a long name", room: try RoomId("!long:evil.test"), inviter: mallory,
                inviterContent: #"{"membership":"join","displayname":"\#(long)"}"#, direct: false, roomName: "Long", roomPicture: nil,
                caption: "\(String(long.prefix(31)))… (\(mallory)) invited you", warning: nil, firstContact: true, title: "Long"),
            Hostile(
                label: "a picture his own server holds, in a direct chat", room: try RoomId("!farpicture:evil.test"), inviter: mallory,
                inviterContent: #"{"membership":"join","displayname":"M","avatar_url":"mxc://evil.test/face"}"#, direct: true, roomName: "Hello",
                roomPicture: "mxc://evil.test/room", caption: "M (\(mallory)) invited you", warning: nil, firstContact: true, title: "Invitation from M"),
            Hostile(
                label: "Alice's name with a Cyrillic A", room: try RoomId("!cyrillic:evil.test"), inviter: "@cyrillic:evil.test",
                inviterContent: #"{"membership":"join","displayname":"\#u{0410}lice Smith"}"#, direct: false, roomName: "Plans",
                roomPicture: nil, caption: "\u{0410}lice Smith (@cyrillic:evil.test) invited you",
                warning: "This is not the Alice Smith you know. Their ID is @cyrillic:evil.test.", firstContact: true, title: "Plans"),
            Hostile(
                label: "Alice's name with a zero-width space", room: try RoomId("!zwsp:evil.test"), inviter: "@zwsp:evil.test",
                inviterContent: #"{"membership":"join","displayname":"Alice\#u{200B} Smith"}"#, direct: false, roomName: "Notes",
                roomPicture: nil, caption: "Alice Smith (@zwsp:evil.test) invited you",
                warning: "This is not the Alice Smith you know. Their ID is @zwsp:evil.test.", firstContact: true, title: "Notes"),
            Hostile(
                label: "Alice herself", room: try RoomId("!alice:fabric.test"), inviter: AppScene.alice.rawValue,
                inviterContent: #"{"membership":"join","displayname":"Alice Smith"}"#, direct: false, roomName: "Book Club", roomPicture: nil,
                caption: "Alice Smith (\(AppScene.alice.rawValue)) invited you", warning: nil, firstContact: false, title: "Book Club"),
            Hostile(
                label: "a stranger with a name of their own", room: try RoomId("!zed:elsewhere.test"), inviter: "@zed:elsewhere.test",
                inviterContent: #"{"membership":"join","displayname":"Zed"}"#, direct: false, roomName: "Zed's room", roomPicture: nil,
                caption: "Zed (@zed:elsewhere.test) invited you", warning: nil, firstContact: true, title: "Zed's room"),
        ]
    }

    /// Each invitation of the table, selected in the window: the bar's lines, what VoiceOver reads of it, the row's
    /// title, the ID after the compact row's name and in what VoiceOver reads of the row, and no request for a picture
    /// another server holds.
    @Test func everyInvitationShowsWhoSentItByID() async throws {
        // Arrange
        let table = try Self.table()
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Smith", avatar: Self.alicePicture, in: try RoomId("!room0:fabric.test"), of: account.key)
            for hostile in table {
                try await scene.invite(to: hostile.room, stripped: hostile.stripped, in: account.key)
            }
        }
        await open.waitUntilOwned()
        let list = open.session.list

        // Act
        var seen: [(Hostile, StandingBarContent?, String?, String?, String?, RoomAvatar?)] = []
        for hostile in table {
            await open.openRoom(hostile.room)
            await open.scene.settle {
                if case .bar(let content) = open.window.pane.standing { content.buttons == [.accept, .decline, .block] && content.invitation != nil } else { false }
            }
            await open.scene.settle { SidebarPresenceCompositionTests.row(of: hostile.room, in: list) != nil }
            let row = SidebarPresenceCompositionTests.row(of: hostile.room, in: list)
            let item = list.displayed.first { $0.id == hostile.room }
            seen.append(
                (
                    hostile, open.window.pane.standingBar?.shown, open.window.pane.standingBar?.line.accessibilityLabel(), row?.suffixText,
                    row?.spokenLabel, item?.avatar
                ))
        }
        let titles = list.displayed.map { (id: $0.id, title: RoomListText.title($0.title, locale: Locale(identifier: "en_US_POSIX"))) }
        let media = open.scene.transport.paths(.get, prefix: "/_matrix/client/v1/media") + open.scene.transport.paths(.get, prefix: "/_matrix/media")
        await open.close()

        // Assert
        for (hostile, bar, spoken, suffix, rowSpoken, avatar) in seen {
            let lines = bar.map { Self.plain($0.line).components(separatedBy: "\n") } ?? []
            let expected = [hostile.caption] + [hostile.warning, hostile.firstContact ? "You have no conversations with this person." : nil].compactMap { $0 }
            #expect(lines == expected, "\(hostile.label)")
            #expect(spoken.map(Self.plain) == expected.joined(separator: "\n"), "\(hostile.label)")
            #expect(suffix == hostile.inviter, "\(hostile.label)")
            #expect(rowSpoken.map(Self.plain)?.contains(hostile.inviter) == true, "\(hostile.label): \(rowSpoken ?? "")")
            #expect(titles.first { $0.id == hostile.room }.map { Self.plain($0.title) } == hostile.title, "\(hostile.label)")
            if hostile.roomPicture?.hasPrefix("mxc://evil.test") == true || hostile.label.contains("own server") {
                #expect(avatar == RoomAvatar.none, "\(hostile.label)")
            }
        }
        #expect(media.filter { $0.contains("evil.test") }.isEmpty, "\(media)")
    }

    /// `text` without the bidirectional isolates the strings put round names.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }
}
