import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// What a focused window reports and when it asks again (DC 7.5, 9.9; ES 1.3.7, 1.8.5): the model's `focus` state
/// takes DC's answer for the event it is focused on (placed, not found, forbidden, unavailable, waiting for the owner),
/// ignores an answer for an anchor it left, asks again once when connectivity returns and at Try Again, and once when
/// this process owns the account after another process did; a link to an edit centres the original; a jump to date
/// asks `focusDate` for the start of the day and centres the message DC names (or the server's event when DC found no
/// message near it), says when that message lies outside the range, waits for the owner as a focus does, and lets a newer
/// jump supersede an older one; a thread with no stored order asks DC to start it. DC is a stand-in that answers when the test says so, over a real account store.
@MainActor
@Suite(.scratchDirectory)
struct FocusOutcomeTests {
    /// The room.
    static let room = try! RoomId("!outcome:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let day: Int64 = 1_700_006_400_000

    /// DC answers that the focused message is not found: the state goes from placing to not found for that message.
    @Test func focusOnUnknownEventReportsNotFound() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        let whileAsking = scene.model.focus

        // Act
        scene.pagination.answerOldest(with: .focused(.notFound))
        await untilObserved { scene.model.focus != .placing(old) }

        // Assert
        #expect(whileAsking == .placing(old))
        #expect(scene.model.focus == .notFound(old))
        #expect(scene.pagination.demands == [.focus(Self.room, old)])
        await scene.store.release()
    }

