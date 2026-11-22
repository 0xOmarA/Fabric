import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// The people screens (DESIGN.md 3.13, 3.6) replaying Slack captures with their own rooms, people and words, each written
/// with a side-by-side PNG beside it, the capture (or its modal, cropped) on the left and Fabric on the right at the same
/// height (the owner's bar: "identical with the exception of the liquid glass and the modern look").
///
/// 1. `channel-header/039`: a channel's details on their About tab (2x), against the details sheet of a room of the same
///    name and topic, at the capture's 578 by 581.5 pt.
/// 2. `channel-header/041`: a channel's details on their Members tab, against the details sheet's Members tab of a room
///    of the same name and people.
/// 3. The 2026 gallery's profile pane: the profile pane beside a conversation, against the profile panel of a one-to-one
///    conversation with a person of the same name and local time, in a window scaled as the replica scenes scale theirs.
/// 4. The 2026 gallery's search: a query with nothing found, against Fabric's results for the same query.
/// 5. `channel-header/043`: a private channel's details on their Settings tab (2x), against the details sheet's Settings
///    tab of a private room of the same name, at 580 by 640 pt.
/// 6. `people/024`: Slack's current profile card (2x, the card cropped out of the capture), against Fabric's profile
///    card of a person of the same name, status and local time, rendered at the crop's size with the card at its top.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PeopleReplicaRenders {
    /// The details sheet's About tab against `channel-header/039`, whose topic sets "on track" in bold: the topic's HTML
    /// rendering (`m.topic`) carries it.
    @Test func detailsAboutAgainstSlacksChannelDetails() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.aboutTab

        // Act
        let run = try await DesignScene.run(cloning: .replica("sieun")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "sieun")
            try await world.at(CorpusTime.monday(hour: 9, minute: 0))
            let room = try await world.ownRoom("sglab-launch-1007")
            let topic = "Launch Oct 14 \u{1F680} on track runbook https://example.com/runbook"
            let html = "Launch Oct 14 \u{1F680} <strong>on track</strong> runbook https://example.com/runbook"
            try await PeopleReplica.state(
                "m.room.topic",
                ["topic": .string(topic), "m.topic": ["m.text": [["mimetype": "text/html", "body": .string(html)], ["body": .string(topic)]]]],
                of: room, in: scene)
            try await world.at(CorpusTime.monday(hour: 9, minute: 5))
            try await world.settle()
            return try await PeopleReplica.renderSheet(capture, of: room, tab: .about, in: scene, into: folder)
        }

        // Assert
        let tabs = run.value.tabs
        #expect(tabs.first == .about)
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// The details sheet's Settings tab of a private room against `channel-header/043`.
    @Test func detailsSettingsAgainstSlacksSettingsTab() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.settingsTab

        // Act
        let run = try await DesignScene.run(cloning: .replica("sieun")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "sieun")
            try await world.at(CorpusTime.monday(hour: 9, minute: 0))
            let room = try await world.ownRoom("sg1003-private-test")
            try await PeopleReplica.state("m.room.join_rules", ["join_rule": "invite"], of: room, in: scene)
            try await world.at(CorpusTime.monday(hour: 9, minute: 5))
            try await world.settle()
            return try await PeopleReplica.renderSheet(capture, of: room, tab: .settings, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.tabs.contains(.settings))
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// The profile card a click on a person opens against Slack's current card (`people/024`), which is the user's own:
    /// sieun's card as sieun sees it, "sieun (you)".
    @Test func profileCardAgainstSlacksProfileCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.profileCard

        // Act
        let run = try await DesignScene.run(cloning: .replica("sieun")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "sieun")
            try await world.at(CorpusTime.monday(hour: 10, minute: 24))
            let carmen = try await world.person("carmen", "Carmen Vega")
            let room = try await world.ownRoom("channel")
            try await PeopleReplica.join(carmen, room, in: scene)
            try await world.settle()
            return try await PeopleReplica.renderCard(capture, of: try world.own, showing: room, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// The details sheet's Members tab against `channel-header/041`.
    @Test func detailsMembersAgainstSlacksChannelMembers() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.membersTab

        // Act
        let run = try await DesignScene.run(cloning: .replica("noah.tremblay11")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "noah.tremblay11")
            try await world.at(CorpusTime.monday(hour: 9, minute: 0))
            let info = try await world.person("infosolutions", "InfoSolutions")
            let room = try await world.ownRoom("proj-01")
            try await PeopleReplica.join(info, room, in: scene)
            try await world.at(CorpusTime.monday(hour: 9, minute: 5))
            try await world.settle()
            return try await PeopleReplica.renderSheet(capture, of: room, tab: .members, members: 2, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.tabs.contains(.members))
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// The profile panel against the gallery's profile pane, the person reported online with a status message, which the
    /// pane shows under the name as the gallery's pane does, and sharing London's time zone, which reads "8:59 PM local
    /// time" on UTC in late October as the pane's line does.
    @Test func profilePanelAgainstSlacksProfilePane() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.profilePane

        // Act
        let run = try await DesignScene.run(cloning: .replica("Research")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "Research")
            try await world.at(CorpusTime.monday(hour: 20, minute: 29))
            let person = try await world.person("research", "Research account")
            let direct = try await world.directRoom(with: person)
            try await world.at(CorpusTime.monday(hour: 20, minute: 38))
            _ = try await world.says(person, "A quick social thread for the ScreenRove sample workspace.", in: direct)
            PeopleReplica.present(person, "online", status: "Heads down on field notes", on: scene)
            scene.worlds.org.routes.setTimeZone(of: person.account.userId, to: "Europe/London")
            try await world.at(CorpusTime.monday(hour: 20, minute: 59))
            try await world.settle()
            return try await PeopleReplica.renderPanel(capture, showing: direct, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.panelOpen)
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }

    /// The results of a query with nothing found against the gallery's search.
    @Test func searchResultsAgainstSlacksSearch() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "people-replica")
        let capture = PeopleCapture.search

        // Act
        let run = try await DesignScene.run(cloning: .replica("Research")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "Research")
            try await world.at(CorpusTime.monday(hour: 20, minute: 29))
            let social = try await world.ownRoom("social")
            try await world.at(CorpusTime.monday(hour: 20, minute: 38))
            _ = try await world.ownSays("A quick social thread for the ScreenRove sample workspace.", in: social)
            try await world.settle()
            return try await PeopleReplica.renderSearch(capture, query: "field notes", showing: social, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.resultsOpen)
        #expect(run.value.outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) })
    }
}

