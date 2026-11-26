import AppKit
import FabricComponents
import FabricCore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// Poll Details (DESIGN.md C44, C66): the message menu offers it while the card shows results, a click on an answer's
/// voters opens it and never votes, and its list shows one group per answer in vote order, then "No Votes", in C66's
/// popover list, which Escape closes.
@MainActor
struct PollDetailsTests {
    /// People.
    static let voters = try! (1...4).map { try UserId("@v\($0):example.org") }

    /// Poll Details displays a kept photo, updates a late photo in place and drops later deliveries when closed.
    @Test func voterAndNonVoterPhotosFollowThePopoverLifetime() throws {
        // Arrange
        let gull = try UserId("@gull:example.org")
        let tern = try UserId("@tern:example.org")
        let gullURI = try MxcUri("mxc://example.org/gull")
        let ternURI = try MxcUri("mxc://example.org/tern")
        let kept = try RoomListAvatarTests.image()
        let late = try RoomListAvatarTests.image()
        let source = SearchPersonPhotoTests.LateAvatars()
        source.kept[gullURI] = kept
        let content = PopoverListContent(title: "Poll Details", groups: [
            PopoverListGroup(title: "Tuesday", count: 1, rows: [PopoverListRow(user: gull.rawValue, name: "Gull", photo: gullURI)]),
            PopoverListGroup(title: "No Votes", count: 1, rows: [PopoverListRow(user: tern.rawValue, name: "Tern", photo: ternURI)]),
        ])
        let list = PopoverListController(content: content, avatars: source)

        // Act
        list.loadViewIfNeeded()
        let before = list.avatarViews.map(\.content)
        let lastView = list.avatarViews.last
        let deliver = source.waiting.first { $0.uri == ternURI }?.deliver
        deliver?(late)
        let after = list.avatarViews.map(\.content)
        let sameView = list.avatarViews.last === lastView
        list.closed()
        deliver?(late)

        // Assert
        #expect(source.waiting.map(\.uri) == [gullURI, ternURI])
        #expect(before == [.photo(kept), .defaultAvatar(userID: tern)])
        #expect(after == [.photo(kept), .photo(late)])
        #expect(sameView)
        #expect(list.avatarViews.map(\.content) == [.personNotKnown, .personNotKnown])
    }

    /// The menu offers Poll Details on an open disclosed poll and on an ended undisclosed one, never on an open
    /// undisclosed one, whose voters stay hidden until it ends; its item reads "Poll Details" before End Poll….
    @Test func pollDetailsIsOfferedWhileResultsShow() throws {
        // Arrange
        let ended = PollState.ended(by: try EventId("$end:example.org"))
        let disclosed = try PollCardTests.poll(tally: PollCardTests.tally([1, 0, 0]))
        let hidden = try PollCardTests.poll(disclosure: .undisclosed, tally: PollCardTests.tally([1, 0, 0]))
        let revealed = try PollCardTests.poll(disclosure: .undisclosed, tally: PollCardTests.tally([1, 0, 0], state: ended))
        let context = PollCardTests.context(try PollCardTests.room())

        // Act
        let offered = [disclosed, hidden, revealed].map { TimelineRowAction.available(for: $0, in: context).contains(.pollDetails) }

        // Assert
        #expect(offered == [true, false, true])
        #expect(MessageMenu.groups(of: [.endPoll, .pollDetails]).flatMap { $0 }.map(\.title) == ["Poll Details", "End Poll…"])
    }

    /// A click on an answer's faces asks for Poll Details from them and never votes; the click that only brings Fabric
    /// forward does nothing; the target lies above the faces and the answers' buttons.
    @Test func aClickOnTheVotersOpensPollDetailsAndNeverVotes() throws {
        // Arrange
        let faces = ["tue": Self.voters.prefix(2).map { PollVoter(user: $0, name: nil) }, "wed": [PollVoter(user: Self.voters[2], name: nil)]]
        let item = try PollCardTests.poll(tally: PollCardTests.tally([2, 1, 0]), faces: faces)
        let handler = PollRowHandler()
        let row = PollCardTests.row(item, room: try PollCardTests.room(), handler: handler)

        // Act
        let targets = row.shownPollFaceTargets
        targets.last?.performClick(nil)

        // Assert
        #expect(targets.count == 3)
        #expect(handler.interactions == [.pollDetails])
        #expect(targets.allSatisfy { !$0.acceptsFirstMouse(for: nil) && !$0.acceptsFirstResponder })
        let place = { (view: NSView) in row.subviews.firstIndex(of: view) ?? -1 }
        #expect(targets.map(place).min() ?? -1 > row.shownPollFaces.map(place).max() ?? Int.max)
        #expect(row.shownPollFaces.map(place).min() ?? -1 > row.pollOptionButtons.map(place).max() ?? Int.max)
    }