    /// DC answers that the server refused the message: the state says forbidden.
    @Test func focusOnForbiddenEventReportsForbidden() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)

        // Act
        scene.pagination.answerOldest(with: .focused(.forbidden))
        await untilObserved { scene.model.focus != .placing(old) }

        // Assert
        #expect(scene.model.focus == .forbidden(old))
        await scene.store.release()
    }

    /// An unavailable answer is asked again once when the stream leaves `offline`, not a second time when it leaves it
    /// again, and once more at Try Again.
    @Test func transientFocusFailureIsAskedAgainOnceWhenConnectivityReturnsAndOnRetry() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focused(.unavailable(.connectivity)))
        await untilObserved { scene.model.focus != .placing(old) }

        // Act
        await scene.connectivityReturns()
        await scene.frames.run { scene.model.statistics.applications == 3 }
        await scene.pagination.untilAsked(2)
        scene.pagination.answerOldest(with: .focused(.unavailable(.connectivity)))
        await untilObserved { scene.model.focus != .placing(old) }
        await scene.connectivityReturns()
        let askedAfterSecondReturn = scene.pagination.demands.count
        let readAfterSecondReturn = scene.frames.hasRequests
        scene.model.retryFocus()
        await scene.frames.run { scene.model.statistics.applications == 4 }
        await scene.pagination.untilAsked(3)

        // Assert
        #expect(askedAfterSecondReturn == 2)
        #expect(!readAfterSecondReturn)
        #expect(scene.pagination.demands == Array(repeating: .focus(Self.room, old), count: 3))
        #expect(scene.model.focus == .placing(old))
        await scene.store.release()
    }

    /// The window moved from `$a` to `$b` while DC answered for `$a` with a placement elsewhere: that answer is ignored,
    /// so the window stays on `$b` and takes `$b`'s answer.
    @Test func staleFocusResultForAPreviousAnchorIsIgnored() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let first = try EventId("$a")
        let second = try EventId("$b")
        let elsewhere = try EventId("$elsewhere")
        scene.model.focus(on: first)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.model.focus(on: second)
        await scene.frames.run { scene.model.statistics.applications == 3 }
        await scene.pagination.untilAsked(2)

        // Act
        scene.pagination.answerOldest(with: .focused(.placed(FocusPlacement(event: elsewhere, sequence: try SequenceID(1), role: .island))))
        scene.pagination.answerOldest(with: .focused(.notFound))
        await untilObserved { scene.model.focus != .placing(second) }

        // Assert
        #expect(scene.model.focus == .notFound(second))
        #expect(scene.model.anchor == .around(second))
        await scene.store.release()
    }

    /// A link to a stored edit opens the window on the original, which shows the edit's text: the anchor and the placed
    /// event are the original's, and DC is not asked, since the store has both.
    @Test func focusOnStoredEditCentresOnItsOriginal() async throws {
        // Arrange
        let scene = try await FocusScene.make(extra: [
            TestMessage("$orig", in: Self.room, body: "lunch at noon", at: Self.day + 1_000),
            TestMessage.edit("$edit", of: "$orig", in: Self.room, body: "lunch at one", at: Self.day + 2_000),
        ])
        let original = try EventId("$orig")
        let edit = try EventId("$edit")

        // Act
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.focus != .placing(edit) }
        if scene.model.focus == .placed(original) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(original) }
        }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(scene.text(of: original) == RichContent.document(plainBody: "lunch at one"))
        #expect(scene.pagination.demands.isEmpty)
        await scene.store.release()
    }

    /// The store holds an edit but not the original it edits: the window centres nothing (the edit renders no row of its
    /// own) and asks DC to place the edit, whose answer is the original; once the original's island is stored the window
    /// re-anchors on it and shows the edit's text.
    @Test func focusOnStoredEditWhoseOriginalIsNotStoredAsksDCForTheOriginal() async throws {
        // Arrange
        let scene = try await FocusScene.make(extra: [TestMessage.edit("$edit", of: "$orig", in: Self.room, body: "lunch at one", at: Self.day + 2_000)])
        let original = try EventId("$orig")
        let edit = try EventId("$edit")
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        let whileAsking = scene.model.focus
        if whileAsking == .placing(edit) {
            await scene.pagination.untilAsked(1)
        }
        let rowsWhileAsking = FocusScene.events(in: scene.model.rows)
        try await scene.store.island(
            [TestMessage("$orig", in: Self.room, body: "lunch at noon", at: Self.day + 1_000)], in: Self.room, focus: "$orig", start: "o-start", end: "o-end")

        // Act
        scene.pagination.answerOldest(with: .focused(.placed(FocusPlacement(event: original, sequence: try SequenceID(1), role: .island))))
        await untilObserved { scene.model.focus != .placing(edit) }
        if scene.model.anchor == .around(original) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(original) }
        }

        // Assert
        #expect(whileAsking == .placing(edit))
        #expect(rowsWhileAsking.isEmpty)
        #expect(scene.pagination.demands == [.focus(Self.room, edit)])
        #expect(scene.model.focus == .placed(original))
        #expect(scene.model.anchor == .around(original))
        #expect(scene.text(of: original) == RichContent.document(plainBody: "lunch at one"))
        await scene.store.release()
    }

    /// An encrypted edit nothing decrypted names its original in its cleartext `m.relates_to`: the link still opens the
    /// window on the original.
    @Test func focusOnEncryptedEditResolvesThroughCleartextRelation() async throws {
        // Arrange
        let sealed = TestMessage(
            "$sealed-edit", in: Self.room, from: PresentationStore.alice, type: "m.room.encrypted", extra: "",
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEnAc","device_id":"PEER","sender_key":"c2VuZGVy","session_id":"c2Vzc2lvbg","m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
            at: Self.day + 2_000)
        let scene = try await FocusScene.make(extra: [TestMessage("$orig", in: Self.room, body: "lunch at noon", at: Self.day + 1_000), sealed])
        let original = try EventId("$orig")
        let edit = try EventId("$sealed-edit")

        // Act
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.focus != .placing(edit) }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(scene.model.anchor == .around(original))
        #expect(scene.pagination.demands.isEmpty)
        await scene.store.release()
    }

    /// DC answers a focus on an unstored edit with the placement of its original in an island: the window re-anchors on
    /// the original and shows the island.
    @Test func focusOnAnEditDCPlacesElsewhereReanchorsOnTheOriginal() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let edit = try EventId("$far-edit")
        let original = try EventId("$old")
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")

        // Act
        scene.pagination.answerOldest(with: .focused(.placed(FocusPlacement(event: original, sequence: try SequenceID(1), role: .island))))
        await untilObserved { scene.model.focus != .placing(edit) }
        if scene.model.anchor == .around(original) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(original) }
        }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(FocusScene.events(in: scene.model.rows) == [try EventId("$before"), original, try EventId("$after")])
        #expect(scene.pagination.demands == [.focus(Self.room, edit)])
        await scene.store.release()
    }

    /// Another process owns the account: the focus waits, shown as waiting, without asking again at commits, and asks
    /// exactly once more when this process owns the account.
    @Test func focusWhileAnotherProcessOwnsWaitsThenAsksOnceWhenOwned() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focused(.unavailable(.ownershipLost)))
        await untilObserved { scene.model.focus != .placing(old) }
        let waiting = scene.model.focus
        try #require(waiting == .waitingForOwner(old))
        await scene.pagination.untilWaitingForOwner(1)
        try await scene.store.sync([TestMessage("$newer", in: Self.room, body: "still newer", at: Self.day + 10_000)])
        await scene.frames.run { scene.model.statistics.applications == 3 }
        let askedBeforeOwner = scene.pagination.demands.count

        // Act
        scene.pagination.grantOwnership()
        await scene.frames.run { scene.model.statistics.applications == 4 }
        await scene.pagination.untilAsked(2)

        // Assert
        #expect(askedBeforeOwner == 1)
        #expect(scene.pagination.demands == [.focus(Self.room, old), .focus(Self.room, old)])
        #expect(scene.model.focus == .placing(old))
        await scene.store.release()
    }

    /// A jump to 15 November asks for its start forward; DC names a message of an island, and the window shows the rows
    /// around it.
    @Test func focusAtDateShowsTheRowsAroundTheResolvedMessage() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let noon = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) + 43_200)
        let landing = DateFocus(
            placement: FocusPlacement(event: old, sequence: try SequenceID(1), role: .island), timestamp: ServerInstant(milliseconds: Self.day + 2_000),
            asked: ServerInstant(milliseconds: Self.day))

        // Act
        scene.model.focus(at: noon, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.centred(landing)))
        await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(old) }

        // Assert
        #expect(scene.pagination.demands == [.focusDate(Self.room, ServerInstant(milliseconds: Self.day), .forward)])
        #expect(scene.model.dateJump == .landed(old))
        #expect(scene.model.anchor == .around(old))
        #expect(FocusScene.events(in: scene.model.rows) == [try EventId("$before"), old, try EventId("$after")])
        await scene.store.release()
    }

    /// Two jumps that land on the same message are two landings, so the transcript centres it each time.
    @Test func aSecondJumpToTheSameMessageLandsAgain() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let noon = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) + 43_200)
        let landing = DateFocus(
            placement: FocusPlacement(event: old, sequence: try SequenceID(1), role: .island), timestamp: ServerInstant(milliseconds: Self.day + 2_000),
            asked: ServerInstant(milliseconds: Self.day))

        // Act
        scene.model.focus(at: noon, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.centred(landing)))
        await scene.frames.run { scene.model.dateLanding != nil }
        let first = scene.model.dateLanding
        scene.model.focusAtBeginning()
        await scene.pagination.untilAsked(2)
        scene.pagination.answerOldest(with: .focusedDate(.centred(landing)))
        await scene.frames.run { scene.model.dateLanding != first }
        let second = scene.model.dateLanding

        // Assert
        #expect(first?.event == old)
        #expect(second?.event == old)
        #expect(first?.number != second?.number)
        await scene.store.release()
    }

    /// No message lies after the day: the state says so for the day, and the window stays where it was.
    @Test func focusAtDateWithNoMessageAfterShowsNoEventState() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        let day = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))

        // Act
        scene.model.focus(at: day, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.noEventInDirection))
        await untilObserved { scene.model.dateJump != .resolving(day) }

        // Assert
        #expect(scene.model.dateJump == .noEventInDirection(day))
        #expect(scene.model.anchor == .liveEnd)
        await scene.store.release()
    }

    /// A server advertising only v1.5 and a guest's account are not offered jump to date: nothing is asked.
    @Test func focusAtDateIsNotOfferedBelowV16OrToAGuest() async throws {
        // Arrange
        let oldServer = try await FocusScene.make(versions: ["v1.5"])
        let guest = try await FocusScene.make(versions: ["v1.19"], access: .guest)
        let day = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))

        // Act
        oldServer.model.focus(at: day, direction: .forward)
        guest.model.focus(at: day, direction: .forward)

        // Assert
        #expect(oldServer.model.dateJump == .notOffered)
        #expect(guest.model.dateJump == .notOffered)
        #expect(oldServer.pagination.demands.isEmpty)
        #expect(guest.pagination.demands.isEmpty)
        await oldServer.store.release()
        await guest.store.release()
    }

    /// DC centres the closest message, sent three days after the day asked for: the window shows the rows around it and
    /// the state says it lies outside the range, with the instant it was sent.
    @Test func focusAtDateFarFromAnyMessageShowsOutsideRangeAroundTheClosest() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let threeDaysBefore = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) - 3 * 86_400)
        let sent = ServerInstant(milliseconds: Self.day + 2_000)
        let landing = DateFocus(
            placement: FocusPlacement(event: old, sequence: try SequenceID(1), role: .island), timestamp: sent,
            asked: ServerInstant(milliseconds: Self.day - 3 * 86_400_000))

        // Act
        scene.model.focus(at: threeDaysBefore, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.centred(landing)))
        await scene.pagination.untilAnswered(1)
        let jump = scene.model.dateJump
        let anchor = scene.model.anchor
        if anchor == .around(old) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(old) }
        }

        // Assert
        #expect(jump == .outsideRange(old, closest: sent))
        #expect(anchor == .around(old))
        #expect(FocusScene.events(in: scene.model.rows) == [try EventId("$before"), old, try EventId("$after")])
        await scene.store.release()
    }

    /// DC placed the server's event but found no message next to it within its budget: the window centres that event
    /// and the jump counts as landed on it.
    @Test func focusAtDateWithNothingShownNearbyCentresTheServersEvent() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let noon = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) + 43_200)
        let placement = FocusPlacement(event: old, sequence: try SequenceID(1), role: .island)

        // Act
        scene.model.focus(at: noon, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.nothingShownNearby(placement)))
        await scene.pagination.untilAnswered(1)

        // Assert
        #expect(scene.model.dateJump == .landed(old))
        #expect(scene.model.anchor == .around(old))
        await scene.store.release()
    }

    /// Another process owns the account: the jump waits, shown as waiting for the owner for that day, and asks exactly
    /// once more for the same day when this process owns the account.
    @Test func focusAtDateWhileAnotherProcessOwnsWaitsThenAsksOnceWhenOwned() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        let noon = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) + 43_200)
        let demand = PaginationDemand.focusDate(Self.room, ServerInstant(milliseconds: Self.day), .forward)
        scene.model.focus(at: noon, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.unavailable(.ownershipLost)))
        await scene.pagination.untilAnswered(1)
        let waiting = scene.model.dateJump
        try #require(waiting == .waitingForOwner(noon))
        await scene.pagination.untilWaitingForOwner(1)
        let askedBeforeOwner = scene.pagination.demands.count

        // Act
        scene.pagination.grantOwnership()
        await scene.pagination.untilOwnerWaitsEnded(1)
        let afterOwner = scene.model.dateJump
        if afterOwner == .resolving(noon) {
            await scene.pagination.untilAsked(2)
        }

        // Assert
        #expect(askedBeforeOwner == 1)
        #expect(afterOwner == .resolving(noon))
        #expect(scene.pagination.demands == [demand, demand])
        await scene.store.release()
    }

    /// The user jumps to 15 November, then to 16 November before the first answer comes: the first jump's answer, a
    /// message of an island, is ignored, and the second jump's answer is what the state shows.
    @Test func newerDateJumpIgnoresTheOlderJumpsAnswer() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let first = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))
        let second = first.addingTimeInterval(86_400)
        let landing = DateFocus(
            placement: FocusPlacement(event: old, sequence: try SequenceID(1), role: .island), timestamp: ServerInstant(milliseconds: Self.day + 2_000),
            asked: ServerInstant(milliseconds: Self.day))
        scene.model.focus(at: first, direction: .forward)
        scene.model.focus(at: second, direction: .forward)
        await scene.pagination.untilAsked(2)

        // Act
        scene.pagination.answer(.focusDate(Self.room, ServerInstant(milliseconds: Self.day), .forward), with: .focusedDate(.centred(landing)))
        await scene.pagination.untilAnswered(1)
        let afterOlder = scene.model.dateJump
        let anchorAfterOlder = scene.model.anchor
        scene.pagination.answer(.focusDate(Self.room, ServerInstant(milliseconds: Self.day + 86_400_000), .forward), with: .focusedDate(.noEventInDirection))
        await scene.pagination.untilAnswered(2)

        // Assert
        #expect(afterOlder == .resolving(second))
        #expect(anchorAfterOlder == .liveEnd)
        #expect(scene.model.dateJump == .noEventInDirection(second))
        #expect(scene.model.anchor == .liveEnd)
        await scene.store.release()
    }

    /// The first jump waits for the owner when the user jumps to another day: once this process owns the account, the
    /// first jump is not asked again and the state stays on the second.
    @Test func newerDateJumpEndsTheOlderJumpsWaitForTheOwner() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        let first = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))
        let second = first.addingTimeInterval(86_400)
        let firstDemand = PaginationDemand.focusDate(Self.room, ServerInstant(milliseconds: Self.day), .forward)
        let secondDemand = PaginationDemand.focusDate(Self.room, ServerInstant(milliseconds: Self.day + 86_400_000), .forward)
        scene.model.focus(at: first, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answer(firstDemand, with: .focusedDate(.unavailable(.ownershipLost)))
        await scene.pagination.untilWaitingForOwner(1)
        scene.model.focus(at: second, direction: .forward)
        await scene.pagination.untilAsked(2)

        // Act
        scene.pagination.grantOwnership()
        await scene.pagination.untilOwnerWaitsEnded(1)

        // Assert
        #expect(scene.model.dateJump == .resolving(second))
        #expect(scene.pagination.demands == [firstDemand, secondDemand])
        await scene.store.release()
    }

    /// A thread opened from the thread list has no stored order, so its view reads no row and no gap: the model asks DC
    /// to start the thread, with no action beyond opening it.
    @Test func threadOpenedFromTheListAsksForItsRepliesWithoutAGapRow() async throws {
        // Arrange
        let root = try EventId("$new")
        let scene = try await FocusScene.make()

        let thread = TimelineModel(context: scene.context, room: Self.room, thread: .thread(root: root))
        let listening = thread.runningTasks

        // Act
        await scene.frames.run { thread.statistics.applications == 1 }
        let asking = thread.runningTasks
        if asking > listening {
            await scene.pagination.untilAsked(1)
        }

        // Assert
        #expect(thread.rows.isEmpty)
        #expect(asking == listening + 1)
        #expect(scene.pagination.demands == [.threadStart(Self.room, root: root, targetReplies: try VisibleItemTarget(TimelineModel.pageTarget))])
        await scene.store.release()
    }

    /// Starting the thread answered that another process owns the account: the model asks once more when this process
    /// owns it.
    @Test func threadStartWaitingForTheOwnerAsksAgainOnceOwned() async throws {
        // Arrange
        let root = try EventId("$new")
        let scene = try await FocusScene.make()
        let thread = TimelineModel(context: scene.context, room: Self.room, thread: .thread(root: root))
        await scene.frames.run { thread.statistics.applications == 1 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .threadNotStarted(.ownershipLost))
        await scene.pagination.untilWaitingForOwner(1)
        let waitingTasks = thread.runningTasks

        // Act
        scene.pagination.grantOwnership()
        await scene.frames.run { thread.statistics.applications == 2 }
        let askingTasks = thread.runningTasks
        if askingTasks >= waitingTasks {
            await scene.pagination.untilAsked(2)
        }

        // Assert
        #expect(askingTasks == waitingTasks)
        #expect(scene.pagination.demands.count == 2)
        await scene.store.release()
    }

    /// A read of the thread's window that started before the first open's answer was committed ends after the answer:
    /// it shows the thread as nothing stored, so the window drops it and shows the read after the answer, with the reply
    /// the first open brought, and never says that nothing older will come while it still shows no reply.
    @Test func threadStartAnswerIsShownByAReadAfterIt() async throws {
        // Arrange
        let root = try EventId("$root")
        let reply = try EventId("$reply")
        let scene = try await FocusScene.make(extra: [
            TestMessage("$root", in: Self.room, body: "root", at: Self.day + 1_000),
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
                at: Self.day + 2_000),
        ])
        let thread = TimelineModel(context: scene.context, room: Self.room, thread: .thread(root: root))
        await scene.frames.run { thread.statistics.applications == 1 }
        await scene.pagination.untilAsked(1)
        scene.reader.holdNextResult()
        thread.refresh()
        await scene.frames.nextRequest()
        scene.frames.tick()
        await scene.reader.untilHeld()

        // Act
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await scene.store.write { txn throws(StoreFailure) in
            try ThreadOrder.appendLive([ThreadLiveReply(event: reply, root: root)], batch: batch, in: &txn)
        }
        scene.pagination.answerOldest(with: .nothingToFill)
        await scene.pagination.untilAnswered(1)
        scene.reader.releaseHeld()
        await scene.frames.run { thread.statistics.applications == 2 }
        let shown = FocusScene.events(in: thread.rows)
        let looking = thread.canLoadOlder || !shown.isEmpty

        // Assert
        #expect(shown.contains(reply))
        #expect(looking)
        await scene.store.release()
    }
}