/// A Slack capture of the people screens: where it is, the part of it the comparison takes (the modal, cropped out of
/// a window), and the size Fabric renders at to match.
struct PeopleCapture {
    /// The render's state name.
    let state: String
    /// The capture's path under `.build/design-refs/slack/` of the main checkout.
    let reference: String
    /// The part of the capture compared, in its pixels; nil for the whole capture.
    let crop: CGRect?
    /// The size Fabric renders at, in points.
    let size: DesignSize

    /// `channel-header/039`, a 2x crop of the modal's top 581.5 pt.
    static let aboutTab = PeopleCapture(
        state: "slack-039-about", reference: "channel-header/039-channel-details-about-tab-filled-light.png", crop: nil,
        size: DesignSize(width: 580, height: 582))
    /// `channel-header/043`, a 2x crop of the modal's top 640 pt.
    static let settingsTab = PeopleCapture(
        state: "slack-043-settings", reference: "channel-header/043-channel-details-settings-tab-private-light.png",
        crop: CGRect(x: 0, y: 0, width: 1152, height: 1280), size: DesignSize(width: 580, height: 640))
    /// `people/024`, the current card at 2x cropped out of the capture: 684 pixels between its edges (340 pt and its
    /// 1 pt border each side), 536 pixels down to under its foot.
    static let profileCard = PeopleCapture(
        state: "slack-024-profile-card", reference: "people/024-profile-card-card-vs-pane-truncation-light.png",
        crop: CGRect(x: 106, y: 0, width: 684, height: 536), size: DesignSize(width: 342, height: 268))
    /// `channel-header/041`, the modal at about 1.17x inside a window.
    static let membersTab = PeopleCapture(
        state: "slack-041-members", reference: "channel-header/041-channel-details-members-tab-light.png",
        crop: CGRect(x: 84, y: 29, width: 696, height: 734), size: DesignSize(width: 580, height: 612))
    /// The gallery's profile pane (1024 by 640 at 1x; sidebar edge at 287 pixels, scaled as the replica scenes are).
    static let profilePane = PeopleCapture(
        state: "gallery-profile", reference: "gallery-2026-11/01-desktop-app/slack-product-social-profile.jpg", crop: nil,
        size: DesignSize(width: 1185, height: 740))
    /// The gallery's search with nothing found.
    static let search = PeopleCapture(
        state: "gallery-search", reference: "gallery-2026-11/01-desktop-app/slack-product-search.jpg", crop: nil,
        size: DesignSize(width: 1185, height: 740))

