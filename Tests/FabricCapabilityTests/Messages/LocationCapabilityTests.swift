import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Location through the app as it ships (DESIGN.md C57): Alice shares a room with Bob, a nio client, and chooses Location
/// in the composer's Add menu. Positions come from a stand-in location source, never from macOS, so no test asks for
/// permission or reads a real device. The position is shown in the window's Location sheet (the scripted prompts answer
/// it as Alice would) and nothing is sent until she confirms. Bob's nio and tuwunel say what arrived.
///
/// Breakage (recorded 2026-11-13): without the window's location sender, the Add menu holds Photos… and Files… only, and
/// the first test stops at "the Add menu's Location".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LocationCapabilityTests {
    /// The position the stand-in source reports.
    static let source = FixedLocationSource.at(latitude: 51.5007, longitude: -0.1246, accuracy: 35)

    /// A fix of 51.5007, -0.1246 within 35 m: the sheet shows that position, Alice writes "Meeting point" and sends, and
    /// Bob's nio receives one `m.location` from Alice whose `geo_uri` carries the position and its uncertainty and whose
    /// body is her description.
    @Test func locationFromTheAddMenuIsShownThenReachesNioWithItsDescription() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: Self.source)
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.locationDescription = "Meeting point"

            // Act
            try await app.chooseLocation()
            try await app.settle("Bob's nio received the location", untilAsync: {
                (try? await bob.locations(in: room).isEmpty) == false
            })

            // Assert
            let received = try await bob.locations(in: room)
            #expect(app.prompts.locationPreviews.map(\.coordinates) == ["51.5007, -0.1246"])
            #expect(app.prompts.locationPreviews.map(\.metres) == [35])
            #expect(received == [ReceivedLocation(sender: alice.userID, geo: "geo:51.5007,-0.1246;u=35", body: "Meeting point")])
            #expect(app.prompts.informations.isEmpty)
        }
    }

    /// Sent with no description, the body names the place as a location with its coordinates, so a client that shows no
    /// locations still says where.
    @Test func locationWithoutADescriptionHasTheCoordinatesAsItsBody() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: Self.source)
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.locationDescription = ""

            // Act
            try await app.chooseLocation()
            try await app.settle("Bob's nio received the location", untilAsync: {
                (try? await bob.locations(in: room).isEmpty) == false
            })

            // Assert
            let received = try await bob.locations(in: room)
            #expect(received.map(\.geo) == ["geo:51.5007,-0.1246;u=35"])
            #expect(received.map(\.body) == ["Location (51.5007, -0.1246)"])
        }
    }

    /// Alice closes the sheet without sending: the position was shown, and nothing reaches tuwunel.
    @Test func cancelledLocationSheetSendsNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: Self.source)
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.locationDescription = nil

            // Act
            try await app.chooseLocation()
            try await app.settle("the Location sheet shown") { app.prompts.locationPreviews.count == 1 }

            // Assert
            let history = try await scenario.server.history(of: room, as: bob.account)
            #expect(!history.contains { $0.type == "m.room.message" && $0.sender == alice.userID })
        }
    }

    /// Location is refused by macOS: nothing reaches Bob, Alice is told how to allow it, and the sheet's button opens
    /// Privacy & Security › Location Services.
    @Test func refusedLocationSendsNothingAndOpensLocationServices() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: FixedLocationSource(.refused(.denied)))
            _ = try await app.signIn(alice)
            try await app.open(room)
            let panes = try #require(app.parts.systemSettings as? RecordedSettingsPanes)

            // Act
            try await app.chooseLocation()
            try await app.settle("Alice told why") { !app.prompts.confirmations.isEmpty }

            // Assert
            let history = try await scenario.server.history(of: room, as: bob.account)
            #expect(app.prompts.confirmations.map(\.message) == ["Fabric can't use your location"])
            #expect(app.prompts.confirmations.map(\.detail) == ["Allow Fabric in System Settings › Privacy & Security › Location Services, then choose Location again."])
            #expect(panes.opened == [.locationPrivacy])
            #expect(app.prompts.locationPreviews.isEmpty)
            #expect(try await bob.locations(in: room).isEmpty)
            #expect(!history.contains { $0.type == "m.room.message" && $0.sender == alice.userID })
        }
    }

    /// Where the room's power levels refuse Alice's messages, the Add menu offers no Location once her app has read
    /// them; in a room that takes her messages it does.
    @Test func locationIsOfferedOnlyWhereTheRoomTakesTheMessage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let open = try await bob.createRoom(named: "Meet", members: [alice])
            let readOnly = try await bob.createRoom(named: "Announcements", members: [alice])
            try await scenario.server.setEventLevel(of: "m.room.message", to: 100, in: readOnly, as: bob.account)
            let app = try await scenario.launchApp(location: Self.source)
            _ = try await app.signIn(alice)
            let surface = try app.window.pane.composerSurface

            // Act
            try await app.open(open)
            let inOpen = surface.addMenu().items.map(\.title)
            try await app.open(readOnly)
            try await app.settle("the room's power levels read") { surface.dropAcceptance == .refused(.cannotSend) }
            let inReadOnly = surface.addMenu().items.map(\.title)

            // Assert
            #expect(inOpen.contains("Location"))
            #expect(!inReadOnly.contains("Location"))
        }
    }

    /// Bob sends two locations over tuwunel: one at 51.50081, -0.12472 within 35 m described "Meeting point", one whose
    /// `geo_uri` is past the pole. Alice's row of the first reads the description and the position, offers Open in Maps,
    /// and opens nothing until she chooses it; then the opener gets one Apple Maps link with the position and the
    /// description. The second row reads the description alone and offers no Open in Maps.
    ///
    /// Breakage (2026-11-15, the row before its card): the label read "Bob, time, Location" and the actions held no Open
    /// in Maps, so the first expectation on the label failed.
    @Test func receivedLocationReadsItsPlaceAndPositionAndOpensMapsOnlyWhenChosen() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: Self.source)
            _ = try await app.signIn(alice)
            try await app.open(room)
            let place: JSONValue = ["msgtype": "m.location", "body": "Meeting point", "geo_uri": "geo:51.50081,-0.12472;u=35"]
            let nowhere: JSONValue = ["msgtype": "m.location", "body": "Nowhere", "geo_uri": "geo:91,0"]
            let shown = try await scenario.server.sendEvent(type: "m.room.message", content: place, to: room, as: bob.account)
            let absurd = try await scenario.server.sendEvent(type: "m.room.message", content: nowhere, to: room, as: bob.account)
            try await app.settle("both locations shown") { (try? app.shownItem(shown)) != nil && (try? app.shownItem(absurd)) != nil }
            let locale = try app.window.timeline.environment.locale
            let english = Locale(identifier: "en_US")
            guard case .location(let item) = try app.shownItem(shown)?.content, let position = LocationCard(item) else {
                throw CapabilityFailure.noForm("a location card on Bob's first location")
            }

            // Act
            let label = try app.rowView(of: shown, in: .conversation).accessibilityLabel() ?? ""
            let absurdLabel = try app.rowView(of: absurd, in: .conversation).accessibilityLabel() ?? ""
            let openedBefore = app.openedInBrowser
            try await app.perform(.openInMaps, on: shown)

            // Assert
            #expect(label.contains("Location: \u{2068}Meeting point\u{2069}, " + position.coordinates(locale: locale) + ", within 35 m"))
            #expect(position.coordinates(locale: english) == "51.5008° N, 0.1247° W")
            #expect(app.offeredActions(on: shown).contains("Open in Maps"))
            #expect(openedBefore.isEmpty)
            #expect(app.openedInBrowser.map(\.absoluteString).allSatisfy { $0.hasPrefix("maps://?ll=51.50081,-0.12472&q=Meeting%20point&spn=") })
            #expect(app.openedInBrowser.count == 1)
            #expect(absurdLabel.hasSuffix("Location: \u{2068}Nowhere\u{2069}"))
            #expect(!app.offeredActions(on: absurd).contains("Open in Maps"))
        }
    }
}