/// A store holding the room's newest message below a gap, a timeline model of its main timeline, and the stand-ins
/// it asks.
@MainActor
private struct FocusScene {
    /// The store.
    let store: PresentationStore
    /// The frames.
    let frames: TestFrames
    /// DC's stand-in.
    let pagination: FocusPagination
    /// The freshness reports.
    let board: FreshnessBoard
    /// The context of the model.
    let context: TimelineContext
    /// The model of the room's main timeline.
    let model: TimelineModel
    /// The reader every model of the scene reads through, which a test can hold a read of.
    let reader: CountingReader

    /// A scene whose store also holds `extra` in main, on a server advertising `versions`, for an account of `access`.
    static func make(extra: [TestMessage] = [], versions: [String] = [], access: AccountAccess = .member) async throws -> FocusScene {
        let store = try await PresentationStore.make()
        try await store.join(FocusOutcomeTests.room, name: "Outcome", members: [PresentationStore.alice])
        try await store.syncLimited(
            extra + [TestMessage("$new", in: FocusOutcomeTests.room, body: "newest", at: FocusOutcomeTests.day + 9_000)], prevBatch: "t-main")
        let frames = TestFrames()
        let pagination = FocusPagination()
        let board = FreshnessBoard()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let known: Knowledge<SupportedVersions> = versions.isEmpty ? .unknown(.notYetLoaded) : .known(SupportedVersions(versions: versions))
        let reader = CountingReader(store.readers)
        let context = TimelineContext(
            account: PresentationStore.account, ownUser: PresentationStore.me, ownDevice: PresentationStore.device, reader: reader,
            feed: store.feed, scheduler: frames,
            pagination: pagination, events: RecordingFetches(), retryClock: ManualTimeSource().timeSource.continuous, echoes: NoEchoes(), freshness: board, warm: WarmTimelines(),
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")),
            capabilities: LiveCapabilities(AccountCapabilities(access: access, versions: known)))
        let model = TimelineModel(context: context, room: FocusOutcomeTests.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        return FocusScene(store: store, frames: frames, pagination: pagination, board: board, context: context, model: model, reader: reader)
    }

    /// The stream goes `offline` and back to `live`, each change taken by the model.
    func connectivityReturns() async {
        board.report(.noPath, for: PresentationStore.account)
        await untilObserved { model.freshness == .offline }
        board.report(.answering(.live), for: PresentationStore.account)
        await untilObserved { model.freshness == .live }
    }

    /// The document of `event`'s message row.
    func text(of event: EventId) -> RichDocument? {
        guard case .message(let message)? = model.rows.first(where: { $0.id == .item(.event(event)) })?.content else {
            return nil
        }
        return message.document
    }

    /// An island around `$old`, oldest first.
    static let islandMessages = [
        TestMessage("$before", in: FocusOutcomeTests.room, body: "before", at: FocusOutcomeTests.day + 1_000),
        TestMessage("$old", in: FocusOutcomeTests.room, body: "older", at: FocusOutcomeTests.day + 2_000),
        TestMessage("$after", in: FocusOutcomeTests.room, body: "after", at: FocusOutcomeTests.day + 3_000),
    ]

    /// The events of `rows`, in order.
    static func events(in rows: [TimelineItem]) -> [EventId] {
        rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
    }
}

/// DC's stand-in: records every demand and answers each, oldest first, when the test says so; ownership is granted by
/// the test as well. Every wait is woken by the change it waits for.
private final class FocusPagination: PaginationRequesting {
    /// The demands, the requests and ownership waits pending, and the tests waiting.
    private let state = Mutex(FocusPaginationState())