    /// B-104: the count beside the faces belongs to the same target as the faces, so a click on it opens Poll Details and
    /// never casts or withdraws a vote.
    @Test func aClickOnTheCountOpensPollDetailsAndNeverVotes() throws {
        // Arrange
        let faces = ["tue": [PollVoter(user: Self.voters[0], name: nil)]]
        let item = try PollCardTests.poll(tally: PollCardTests.tally([1, 0, 0]), faces: faces)
        let drawing = PollCardTests.drawing(item, room: try PollCardTests.room())
        let counts = drawing.lines.filter { $0.style == .pollCount }.map(\.frame)
        let handler = PollRowHandler()
        let row = PollCardTests.row(item, room: try PollCardTests.room(), handler: handler)

        // Act
        let targets = row.shownPollFaceTargets
        targets.first?.performClick(nil)

        // Assert
        #expect(counts.count == 3 && targets.count == 3)
        #expect(zip(counts, targets).allSatisfy { count, target in target.frame.contains(NSPoint(x: count.midX, y: count.midY)) })
        #expect(handler.interactions == [.pollDetails])
    }

    /// The list: "Poll Details", then the answers by votes (Wednesday's two, then Tuesday and Thursday's none in the poll's
    /// order), each voter by name or else user ID, then "No Votes"; no "No Votes" group when nobody is listed there or the
    /// room is not listed.
    @Test func theListGroupsTheAnswersByVotesThenNoVotes() throws {
        // Arrange
        let item = try PollCardTests.poll(tally: PollCardTests.tally([0, 2, 0]))
        guard case .poll(let poll) = item.content else {
            Issue.record("not a poll")
            return
        }
        let wednesday = [PollDetailsPerson(user: Self.voters[0], name: .named(UserText("Ava"))), PollDetailsPerson(user: Self.voters[1], name: .notNamed)]
        let absent = [PollDetailsPerson(user: Self.voters[2], name: .named(UserText("Noor")))]

        // Act
        let full = PollDetailsContent.content(of: poll, list: PollDetailsList(voters: ["wed": wednesday], noVotes: absent))
        let empty = PollDetailsContent.content(of: poll, list: PollDetailsList(voters: ["wed": wednesday], noVotes: []))
        let unlisted = PollDetailsContent.content(of: poll, list: PollDetailsList(voters: ["wed": wednesday], noVotes: nil))

        // Assert
        #expect(full.title == "Poll Details")
        #expect(full.groups.map(\.title) == ["Wednesday", "Tuesday", "Thursday", "No Votes"])
        #expect(full.groups.map(\.count) == [2, 0, 0, 1])
        #expect(try checked(0, of: full.groups, "the groups").rows.map(\.name) == ["Ava", "@v2:example.org"])
        #expect(try checked(3, of: full.groups, "the groups").rows.map(\.name) == ["Noor"])
        #expect(empty.groups.map(\.title) == ["Wednesday", "Tuesday", "Thursday"])
        #expect(unlisted.groups.map(\.title) == ["Wednesday", "Tuesday", "Thursday"])
    }

    /// C66's metrics: 300 pt wide, the 36 pt title row over 28 pt headers and rows with 8 pt under each group, scrolling
    /// past 420 pt; Escape closes it.
    @Test func popoverListMetricsAndEscapeCloses() throws {
        // Arrange
        let short = PopoverListContent(
            title: "Poll Details",
            groups: [PopoverListGroup(title: "Tuesday", count: 2, rows: [PopoverListRow(user: "@a:x", name: "A"), PopoverListRow(user: "@b:x", name: "B")]),
                     PopoverListGroup(title: "No Votes", count: 0, rows: [])])
        let long = PopoverListContent(
            title: "Poll Details", groups: [PopoverListGroup(title: "Tuesday", count: 40, rows: (1...40).map { PopoverListRow(user: "@\($0):x", name: "P\($0)") })])
        let list = PopoverListController(content: short)
        var closed = 0
        list.dismiss = { closed += 1 }

        // Act
        list.loadView()
        list.cancelOperation(nil)

        // Assert
        #expect(PopoverListController.size(of: short) == NSSize(width: 300, height: 36 + 28 * 3 + 8 + 28 + 8))
        #expect(PopoverListController.size(of: long) == NSSize(width: 300, height: 420))
        #expect(list.lines.map(\.frame.minY) == [0, 28, 56, 92])
        #expect(list.lines.allSatisfy { $0.frame.height == 28 && $0.frame.width == 300 })
        #expect(list.lines.map(\.kind) == [.group("Tuesday", 2), .person("A"), .person("B"), .group("No Votes", 0)])
        #expect(closed == 1)
    }