/// A location message as nio received it.
struct ReceivedLocation: Equatable {
    /// Its sender.
    let sender: UserId
    /// Its `geo_uri`.
    let geo: String
    /// Its `body`.
    let body: String
}

extension CapabilityCounterpart {
    /// The `m.location` messages nio received in `room`, after a sync.
    func locations(in room: RoomId) async throws -> [ReceivedLocation] {
        try await nio.syncOnce()
        return nio.peer.events(named: "room_message").compactMap { event in
            guard (try? event.data.decode(String.self, at: "room_id")) == room.rawValue, let source = event.data["source"],
                let content = source["content"], (try? content.decode(String.self, at: "msgtype")) == "m.location"
            else {
                return nil
            }
            return try? ReceivedLocation(
                sender: source.decode(UserId.self, at: "sender"), geo: content.decode(String.self, at: "geo_uri"), body: content.decode(String.self, at: "body"))
        }
    }
}

extension CapabilityApp {
    /// Chooses Location in the shown room's composer's Add menu.
    /// The menu read is the one the + carries, filled as AppKit fills it before showing it, which is also the menu the
    /// acceptance driver's in-app backend reads in a test copy.
    func chooseLocation() async throws {
        let surface = try window.pane.composerSurface
        guard let menu = surface.plusButton.menu else {
            throw CapabilityFailure.noForm("the menu the composer's + carries")
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        guard let index = menu.items.firstIndex(where: { $0.title == "Location" }) else {
            throw CapabilityFailure.noForm("the Add menu's Location (\(menu.items.map(\.title)))")
        }
        await act { menu.performActionForItem(at: index) }
    }
}
