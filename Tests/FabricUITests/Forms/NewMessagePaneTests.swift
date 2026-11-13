import AppKit
import FabricCore
import FabricSearch
import FabricStrings
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// New Message's pane (DESIGN.md 3.17.1): the To field's suggestions read and are chosen by a click, by ↓ and Return and
/// by an Accessibility press; each shows the name and the user ID; a full Matrix ID nobody found is offered as typed;
/// a search that found no one or could not read the directory says so; Start Chat asks for the direct chat of one
/// person, creates a private, encrypted group for several, and starts nothing for nobody or a grey chip; Escape closes
/// the suggestions first, then the pane.
@MainActor
struct NewMessagePaneTests {
    /// Ava, whom the account shares a room with.
    nonisolated private static let ava = try! UserId("@ava:example.org")
    /// Ben, whom only the directory lists.
    nonisolated private static let ben = try! UserId("@ben:example.org")

    /// An Accessibility press on a suggestion (VoiceOver, Voice Control, an outside driver) chooses the person, as a
    /// click does.
    @Test func accessibilityPressOnASuggestionChoosesThePerson() async throws {
        // Arrange
        let scene = try await Self.typed("av")
        let row = try #require(scene.pane.picker.panel.rows.first)

        // Act
        let pressed = row.accessibilityPerformPress()

        // Assert
        #expect(pressed)
        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ava])
        #expect(scene.pane.picker.panel.isHidden)
    }

    /// A click on a suggestion chooses the person.
    @Test func clickOnASuggestionChoosesThePerson() async throws {
        // Arrange
        let scene = try await Self.typed("av")
        let row = try #require(scene.pane.picker.panel.rows.last)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))

        // Act
        row.mouseDown(with: click)

        // Assert
        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ben])
    }

    /// ↓ then Return chooses the second person.
    @Test func downAndReturnChooseTheHighlightedPerson() async throws {
        // Arrange
        let scene = try await Self.typed("av")

        // Act
        scene.press(#selector(NSResponder.moveDown(_:)))
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Assert
        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ben])
    }

    /// Every suggestion shows the name and the user ID, and VoiceOver reads both, the known person first.
    @Test func everySuggestionShowsAndReadsTheNameAndTheID() async throws {
        // Arrange
        let typed = "av"

        // Act
        let scene = try await Self.typed(typed)
        let panel = scene.pane.picker.panel

        // Assert
        #expect(panel.suggestions.map(\.user) == [Self.ava, Self.ben])
        #expect(panel.suggestions.allSatisfy { $0.showsUserID })
        #expect(
            panel.rows.map { $0.accessibilityLabel() } == [
                L10n.peopleSuggestionSpoken(name: UserText("Ava Chen"), userID: Self.ava.rawValue),
                L10n.peopleSuggestionSpoken(name: UserText("Ben Ito"), userID: Self.ben.rawValue),
            ])
        #expect(panel.rows.allSatisfy { $0.accessibilityLabel()?.contains("example.org") == true })
        #expect(panel.rows.map { $0.accessibilityRole() } == [.button, .button])
    }

    /// A full Matrix ID nobody found is offered as typed, and choosing it makes a person chip.
    @Test func fullMatrixIDNobodyFoundIsOfferedAsTyped() async throws {
        // Arrange
        let stranger = "@stranger:remote.test"
        let scene = try await Self.typed(stranger)

        // Act
        let offered = scene.pane.picker.panel.suggestions.map(\.user.rawValue)
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Assert
        #expect(offered == [stranger])
        #expect(scene.pane.picker.panel.notice == nil)
        #expect(scene.pane.field.tokens.map(\.user?.rawValue) == [stranger])
    }

    /// Text that finds no one says so and names the way out: the full Matrix ID on the account's server.
    @Test func searchThatFindsNoOneSaysSo() async throws {
        // Arrange
        let typed = "zz top"

        // Act
        let scene = try await Self.typed(typed)
        let panel = scene.pane.picker.panel

        // Assert
        #expect(panel.isHidden == false)
        #expect(panel.suggestions.isEmpty)
        #expect(panel.notice == L10n.peopleSearchNoMatch(server: "example.org"))
    }

    /// A directory the server would not search (disabled, refused, unreachable) says so under the people found here.
    @Test func directoryThatCannotBeSearchedSaysSo() async throws {
        // Arrange
        let typed = "av"

        // Act
        let scene = try await Self.typed(typed, failure: .failed(.serverTransient))
        let panel = scene.pane.picker.panel

        // Assert
        #expect(panel.suggestions.map(\.user) == [Self.ava, Self.ben])
        #expect(panel.notice == L10n.peopleSearchDirectoryFailed(server: "example.org"))
    }

    /// One person: Start Chat asks the window for the direct chat with them and creates nothing itself.
    @Test func startWithOnePersonAsksForTheirDirectChat() async throws {
        // Arrange
        let scene = try await Self.typed("av")
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Act
        _ = scene.pane.startButton.accessibilityPerformPress()

        // Assert
        #expect(scene.requests == [.directChat(Self.ava)])
        #expect(!scene.gateways.asked.contains { $0.hasPrefix("create") })
    }

    /// Return in the emptied field starts as Start Chat does.
    @Test func returnInTheEmptiedFieldStarts() async throws {
        // Arrange
        let scene = try await Self.typed("av")
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Act
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Assert
        #expect(scene.requests == [.directChat(Self.ava)])
    }

    /// Several people: Start Chat creates one private, encrypted group inviting them, and the pane hands it to the
    /// window once made.
    @Test func startWithSeveralPeopleCreatesAPrivateEncryptedGroup() async throws {
        // Arrange
        let group = try RoomId("!group:example.org")
        let scene = try await Self.typed("av") { spec in
            spec.visibility == .privateRoom && spec.encrypted && spec.name.isEmpty ? .created(group) : .failed(.storage)
        }
        scene.press(#selector(NSResponder.insertNewline(_:)))
        try await scene.type("av")
        scene.press(#selector(NSResponder.insertNewline(_:)))

        // Act
        _ = scene.pane.startButton.accessibilityPerformPress()
        try await scene.settleGroup()

        // Assert
        #expect(scene.gateways.asked.filter { $0.hasPrefix("create") } == ["create "])
        #expect(scene.created.map(\.invitees) == [[Self.ava, Self.ben]])
        #expect(scene.requests == [.groupCreated(group)])
    }

    /// Nobody chosen, or a grey chip that finds no one: Start Chat says so under the To row and asks nothing.
    @Test func startWithNobodyOrAGreyChipSaysSoAndAsksNothing() async throws {
        // Arrange
        let scene = try await Self.typed("")

        // Act
        scene.pane.start()
        let nobody = scene.pane.notice.stringValue
        scene.pane.field.add(PersonToken(unknown: "zz top"))
        scene.pane.start()
        let grey = scene.pane.notice.stringValue

        // Assert
        #expect(nobody == L10n.newMessageNobodyChosen())
        #expect(grey == L10n.newMessageUnknownChosen())
        #expect(scene.requests.isEmpty)
        #expect(!scene.gateways.asked.contains { $0.hasPrefix("create") })
    }

    /// Escape closes the open suggestions first and keeps the pane; a second Escape asks the window to close it.
    @Test func escapeClosesTheSuggestionsThenThePane() async throws {
        // Arrange
        let scene = try await Self.typed("av")

        // Act
        scene.press(#selector(NSResponder.cancelOperation(_:)))
        let afterFirst = (scene.pane.picker.panel.isHidden, scene.requests)
        scene.press(#selector(NSResponder.cancelOperation(_:)))

        // Assert
        #expect(afterFirst.0)
        #expect(afterFirst.1.isEmpty)
        #expect(scene.requests == [.cancel])
    }

    /// The pane's controls are named for Accessibility: the pane, the To field and Start Chat.
    @Test func paneControlsAreNamed() async throws {
        // Arrange
        let typed = ""

        // Act
        let scene = try await Self.typed(typed)

        // Assert
        #expect(scene.pane.view.accessibilityLabel() == L10n.newMessagePaneTitle())
        #expect(scene.pane.field.input.accessibilityLabel() == L10n.newMessageToLabel())
        #expect(scene.pane.startButton.accessibilityLabel() == L10n.newMessageStartChat())
    }

    /// A pane in a window, its search answering Ava (known here) and Ben (the directory) for "av", no one otherwise,
    /// with `failure` as the directory's, after `text` was typed and the search's answer drawn.
    private static func typed(
        _ text: String, failure: PeopleDirectoryFailure? = nil,
        create: @escaping @Sendable (CreateRoomSpec) async -> RoomCreationOutcome = { _ in .failed(.storage) }
    ) async throws -> PaneScene {
        var script = ScriptedRoomGateways.Script()
        script.people = { typed in
            typed == "av"
                ? PeopleSearchResult(
                    people: [
                        PersonResult(user: ava, displayName: UserText("Ava Chen"), source: .local),
                        PersonResult(user: ben, displayName: UserText("Ben Ito"), source: .directory),
                    ], serverFailure: failure)
                : PeopleSearchResult(people: [], serverFailure: failure)
        }
        let created = CreatedSpecs()
        script.create = { spec in
            created.add(spec)
            return await create(spec)
        }
        let scene = PaneScene(gateways: ScriptedRoomGateways(script), created: created)
        if !text.isEmpty {
            try await scene.type(text)
        }
        return scene
    }
}

/// The specs the scripted creator was asked for.
private final class CreatedSpecs: Sendable {
    /// The specs.
    private let specs = Mutex<[CreateRoomSpec]>([])

    /// Records `spec`.
    func add(_ spec: CreateRoomSpec) {
        specs.withLock { $0.append(spec) }
    }

    /// The specs so far.
    var all: [CreateRoomSpec] {
        specs.withLock { $0 }
    }
}

/// A New Message pane in an offscreen window over scripted gateways, with what it asked of the window.
@MainActor
private final class PaneScene {
    /// The gateways.
    let gateways: ScriptedRoomGateways
    /// The suggestions.
    let people: PeopleSuggestionsModel
    /// The group's creation.
    let group: CreateRoomModel
    /// The pane.
    let pane: NewMessagePaneController
    /// The window holding it.
    let window: NSWindow
    /// What the pane asked.
    private(set) var requests: [NewMessageRequest] = []
    /// What the creator was asked.
    private let specs: CreatedSpecs

    /// A scene over `gateways`.
    init(gateways: ScriptedRoomGateways, created: CreatedSpecs) {
        let time = ManualTimeSource().timeSource
        self.gateways = gateways
        specs = created
        people = PeopleSuggestionsModel(finder: gateways, time: time)
        group = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: time)
        pane = NewMessagePaneController(people: people, group: group, server: "example.org")
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentViewController = pane
        pane.onRequest = { [weak self] request in self?.requests.append(request) }
        draw()
    }

    /// The specs created.
    var created: [CreateRoomSpec] {
        specs.all
    }

    /// Types `text` into the To field as keystrokes do and draws the search's answer.
    func type(_ text: String) async throws {
        pane.field.text = text
        pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        await people.settled()
        draw()
    }

    /// Presses `key` in the To field.
    func press(_ key: Selector) {
        _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: key)
        draw()
    }

    /// Waits for the group's creation to end and draws it.
    func settleGroup() async throws {
        await group.settled()
        draw()
    }

    /// Runs the window's constraint and layout pass, in which the pane applies its models.
    func draw() {
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