    /// Ledger V1N-16: the popover's own material is translucent, and the conversation behind it showed through the
    /// voters' rows. Every pixel of the list, its rows and the gaps between them, is opaque, in light and dark.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theListIsOpaque(_ appearance: NSAppearance.Name) throws {
        // Arrange
        let content = PopoverListContent(
            title: "Poll Details",
            groups: [PopoverListGroup(title: "Tuesday", count: 2, rows: [PopoverListRow(user: "@a:x", name: "Ava"), PopoverListRow(user: "@b:x", name: "Ben")]),
                     PopoverListGroup(title: "No Votes", count: 0, rows: [])])
        let list = PopoverListController(content: content)
        list.loadView()
        list.view.appearance = NSAppearance(named: appearance)
        list.view.layoutSubtreeIfNeeded()

        // Act
        let bitmap = try #require(list.view.bitmapImageRepForCachingDisplay(in: list.view.bounds))
        list.view.cacheDisplay(in: list.view.bounds, to: bitmap)
        let clear = (0..<bitmap.pixelsHigh).flatMap { y in (0..<bitmap.pixelsWide).map { x in (x, y) } }
            .filter { (bitmap.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) < 1 }

        // Assert
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        #expect(clear.isEmpty, "\(clear.count) of \(bitmap.pixelsWide * bitmap.pixelsHigh) pixels see through, the first at \(clear.prefix(3))")
    }

    /// The opened list takes the keyboard from the field that had it and keeps it when its content is replaced (B-109:
    /// the composer kept it, so the first Tab opened Search under the popover).
    @Test func openedListTakesTheKeyboardAndKeepsItAcrossContent() throws {
        // Arrange
        _ = NSApplication.shared
        let people = [PopoverListRow(user: "@v1:example.org", name: "A")]
        let list = PopoverListController(content: PopoverListContent(title: "Poll Details", groups: [
            PopoverListGroup(title: "Tuesday", count: 1, rows: people),
        ]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let root = NSView(frame: window.contentLayoutRect)
        window.contentView = root
        root.addSubview(field)
        window.makeFirstResponder(field)
        root.addSubview(list.view)

        // Act
        list.takeKeyboard()
        let first = window.firstResponder as? AppKitPopoverListView
        let firstInList = first?.isDescendant(of: list.view) == true
        list.show(PopoverListContent(title: "Poll Details", groups: [PopoverListGroup(title: "Tuesday", count: 2, rows: people + people)]))
        let second = window.firstResponder as? AppKitPopoverListView
        var dismissed = 0
        list.dismiss = { dismissed += 1 }
        second?.cancelOperation(nil)

        // Assert
        #expect(first != nil && firstInList)
        #expect(second != nil && second !== first && second?.isDescendant(of: list.view) == true)
        #expect(dismissed == 1, "Escape in the list reaches the popover's dismissal")
        window.close()
    }

    /// Off screen, Poll Details is recorded as shown and kept for the test, and its own dismissal hides it.
    @Test func pollDetailsIsRecordedOffScreenUntilDismissed() {
        // Arrange
        let recorder = SurfaceRecorder()
        let list = PopoverListController(content: PopoverListContent(title: "Poll Details", groups: []))
        var heard = 0
        list.onClose = { heard += 1 }

        // Act
        SurfacePresentation.offscreen(recorder).showPollDetails(list, from: NSView())
        let shown = recorder.isVisible(.pollDetails) && recorder.pollDetails === list
        list.dismiss?()
        let heardOnDismissal = heard
        list.closed()

        // Assert
        #expect(shown)
        #expect(!recorder.isVisible(.pollDetails))
        #expect(recorder.pollDetails == nil)
        #expect(heardOnDismissal == 1)
        #expect(heard == 1)
    }
}