    /// The capture's file in the main checkout.
    var referenceURL: URL {
        DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
    }
}

/// What a people replica rendered.
struct PeopleReplicaRun {
    /// The renders, light then dark.
    let outputs: [RenderOutput]
    /// The sheet's tabs, for a sheet.
    var tabs: [DetailsTab] = []
    /// Whether the profile panel was open.
    var panelOpen = false
    /// Whether the results card was open.
    var resultsOpen = false
}

/// The people replicas' steps: the room state a capture needs, opening the surface, rendering light and dark and
/// writing the side-by-side beside the light render.
@MainActor
enum PeopleReplica {
    /// Sets `room`'s topic as Fabric's account.
    static func topic(_ text: String, of room: RoomId, in scene: DesignScene) async throws {
        let corpus = try corpus(of: scene)
        _ = try await corpus.request(
            scene.noorAccount, on: scene.worlds.org, .put, "rooms/\(DesignCorpus.segment(room.rawValue))/state/m.room.topic/", body: ["topic": .string(text)])
    }

    /// Sets `room`'s state `type` to `content` as Fabric's account.
    static func state(_ type: String, _ content: JSONValue, of room: RoomId, in scene: DesignScene) async throws {
        let corpus = try corpus(of: scene)
        _ = try await corpus.request(scene.noorAccount, on: scene.worlds.org, .put, "rooms/\(DesignCorpus.segment(room.rawValue))/state/\(type)/", body: content)
    }