    /// A stand-in with nothing asked.
    init() {}

    /// The demands received, in order.
    var demands: [PaginationDemand] {
        state.withLock { $0.demands }
    }

    /// Records `demand`, waits for its answer and counts it answered. The count moves on the caller's task (the model's,
    /// on the main actor) just before the answer returns to it, so a test waiting for the count resumes only after the
    /// model's synchronous handling of the answer ran.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<PaginationResult, Never>) in
            let ready = state.withLock { state in
                state.demands.append(demand)
                state.answers.append(PendingAnswer(demand: demand, continuation: continuation))
                return state.readyWatchers()
            }
            ready.forEach { $0.resume() }
        }
        let ready = state.withLock { state in
            state.answered += 1
            return state.readyWatchers()
        }
        ready.forEach { $0.resume() }
        return result
    }

    /// Waits until the test grants ownership, then counts the wait ended, as `paginate` counts its answers.
    func untilOwned() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state in
                state.ownerWaits.append(continuation)
                return state.readyWatchers()
            }
            ready.forEach { $0.resume() }
        }
        let ready = state.withLock { state in
            state.ownerWaitsEnded += 1
            return state.readyWatchers()
        }
        ready.forEach { $0.resume() }
    }

    /// Answers the oldest pending demand with `result`.
    func answerOldest(with result: PaginationResult) {
        let pending = state.withLock { state -> PendingAnswer? in
            state.answers.isEmpty ? nil : state.answers.removeFirst()
        }
        pending?.continuation.resume(returning: result)
    }

    /// Answers the oldest pending `demand` with `result`, whatever was asked before it.
    func answer(_ demand: PaginationDemand, with result: PaginationResult) {
        let pending = state.withLock { state -> PendingAnswer? in
            state.answers.firstIndex { $0.demand == demand }.map { state.answers.remove(at: $0) }
        }
        pending?.continuation.resume(returning: result)
    }

    /// Ends every wait for ownership.
    func grantOwnership() {
        let waits = state.withLock { state in
            defer { state.ownerWaits.removeAll() }
            return state.ownerWaits
        }
        waits.forEach { $0.resume() }
    }

    /// Suspends until `count` demands were received.
    func untilAsked(_ count: Int) async {
        await until { $0.demands.count >= count }
    }

    /// Suspends until `count` ownership waits are pending.
    func untilWaitingForOwner(_ count: Int) async {
        await until { $0.ownerWaits.count >= count }
    }

    /// Suspends until `count` answers reached the model and its handling of each ran.
    func untilAnswered(_ count: Int) async {
        await until { $0.answered >= count }
    }

    /// Suspends until `count` ownership waits ended and the model's handling of each ran.
    func untilOwnerWaitsEnded(_ count: Int) async {
        await until { $0.ownerWaitsEnded >= count }
    }

    /// Suspends until `condition` holds of the state.
    private func until(_ condition: @escaping @Sendable (FocusPaginationState) -> Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard !condition(state) else {
                    return true
                }
                state.watchers.append(FocusWatcher(condition: condition, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }
}

/// The stand-in's state.
private struct FocusPaginationState {
    /// The demands received.
    var demands: [PaginationDemand] = []
    /// The demands waiting for an answer, oldest first.
    var answers: [PendingAnswer] = []
    /// The answers handed to the model.
    var answered = 0
    /// The waits for ownership.
    var ownerWaits: [CheckedContinuation<Void, Never>] = []
    /// The waits for ownership that ended.
    var ownerWaitsEnded = 0
    /// The tests waiting for a condition.
    var watchers: [FocusWatcher] = []

    /// Removes and returns the waiting tests whose condition holds now.
    mutating func readyWatchers() -> [CheckedContinuation<Void, Never>] {
        let snapshot = self
        let ready = watchers.filter { $0.condition(snapshot) }
        watchers.removeAll { $0.condition(snapshot) }
        return ready.map(\.continuation)
    }
}

/// A test waiting for a condition of the stand-in's state.
private struct FocusWatcher {
    /// The condition.
    let condition: @Sendable (FocusPaginationState) -> Bool
    /// The waiting test.
    let continuation: CheckedContinuation<Void, Never>
}

/// A demand waiting for the test's answer.
private struct PendingAnswer {
    /// What was asked.
    let demand: PaginationDemand
    /// The waiting model task.
    let continuation: CheckedContinuation<PaginationResult, Never>
}
