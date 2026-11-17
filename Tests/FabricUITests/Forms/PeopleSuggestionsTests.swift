import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestTime
import Testing

@testable import FabricUI

/// The invite form's people suggestions (ES 1.8.1, DC 14.6, SEARCH-06): the entry being typed is searched, a pasted
/// user ID is suggested even when nobody shares a room with that user, choosing a person completes the entry, and an
/// older search never replaces the suggestions of newer text.
@MainActor
struct PeopleSuggestionsTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")

    /// A pasted user ID after an earlier entry is searched on its own; the people search's profile lookup suggests the
    /// user, and choosing them replaces the entry with their ID, ready for the next one.
    @Test func pastedUserIdIsSuggestedAndChoosingItCompletesTheEntry() async throws {
        // Arrange
        let stranger = try UserId("@stranger:remote.test")
        var script = ScriptedRoomGateways.Script()
        script.people = { typed in
            typed == stranger.rawValue
                ? PeopleSearchResult(people: [PersonResult(user: stranger, displayName: UserText("Stranger"), source: .profile)], serverFailure: nil)
                : PeopleSearchResult(people: [], serverFailure: nil)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let typed = "@bob:example.org, @stranger:rem"
        let pasted = "@bob:example.org, @stranger:remote.test"

        // Act
        model.suggestions.search(InviteModel.lastEntry(in: typed))
        await model.suggestions.settled()
        model.suggestions.search(InviteModel.lastEntry(in: pasted))
        await model.suggestions.settled()
        let state = model.suggestions.state
        let completed = InviteModel.completing(pasted, with: stranger)

        // Assert
        #expect(state == .found(people: [PersonResult(user: stranger, displayName: UserText("Stranger"), source: .profile)], serverFailure: nil))
        #expect(gateways.asked == ["people @stranger:rem", "people @stranger:remote.test"])
        #expect(completed == "@bob:example.org, @stranger:remote.test, ")
        #expect(InviteModel.lastEntry(in: completed).isEmpty)
    }

    /// The answer of an older search that arrives after a newer one ended is thrown away: the suggestions stay those of
    /// the newer text.
    @Test func olderSearchNeverReplacesNewerSuggestions() async throws {
        // Arrange
        let release = Gate()
        let alice = try UserId("@alice:example.org")
        let alfred = try UserId("@alfred:example.org")
        var script = ScriptedRoomGateways.Script()
        script.people = { typed in
            if typed == "al" {
                await release.wait()
                return PeopleSearchResult(people: [PersonResult(user: alfred, displayName: nil, source: .local)], serverFailure: nil)
            }
            return PeopleSearchResult(people: [PersonResult(user: alice, displayName: nil, source: .local)], serverFailure: nil)
        }
        let gateways = ScriptedRoomGateways(script)
        let time = ManualTimeSource()
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: time.timeSource)
        model.suggestions.search("al")
        await model.awaitHeld(at: release)

        // Act
        model.suggestions.search("ali")
        await model.awaitArrival({ await gateways.answers.until(1) }, "the newer search's answer")
        let newer = model.suggestions.state
        release.open()
        await model.settled()
        await time.settle()

        // Assert
        #expect(newer == .found(people: [PersonResult(user: alice, displayName: nil, source: .local)], serverFailure: nil))
        #expect(model.suggestions.state == newer)
        #expect(gateways.asked == ["people al", "people ali"])
        #expect(model.runningTasks == 0)
        #expect(time.sleeperCount == 0)
    }

    /// Damage of the local people tables is shown as unavailable rather than as nobody found, a server failure is
    /// carried for the form to name once, and clearing the entry clears the suggestions.
    @Test func damagedLocalPeopleShowUnavailableAndEmptyTextClears() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.people = { typed in typed == "broken" ? nil : PeopleSearchResult(people: [], serverFailure: .failed(.serverTransient)) }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.suggestions.search("broken")
        await model.suggestions.settled()
        let damaged = model.suggestions.state
        model.suggestions.search("dana")
        await model.suggestions.settled()
        let serverFailed = model.suggestions.state
        model.suggestions.search("   ")
        let cleared = model.suggestions.state

        // Assert
        #expect(damaged == .unavailable)
        #expect(serverFailed == .found(people: [], serverFailure: .failed(.serverTransient)))
        #expect(RoomCopy.peopleServerFailure(.failed(.serverTransient)) != nil)
        #expect(RoomCopy.peopleServerFailure(.cancelled) == nil)
        #expect(cleared == PeopleSuggestions.none)
    }
}
