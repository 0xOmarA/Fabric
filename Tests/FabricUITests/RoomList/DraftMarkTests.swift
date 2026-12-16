import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing
@testable import FabricUI

/// A conversation holding an unsent draft is marked in the sidebar (C-241).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DraftMarkTests {
    /// The drafts file names the rooms with a draft in the room or a thread, and leaves out a room whose draft a send
    /// already took and another account's draft.
    @Test func theDraftsFileNamesRoomsWithUnsentWords() async throws {
        // Arrange
        let store = try await DraftStore.open(
            try TestScratch.newFolder(named: "draft-marks").appending(path: "ui.sqlite"), sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let other = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let (main, thread, sending) = (try RoomId("!main:example.org"), try RoomId("!thread:example.org"), try RoomId("!sending:example.org"))
        let words = RichDocument(blocks: [.paragraph([.text("not yet")])])

        // Act
        try await store.save(words, for: TimelineKey(account: account, room: main, thread: .main))
        try await store.save(words, for: TimelineKey(account: account, room: thread, thread: .thread(root: try EventId("$root:example.org"))))
        try await store.markSending(words, as: TransactionId.generate(), for: TimelineKey(account: account, room: sending, thread: .main))
        try await store.save(words, for: TimelineKey(account: other, room: try RoomId("!elsewhere:example.org"), thread: .main))
        let rooms = try await store.roomsWithDrafts(of: account)

        // Assert
        #expect(rooms == [main, thread])
    }

    /// A row with a draft draws the pencil first in its trailing slot and speaks "draft"; the selected row, whose
    /// composer holds the draft, draws none.
    @Test func aDraftRowShowsAndSpeaksThePencil() throws {
        // Arrange
        let item = try SidebarListTests.item("Reading circle")
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: 28))
        let selected = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: 28))

        // Act
        row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), draft: true)
        selected.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), draft: true)
        selected.isSelected = true
        for view in [row, selected] {
            view.layoutSubtreeIfNeeded()
        }
        let marks = [TrailingMark.marks(of: item, draft: true), TrailingMark.marks(of: item, draft: false)]

        // Assert
        #expect(marks == [[.draft], []])
        #expect(row.partFrames.trailing.count == 1)
        #expect(row.spokenLabel?.hasSuffix(", " + L10n.a11yRoomDraft()) == true)
        #expect(selected.partFrames.trailing.isEmpty && selected.spokenLabel?.hasSuffix(L10n.a11yRoomDraft()) == false)
    }
}