    /// Every `/sync` from now on reports `person` in `state` with the status message `status`, as a homeserver's
    /// top-level `presence`.
    static func present(_ person: ReplicaPerson, _ state: String, status: String, on scene: DesignScene) {
        let event: JSONValue = [
            "type": "m.presence", "sender": .string(person.account.userId.rawValue),
            "content": ["presence": .string(state), "currently_active": .bool(state == "online"), "last_active_ago": 0, "status_msg": .string(status)],
        ]
        scene.worlds.org.server.shape(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/sync"), .setting(JSONPath(.key("presence")), ["events": [event]]))
    }

    /// `person` joins `room`, which Fabric's account made public, under their name.
    static func join(_ person: ReplicaPerson, _ room: RoomId, in scene: DesignScene) async throws {
        _ = try await person.peer.sync()
        try await person.peer.join(room)
        let corpus = try corpus(of: scene)
        _ = try await corpus.request(
            person.account, on: scene.worlds.org, .put,
            "rooms/\(DesignCorpus.segment(room.rawValue))/state/m.room.member/\(DesignCorpus.segment(person.account.userId.rawValue))",
            body: ["membership": "join", "displayname": .string(person.name)])
    }

    /// The corpus of the scene's signed-in session, for its requests.
    private static func corpus(of scene: DesignScene) throws -> DesignCorpus {
        guard let session = scene.composition.window?.session else {
            throw CorpusFailure.world("the people replica has not signed in")
        }
        return DesignCorpus(scene: scene, session: session)
    }

    /// The scene's main window.
    private static func window(of scene: DesignScene) throws -> MainWindowController {
        guard let window = scene.composition.window else {
            throw DesignSceneFailure.noWindow
        }
        return window
    }

    /// Opens `room`'s details sheet on `tab` once it lists `members` members, in a window as tall as the capture's sheet
    /// needs, renders it light and dark at the capture's size, and writes the side-by-side.
    static func renderSheet(
        _ capture: PeopleCapture, of room: RoomId, tab: DetailsTab, members: Int = 1, in scene: DesignScene, into folder: RenderRunFolder
    ) async throws -> PeopleReplicaRun {
        let window = try window(of: scene)
        guard let session = window.session else {
            throw CorpusFailure.world("no session")
        }
        let height = CGFloat(capture.size.height) + DetailsMetrics.sheetWindowMargin
        await scene.operate("people.windowSize") {
            window.window?.setFrame(NSRect(x: 0, y: 0, width: 1100, height: height), display: false)
        }
        await scene.show(room, in: session)
        try await scene.settle("the room's facts") { window.headerFacts != nil && window.conversation != .none }
        await scene.operate("people.openDetails") { window.perform(.toggleInspector) }
        try await scene.settle("the room's sheet with its members") { window.details.sheet != nil && (window.details.feed?.shown?.count ?? 0) >= members }
        let sheet = try #require(window.details.sheet)
        let sheetWindow = try #require(window.details.sheetWindow)
        if tab != .about {
            await scene.operate("people.tab") { sheet.select(tab) }
        }
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "people-replica", state: capture.state, appearance: appearance, size: capture.size)
            outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
        }
        try PeopleReplica.sideBySide(capture, render: outputs[0])
        let tabs = sheet.content.tabs
        await scene.operate("people.closeDetails") { window.perform(.toggleInspector) }
        return PeopleReplicaRun(outputs: outputs, tabs: tabs)
    }

    /// Shows the one-to-one conversation `room` in a window of the capture's size with its profile panel open, renders it
    /// light and dark, and writes the side-by-side.
    static func renderPanel(_ capture: PeopleCapture, showing room: RoomId, in scene: DesignScene, into folder: RenderRunFolder) async throws
        -> PeopleReplicaRun
    {
        let window = try window(of: scene)
        guard let session = window.session else {
            throw CorpusFailure.world("no session")
        }
        try await size(window, to: capture.size, in: scene)
        await scene.show(room, in: session)
        try await scene.settle("the conversation's facts") { window.headerFacts != nil && window.conversation != .none }
        await scene.operate("people.openProfile") { window.perform(.toggleInspector) }
        try await scene.settle("the profile panel") { window.details.panel != nil }
        try await scene.settle("the person's presence on the panel") { window.details.panel?.content.presence != nil }
        try await scene.settle("the person's local time on the panel") { window.details.panel?.content.localTime != nil }
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "people-replica", state: capture.state, appearance: appearance, size: capture.size)
            outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
        }
        try PeopleReplica.sideBySide(capture, render: outputs[0])
        return PeopleReplicaRun(outputs: outputs, panelOpen: window.details.panel != nil)
    }

    /// Searches `query` beside `room` in a window of the capture's size, renders the results light and dark, and writes
    /// the side-by-side.
    static func renderSearch(_ capture: PeopleCapture, query: String, showing room: RoomId, in scene: DesignScene, into folder: RenderRunFolder)
        async throws -> PeopleReplicaRun
    {
        let window = try window(of: scene)
        guard let session = window.session else {
            throw CorpusFailure.world("no session")
        }
        try await size(window, to: capture.size, in: scene)
        await scene.show(room, in: session)
        let search = try #require(window.search)
        await scene.operate("people.search") { search.search(for: query) }
        try await scene.settle("the results' answer") { switch search.page.model.state {
            case .shown, .failed: true
            case .idle, .loading: false
            } }
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "people-replica", state: capture.state, appearance: appearance, size: capture.size)
            outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
        }
        try PeopleReplica.sideBySide(capture, render: outputs[0])
        return PeopleReplicaRun(outputs: outputs, resultsOpen: search.isOpen)
    }

    /// Opens the profile card of `user` over `room` as a click does, then draws the card of the same person with the
    /// capture's status and local time (the presence and time zone the runtime would hold, which the replica's server
    /// does not send), in a window of the capture's size; renders it light and dark, and writes the side-by-side.
    static func renderCard(_ capture: PeopleCapture, of user: UserId, showing room: RoomId, in scene: DesignScene, into folder: RenderRunFolder)
        async throws -> PeopleReplicaRun
    {
        let window = try window(of: scene)
        guard let session = window.session else {
            throw CorpusFailure.world("no session")
        }
        await scene.show(room, in: session)
        let own = session.surface.account.userId
        try await scene.settle("the person's member event") {
            user == own ? window.headerFacts != nil : window.headerFacts?.profiles.contains { $0.user == user && $0.name != nil } == true
        }
        await scene.operate("people.card") { window.showProfileCard(of: user, in: session, at: CGPoint(x: 300, y: 300)) }
        try await scene.settle("the profile card") { window.details.card != nil }
        let opened = try #require(window.details.card).content
        let card = ProfileCardController(
            content: ProfileCardContent(
                name: opened.name, userID: opened.userID, avatar: opened.avatar, isVerified: false, presence: .online,
                status: "In my 6th meeting about reducing meetings. Back when the agenda is.", localTime: "10:24 AM", offersMessage: opened.offersMessage,
                isYou: opened.isYou)
        ) { _ in }
        // A titled window with no visible title, as the details sheet's, which the renderer can mark.
        let cardWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: capture.size.width, height: capture.size.height), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: true)
        await scene.operate("people.cardWindow") {
            cardWindow.titleVisibility = .hidden
            cardWindow.titlebarAppearsTransparent = true
            cardWindow.isReleasedWhenClosed = false
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                cardWindow.standardWindowButton(button)?.isHidden = true
            }
            // The card in its popover card (`CardPopover`: its corners, edge and fill) at its own size inside the
            // capture's frame, 1 pt in as Slack's card sits inside its border; the shadow's margin falls outside.
            let frame = NSView(frame: CGRect(x: 0, y: 0, width: capture.size.width, height: capture.size.height))
            cardWindow.contentView = frame
            cardWindow.setContentSize(NSSize(width: capture.size.width, height: capture.size.height))
            let popover = CardPopover(content: card)
            let size = popover.size
            let margin = CardPopoverFrame.margin
            popover.frame.frame = CGRect(x: 1 - margin, y: CGFloat(capture.size.height) - 1 - size.height + margin, width: size.width, height: size.height)
            frame.addSubview(popover.frame)
            cardWindow.layoutIfNeeded()
        }
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let key = try RenderKey(surface: "people-replica", state: capture.state, appearance: appearance, size: capture.size)
            outputs.append(try await scene.render(RenderRequest(key: key), of: cardWindow, into: folder))
        }
        try PeopleReplica.sideBySide(capture, render: outputs[0])
        return PeopleReplicaRun(outputs: outputs)
    }

    /// Sizes the main window to `size`.
    private static func size(_ window: MainWindowController, to size: DesignSize, in scene: DesignScene) async throws {
        await scene.operate("people.windowSize") {
            guard let shown = window.window else {
                return
            }
            shown.setFrame(NSRect(origin: shown.frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
            shown.layoutIfNeeded()
        }
        try await scene.waitForRenderable()
    }

    /// Writes the side-by-side of `capture` (cropped where it says) and `render` beside the render, when the capture is
    /// on this Mac.
    static func sideBySide(_ capture: PeopleCapture, render: RenderOutput) throws {
        let reference = capture.referenceURL
        guard FileManager.default.fileExists(atPath: reference.path(percentEncoded: false)) else {
            return
        }
        let output = render.png.deletingLastPathComponent().appending(path: "\(capture.state).side-by-side.png")
        guard let crop = capture.crop else {
            try SideBySide.write(reference: reference, render: render.png, to: output)
            return
        }
        guard let source = CGImageSourceCreateWithURL(reference as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let cropped = image.cropping(to: crop)
        else {
            throw RenderFailure.unreadable(reference.path(percentEncoded: false))
        }
        let croppedURL = render.png.deletingLastPathComponent().appending(path: "\(capture.state).reference.png")
        guard let destination = CGImageDestinationCreateWithURL(croppedURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderFailure.encoding
        }
        CGImageDestinationAddImage(destination, cropped, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw RenderFailure.write(croppedURL.path(percentEncoded: false), "the cropped capture")
        }
        try SideBySide.write(reference: croppedURL, render: render.png, to: output)
    }
}
