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
        let store = try await DraftStore.open(
            try TestScratch.newFolder(named: "draft-marks").appending(path: "ui.sqlite"), sealing: DraftStoreTests.SwitchableKey())
        let account = ComposerFixture.account
        let other = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let (main, thread, sending) = (try RoomId("!main:example.org"), try RoomId("!thread:example.org"), try RoomId("!sending:example.org"))
        let words = RichDocument(blocks: [.paragraph([.text("not yet")])])

        try await store.save(words, for: TimelineKey(account: account, room: main, thread: .main))
        try await store.save(words, for: TimelineKey(account: account, room: thread, thread: .thread(root: try EventId("$root:example.org"))))
        try await store.markSending(words, as: TransactionId.generate(), for: TimelineKey(account: account, room: sending, thread: .main))
        try await store.save(words, for: TimelineKey(account: other, room: try RoomId("!elsewhere:example.org"), thread: .main))
        let rooms = try await store.roomsWithDrafts(of: account)

        #expect(rooms == [main, thread])
    }

    /// A row with a draft draws the pencil first in its trailing slot and speaks "draft"; the selected row, whose
    /// composer holds the draft, draws none.
    @Test func aDraftRowShowsAndSpeaksThePencil() throws {
        let item = try SidebarListTests.item("Reading circle")
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: 28))
        let selected = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: 28))

        row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), draft: true)
        selected.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), draft: true)
        selected.isSelected = true
        for view in [row, selected] {
            view.layoutSubtreeIfNeeded()
        }
        let marks = [TrailingMark.marks(of: item, draft: true), TrailingMark.marks(of: item, draft: false)]

        #expect(marks == [[.draft], []])
        #expect(row.partFrames.trailing.count == 1)
        #expect(row.spokenLabel?.hasSuffix(", " + L10n.a11yRoomDraft()) == true)
        #expect(selected.partFrames.trailing.isEmpty && selected.spokenLabel?.hasSuffix(L10n.a11yRoomDraft()) == false)
    }

    @Test func aDraftPressBelongsOnlyToTheVisiblePencil() throws {
        let first = try SidebarListTests.item("Kitchen")
        let second = try SidebarListTests.item("Garden")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 130), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let row = RoomListRowView(frame: CGRect(x: 0, y: 45, width: 300, height: 28))
        window.contentView?.addSubview(row)
        var opened: [RoomId] = []
        row.resumeDraft = { opened.append($0) }
        func pencil(for item: RoomListItem) throws -> NSButton {
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US"), avatars: RecordingRoomAvatars(), draft: true)
            row.layoutSubtreeIfNeeded()
            let frame = try #require(row.partFrames.trailing.first)
            let point = row.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
            return try #require(window.contentView?.hitTest(point) as? NSButton)
        }
        let previous = try pencil(for: first)
        row.isSelected = true
        row.isSelected = false
        _ = try pencil(for: first)
        let next = try pencil(for: second)
        previous.performClick(nil)
        #expect(opened.isEmpty)
        next.performClick(nil)
        #expect(opened == [second.id])
    }
}
