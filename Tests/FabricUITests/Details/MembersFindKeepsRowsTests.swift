import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricUI
import Foundation
import Testing

/// What typing in Find members does to the Members tab, frame by frame (the owner, 18 November: "the app seems to be full
/// of these flickers"): each keystroke takes out the rows of the people it no longer finds and puts back the ones it finds
/// again; every person listed before and after keeps their row's view, configuration and pixels in every frame, and the
/// list never shows a frame with fewer people on screen than the smaller of the results before and after a keystroke.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MembersFindKeepsRowsTests {
    /// The room's members besides the account, each named after their user ID (`ListsStore`: "@anna" is "Anna").
    static let people = ["anna", "andrew", "ann", "annika", "bob", "carol", "dan", "anders", "eve", "frank"]

    /// A completed query shows one empty line below Find members. Clearing it restores the list and keyboard focus.
    @Test func noMatchesCanBeCleared() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!crowd:example.org")
        try await store.join(room, name: "Crowd", members: [try UserId("@anna:example.org")])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let model = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: scheduler, loading: IgnoredMemberLoading())
        let view = DetailsMembersView { _ in }
        let facts = DetailsMemberFacts(own: ListsStore.me, canInvite: true, capabilities: try DetailsMembersFeedTests.capabilities(users: [:]))
        let feed = DetailsMembersFeed(model: model, facts: facts, scheduler: scheduler, clock: store.time.continuous) { view.show($0) }
        view.onFind = { feed.find($0) }
        let window = DetailsMembersViewTests.shown(view, height: 640)
        await frames.run { Self.listed(view).contains("Anna") && !frames.running }

        // Act
        view.findField.stringValue = "no one"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.findField))
        let waitedForRead = view.noMatches == nil && Self.listed(view).contains("Anna")
        await frames.run { view.noMatches != nil && !frames.running }
        view.layoutSubtreeIfNeeded()
        let line = view.noMatches
        let isBelowFind = if view.isFlipped { line?.frame.minY == view.findField.frame.maxY + 8 } else { line?.frame.maxY == view.findField.frame.minY - 8 }
        let onlySearchFeedback = Self.listed(view).isEmpty && !view.rows.contains(.addPeople) && view.readFailure == nil && view.loadingRow == nil
        line?.retry?.performClick(nil)
        await frames.run { Self.listed(view).contains("Anna") && !frames.running }
        let focusRestored = view.findField.currentEditor().map { $0 === window.firstResponder } == true
        withExtendedLifetime(feed) {}
        await store.release()

        // Assert
        #expect(waitedForRead && isBelowFind && onlySearchFeedback)
        #expect(line?.sentence.stringValue == L10n.detailsNoMatchingMembers())
        #expect(line?.retry?.title == L10n.detailsClearMemberSearch())
        #expect(view.findField.stringValue.isEmpty && view.noMatches == nil && Self.listed(view).contains("Anna"))
        #expect(focusRestored)
    }

    /// "a", "an", "ann", back to "an" and to nothing: in every frame of every keystroke, no row both lists keep is
    /// remade, configured again or drawn differently, and the people on screen are never fewer than the smaller of the
    /// results before and after the keystroke: until a keystroke's result arrives the tab rightly keeps the last one,
    /// and an empty or half-drawn frame would show fewer than both.
    @Test func typingInFindMembersTouchesNoRowItKeepsAndNeverEmptiesTheList() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!crowd:example.org")
        try await store.join(room, name: "Crowd", members: try Self.people.map { try UserId("@\($0):example.org") })
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let model = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: scheduler, loading: IgnoredMemberLoading())
        let view = DetailsMembersView { _ in }
        let facts = DetailsMemberFacts(own: ListsStore.me, canInvite: false, capabilities: try DetailsMembersFeedTests.capabilities(users: [:]))
        let feed = DetailsMembersFeed(model: model, facts: facts, scheduler: scheduler, clock: store.time.continuous) { view.show($0) }
        view.onFind = { feed.find($0) }
        let window = DetailsMembersViewTests.shown(view, height: 900)
        await frames.run { Self.listed(view) == Self.found(by: "") && !frames.running }
        view.table.layoutSubtreeIfNeeded()
        let probe = Self.probe(of: view)
        var before = probe.shot()
        let typed = ["a", "an", "ann", "an", ""]
        var findings: [String] = []
        var outcomes: [[String]] = []

        // Act
        var shownBefore = Self.found(by: "").count
        for text in typed {
            let expected = Self.found(by: text)
            let least = min(shownBefore, expected.count, Self.fitting(in: view))
            view.findField.stringValue = text
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.findField))
            var count = 0
            while count < 40, !(Self.listed(view) == expected && !frames.running) {
                await frames.untilRunning()
                frames.refresh()
                view.layoutSubtreeIfNeeded()
                view.table.layoutSubtreeIfNeeded()
                count += 1
                let after = probe.shot()
                findings += probe.changes(from: before, to: after, exempt: []).map { "“\(text)” frame \(count): \($0)" }
                let onScreen = after.shown.keys.filter { $0.base is UserId }.count
                if onScreen < least {
                    findings.append("“\(text)” frame \(count): \(onScreen) people on screen, at least \(least) expected")
                }
                before = after
            }
            outcomes.append(Self.listed(view))
            shownBefore = Self.listed(view).count
        }
        withExtendedLifetime(window) {}
        withExtendedLifetime(feed) {}
        await store.release()

        // Assert
        #expect(outcomes == typed.map(Self.found(by:)))
        #expect(findings.isEmpty, "\(findings)")
    }

    /// The names of the people `text` finds, in the tab's order (by user ID), the account's own row included.
    static func found(by text: String) -> [String] {
        (people + ["me"]).sorted().filter { text.isEmpty || $0.hasPrefix(text) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// The names of the people the tab lists, in order, without the marks that isolate a name.
    static func listed(_ view: DetailsMembersView) -> [String] {
        view.rows.compactMap { row in
            guard case .member(let member) = row else {
                return nil
            }
            return DetailsMembersFeedTests.plain(member.name)
        }
    }

    /// How many member rows fit in the tab's list at once.
    static func fitting(in view: DetailsMembersView) -> Int {
        Int(view.scrollView.contentView.bounds.height / DetailsMetrics.memberRow)
    }

    /// A probe of the tab's rows: one identity per row, a member by user ID, so each rectangle is its own row's.
    static func probe(of view: DetailsMembersView) -> RowRedrawProbe {
        RowRedrawProbe(
            table: view.table, root: view,
            rows: {
                view.rows.enumerated().map { index, row in
                    if case .member(let member) = row { AnyHashable(member.id) } else { AnyHashable("line \(index)") }
                }
            },
            identify: { rowView in
                (rowView.view(atColumn: 0) as? DetailsMemberCell).map { (AnyHashable($0.member.id), $0.configurationCount) }
            })
    }
}
