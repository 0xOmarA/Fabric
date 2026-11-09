import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import FabricWork
import Testing

/// Edits in place kept while their conversation or thread is not shown (DESIGN.md C61, 3.19): an edit comes back only to
/// its own account's timeline, never to the same room of another account (a later sign-in of the same user is another
/// account); an account's departure forgets its kept edits and keeps the other accounts'; an edit kept while its save was
/// being recorded is dropped once the save lands, and comes back with its text once the save fails; a card keeps at most
/// `capacity` edits, letting go of the one kept longest that is not saving.
@MainActor
struct ParkedInlineEditsTests {
    /// Another account of the same user on this Mac, with the same room.
    static let other = try! AccountKey("fedcba9876543210fedcba9876543210")
    /// The room's main timeline for the fixture's account.
    static let key = InlineEditorTests.key
    /// The same room's main timeline for the other account.
    static let otherKey = TimelineKey(account: other, room: ComposerFixture.room, thread: .main)

    /// The rows shown: the own message the edits edit.
    static func displayed() throws -> [TimelineItem] {
        [try TranscriptSendingTests.message("$own", from: TranscriptSendingTests.me)]
    }

    /// An edit of the own message beside `fixture`'s composer, in `timeline`, with " sharp" typed at its end.
    static func typedEdit(in fixture: ComposerControllerFixture, at timeline: TimelineKey) throws -> InlineEditor {
        let editor = InlineEditor(message: try InlineEditorTests.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: timeline)
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        return editor
    }

    /// An edit kept for the account's room is not given to the other account's same room, and still comes back to its own.
    @Test func aKeptEditComesBackOnlyToItsOwnAccountsTimeline() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let parked = ParkedInlineEdits()
        let editor = try Self.typedEdit(in: fixture, at: Self.key)
        parked.park(editor)

        // Act
        let toOther = parked.take(at: Self.otherKey, for: fixture.controller, in: try Self.displayed())
        let toOwn = parked.take(at: Self.key, for: fixture.controller, in: try Self.displayed())

        // Assert
        #expect(toOther == nil)
        #expect(toOwn === editor)
    }

    /// An account that leaves takes its kept edits with it; the other account's kept edit stays and comes back.
    @Test func aDepartedAccountsEditsGoAndTheOthersStay() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let parked = ParkedInlineEdits()
        let leaving = try Self.typedEdit(in: fixture, at: Self.otherKey)
        let staying = try Self.typedEdit(in: fixture, at: Self.key)
        parked.park(leaving)
        parked.park(staying)

        // Act
        parked.drop(account: Self.other)
        let held = (leaving: parked.holds(at: Self.otherKey), staying: parked.holds(at: Self.key))
        let back = parked.take(at: Self.key, for: fixture.controller, in: try Self.displayed())

        // Assert
        #expect(!held.leaving && held.staying)
        #expect(back === staying)
    }

    /// An edit taken away while its save is still being recorded is kept (whether the save lands is not known yet); once
    /// the save lands, the edit no longer edits and is dropped when its room shows again, so no empty editor comes back
    /// over the message. Once a save fails instead, the edit comes back with its text, still editing.
    @Test func anEditKeptDuringItsSaveIsDroppedOnceItLandsAndComesBackOnceItFails() async throws {
        // Arrange
        let landingGate = ComposerGate()
        let failingGate = ComposerGate()
        let landing = ComposerControllerFixture(sendGate: landingGate, openSends: false)
        let failing = ComposerControllerFixture(failing: .diskFull, sendGate: failingGate, openSends: false)
        let landed = try Self.typedEdit(in: landing, at: Self.key)
        let failed = try Self.typedEdit(in: failing, at: Self.key)
        let landedPlace = ParkedInlineEdits()
        let failedPlace = ParkedInlineEdits()
        landed.save()
        failed.save()
        await landingGate.untilWaiting(1)
        await failingGate.untilWaiting(1)
        let keptWhileSaving = (landed.hasChanges, failed.hasChanges)
        landedPlace.park(landed)
        failedPlace.park(failed)

        // Act
        landingGate.open()
        failingGate.open()
        await landed.composer.sendsSettled()
        await failed.composer.sendsSettled()
        let afterLanding = landedPlace.take(at: Self.key, for: landing.controller, in: try Self.displayed())
        let afterFailure = failedPlace.take(at: Self.key, for: failing.controller, in: try Self.displayed())

        // Assert
        #expect(keptWhileSaving == (true, true))
        #expect(landing.sender.sent.count == 1 && !landed.isEditing)
        #expect(afterLanding == nil && !landedPlace.holds(at: Self.key))
        #expect(afterFailure === failed && failed.isEditing && failed.composer.textView.string == "see you at nine sharp")
    }
    /// The main timeline of the fixture account's room number `index`, one place per kept edit.
    static func place(_ index: Int) throws -> TimelineKey {
        TimelineKey(account: Self.key.account, room: try RoomId("!place\(index):fabric.test"), thread: .main)
    }

    /// A card keeps at most `capacity` edits: keeping one more lets go of the one kept longest, and every other stays
    /// and comes back to its place.
    @Test func keepingOneEditPastTheCapacityLetsTheOneKeptLongestGo() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let parked = ParkedInlineEdits()
        let places = try (0...ParkedInlineEdits.capacity).map(Self.place)
        let editors = try places.map { try Self.typedEdit(in: fixture, at: $0) }

        // Act
        editors.forEach(parked.park)
        let held = places.map(parked.holds(at:))
        let newest = parked.take(at: places[ParkedInlineEdits.capacity], for: fixture.controller, in: try Self.displayed())

        // Assert
        #expect(held == [false] + Array(repeating: true, count: ParkedInlineEdits.capacity))
        #expect(newest === editors[ParkedInlineEdits.capacity])
    }

    /// An edit whose save is being recorded is never the one let go past the capacity, since whether its text landed is
    /// not known yet: the next one kept longest goes instead.
    @Test func anEditBeingSavedIsNeverLetGoPastTheCapacity() async throws {
        // Arrange
        let gate = ComposerGate()
        let saving = ComposerControllerFixture(sendGate: gate, openSends: false)
        let fixture = ComposerControllerFixture()
        let parked = ParkedInlineEdits()
        let places = try (0...ParkedInlineEdits.capacity).map(Self.place)
        let oldest = try Self.typedEdit(in: saving, at: places[0])
        oldest.save()
        await gate.untilWaiting(1)
        let wasSaving = oldest.isSaving
        let others = try places.dropFirst().map { try Self.typedEdit(in: fixture, at: $0) }

        // Act
        parked.park(oldest)
        others.forEach(parked.park)
        let held = places.map(parked.holds(at:))
        gate.open()
        await oldest.composer.sendsSettled()

        // Assert
        #expect(wasSaving && !oldest.isEditing)
        #expect(held == [true, false] + Array(repeating: true, count: ParkedInlineEdits.capacity - 1))
    }
}
