import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// DESIGN.md 3.32's VoiceOver sweep over the redesigned surfaces as the production composition builds them: every
/// control VoiceOver reaches has a role and its action's name (never its symbol's words), a titled control reads its
/// title and a symbol-only one a tooltip that starts with its label, tabs sit in named tab groups that read their
/// selection, lists are named, decorative parts are hidden, every control and row that shows is reachable, and a
/// search's result count is announced once. Windows stay off screen; the audit reads the live accessibility tree.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VoiceOverSweepTests {
    /// The main window with a conversation and its thread open passes the audit: the toolbar, the rail, the list pane,
    /// the header, the transcript, both message boxes and the thread card. Controls read their actions: Back and
    /// Forward (not the arrows' "Left" and "Right"), Call Options (not "go down"), Find in Conversation without its
    /// key, the conversation's name on the header's title, and the message box's symbol buttons by name.
    @Test func everyControlHasALabelAndTooltip() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let window = open.window.window

        // Act
        window?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: window)
        let labels = VoiceOverSweep.labels(of: window)
        await open.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        for label in [
            L10n.toolbarBack(), L10n.toolbarForward(), L10n.headerCallOptions(), L10n.menuFindInConversation(), L10n.headerMore(), L10n.headerAlerts(),
            "Room 0", L10n.composerSend(), L10n.threadCardMore(),
        ] {
            #expect(labels.contains(label), "no control reads \"\(label)\": \(labels)")
        }
    }

    /// The field the window's cards sit on, with its gutters, is never an element VoiceOver stops on (DESIGN.md 3.0,
    /// 3.32.2): no element of the production window is a `FieldView`.
    @Test func fieldAndGuttersAreNotExposed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)

        // Act
        window.layoutIfNeeded()
        let field = window.contentView as? FieldView
        let exposed = VoiceOverSweep.elements(of: window).filter { $0 is FieldView }
        await open.close()

        // Assert
        #expect(field != nil)
        #expect(field?.isAccessibilityElement() == false)
        #expect(exposed.isEmpty, "\(exposed)")
    }

    /// The rail's Home, DMs and Mentions tabs read as the tab group "Views" with the chosen tab selected, and the
    /// header's tabs as "Conversation Views" with Messages selected; choosing DMs and the Threads tab moves the
    /// selection VoiceOver reads.
    @Test func tabsReadAsNamedTabGroupsWithTheirSelection() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window.window
        let views = L10n.a11yRailViews()
        let conversationViews = L10n.a11yHeaderTabs()
        let before = (rail: Self.selection(in: views, of: window), header: Self.selection(in: conversationViews, of: window))

        // Act
        await open.scene.settled { open.window.shell.rail.tabTiles[1].performClick(nil) }
        open.window.header.tabs[1].performClick(nil)
        let after = (rail: Self.selection(in: views, of: window), header: Self.selection(in: conversationViews, of: window))
        await open.close()

        // Assert
        #expect(before.rail.map(\.label) == [L10n.railHome(), L10n.railDirectMessages(), L10n.railMentions()])
        #expect(before.rail.map(\.selected) == [true, false, false])
        #expect(before.header.map(\.label) == [L10n.headerTabMessages(), L10n.headerTabThreads(), L10n.headerTabPins(), L10n.headerTabFiles()])
        #expect(before.header.map(\.selected) == [true, false, false, false])
        #expect(after.rail.map(\.selected) == [false, true, false])
        #expect(after.header.map(\.selected) == [false, true, false, false])
    }

    /// The members of the group named `group` in `window` as VoiceOver reads them now: label and selection.
    static func selection(in group: String, of window: NSWindow?) -> [(label: String, selected: Bool)] {
        VoiceOverSweep.members(of: group, in: window).map { (AccessibilityAudit.normalised($0.label), VoiceOverSweep.isSelected($0)) }
    }

    /// A change of the list's view is announced once, by the view's name: DMs, then nothing for DMs chosen again, then
    /// Home (DESIGN.md 3.32.6).
    @Test func viewChangesAreAnnouncedOnceEach() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let tiles = open.window.shell.rail.tabTiles

        // Act
        await open.scene.settled { tiles[1].performClick(nil) }
        let first = open.scene.announcements.spoken
        await open.scene.settled { tiles[1].performClick(nil) }
        let again = open.scene.announcements.spoken
        await open.scene.settled { tiles[0].performClick(nil) }
        let back = open.scene.announcements.spoken
        await open.close()

        // Assert
        #expect(first == [L10n.railDirectMessages()])
        #expect(again == first)
        #expect(back == [L10n.railDirectMessages(), L10n.railHome()])
    }

    /// Parts that only repeat or decorate are hidden: the rail's tab captions (the tabs read them), the message box's
    /// placeholder (the text view reads it), the list rows' and the header's glyphs, and the header's member count
    /// (the facepile reads it); the lists are named.
    @Test func decorativePartsAreHiddenAndListsNamed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window.window

        // Act
        window?.layoutIfNeeded()
        let texts = VoiceOverSweep.labels(of: .staticText, in: window)
        let values = Self.staticValues(in: window)
        let images = VoiceOverSweep.labels(of: .image, in: window)
        let lists = VoiceOverSweep.labels(of: .table, in: window)
        await open.close()

        // Assert
        let captions = [L10n.railHome(), L10n.railDirectMessages(), L10n.railMentions()]
        #expect(!values.contains { captions.contains($0) }, "\(values)")
        #expect(!values.contains { $0.hasPrefix("Message ") }, "the placeholder is read: \(values)")
        #expect(!values.contains("2"), "the member count is read beside the facepile: \(values)")
        #expect(images.isEmpty, "\(images)")
        #expect(lists == [L10n.roomListLabel(), L10n.timelineLabel()], "\(lists) \(texts)")
    }

    /// Search results read as a named list whose rows VoiceOver reaches, the tabs as "Result Types" with All
    /// selected and the scope as its radio group; the result count is announced once for the query.
    @Test func searchResultsAreReachableAndTheirCountIsAnnouncedOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        let window = open.window.window

        // Act
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        window?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: window)
        let tabs = Self.selection(in: L10n.a11ySearchTabs(), of: window)
        let scope = Self.selection(in: L10n.searchScopeLabel(), of: window)
        let rows = VoiceOverSweep.report(of: window).elements.filter { $0.role == .row && $0.path.contains { $0.hasPrefix("SearchResultsTableView") } }
        let spoken = open.scene.announcements.spoken
        await open.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        #expect(rows.count >= 2, "\(rows.map(\.label))")
        #expect(tabs.map(\.selected) == [true, false, false, false], "\(tabs.map(\.label))")
        #expect(scope.map(\.selected) == [true, false], "\(scope.map(\.label))")
        #expect(spoken.filter { $0 == SearchWords.count(2) }.count == 1, "\(spoken)")
    }

    /// The call window's controls read their names (the microphone, camera, screen share and leave controls among
    /// them), its glyphs are hidden, and nothing in it is unreachable; the main window in the call passes too.
    @Test func callWindowControlsReadTheirNames() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try await CallShellCompositionTests.connect(in: open)
        let coordinator = open.session.calls.coordinator
        await open.scene.settle { coordinator.window(for: open.rooms[0]) != nil }
        let call = coordinator.window(for: open.rooms[0])?.window

        // Act
        call?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: call)
        let main = VoiceOverSweep.findings(of: open.window.window)
        let images = VoiceOverSweep.labels(of: .image, in: call)
        await open.session.calls.registry.hangUp(in: open.rooms[0])
        await open.close()

        // Assert
        #expect(call != nil)
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        #expect(main.isEmpty, "\(main.joined(separator: "\n"))")
        #expect(!images.contains { AccessibilityAudit.symbolWords.contains($0) }, "\(images)")
    }

    /// A health problem's card and the list pane's footer pass the audit, and the card's problem is announced.
    @Test func healthCardAndFooterPassTheAudit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)

        // Act
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        let health = open.session.health
        await open.scene.settle { health.selection == .banner(.delivery(.sessionEnded)) }
        open.window.window?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: open.window.window)
        let spoken = open.scene.announcements.spoken
        await open.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        #expect(spoken.count == 1, "\(spoken)")
    }

    /// The conversation's details beside it and the invite form pass the audit: the details' rows read as groups, their
    /// checkbox by its title, and the invite form's field by what it asks for.
    @Test func detailsAndInviteFormPassTheAudit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        open.window.window?.layoutIfNeeded()
        let details = VoiceOverSweep.findings(of: open.window.window)

        // Act
        _ = await RoomFormsCompositionTests.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        _ = await open.scene.rest()
        let sheet = open.window.form?.window
        let invite = VoiceOverSweep.findings(of: sheet)
        let fields = VoiceOverSweep.report(of: sheet).elements.filter { $0.role == .textField }.map(\.label)
        await open.close()

        // Assert
        #expect(details.isEmpty, "\(details.joined(separator: "\n"))")
        #expect(sheet != nil)
        #expect(invite.isEmpty, "\(invite.joined(separator: "\n"))")
        #expect(fields.count == 1 && fields.allSatisfy { !$0.isEmpty }, "\(fields)")
    }

    /// The conversation details sheet (⌥⌘I over a room) passes the audit, its tabs reading as the tab group "Details
    /// Sections" with About selected.
    @Test func detailsSheetPassesTheAudit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = window.details.sheetWindow
        sheet?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: sheet)
        let tabs = Self.selection(in: L10n.a11yDetailsTabs(), of: sheet)
        await open.close()

        // Assert
        #expect(sheet != nil)
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        #expect(tabs.first?.selected == true && tabs.dropFirst().allSatisfy { !$0.selected }, "\(tabs)")
    }

    /// File › New Room's sheet and File › Join Room's directory pass the audit.
    @Test(arguments: [MenuCommand.newRoom, .joinRoom])
    func roomFormsPassTheAudit(_ command: MenuCommand) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)

        // Act
        _ = await RoomFormsCompositionTests.form(in: open, pressing: { $0.perform(command) })
        _ = await open.scene.rest()
        let sheet = open.window.form?.window
        sheet?.layoutIfNeeded()
        let findings = VoiceOverSweep.findings(of: sheet)
        await open.close()

        // Assert
        #expect(sheet != nil)
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
    }

    /// A person's profile passes the audit both ways it opens: the card a click on them opens, in its popover, and the
    /// person page in the profile panel beside the conversation.
    @Test func profileCardAndPanelPassTheAudit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 240, y: 320))
        await open.scene.settle { window.details.card != nil }
        let cardView = window.details.card?.view
        cardView?.layoutSubtreeIfNeeded()
        let card = AccessibilityAudit.audit(cardView).findings.map { "\($0)" }
        window.closeProfileCard()
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        window.window?.layoutIfNeeded()
        let panel = VoiceOverSweep.findings(of: window.window)
        await open.close()

        // Assert
        #expect(cardView != nil)
        #expect(card.isEmpty, "\(card.joined(separator: "\n"))")
        #expect(panel.isEmpty, "\(panel.joined(separator: "\n"))")
    }

    /// The sign-in pages over an empty Mac pass the audit: the server page (its app icon hidden) and the methods page
    /// (the server's tile read as an image named after the server).
    @Test func signInPagesPassTheAudit() async throws {
        // Arrange
        let scene = try AppScene()
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let server = VoiceOverSweep.findings(of: composition.window?.window)

        // Act
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = VoiceOverSweep.findings(of: composition.window?.window)
        let images = VoiceOverSweep.labels(of: .image, in: composition.window?.window)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(server.isEmpty, "\(server.joined(separator: "\n"))")
        #expect(methods.isEmpty, "\(methods.joined(separator: "\n"))")
        #expect(images == ["offline.invalid"], "\(images)")
    }

    /// Every settings pane's window passes the audit (the pane list and the AppKit parts; SwiftUI's forms are the XCUI
    /// suite's), and the account's row reads the account once.
    @Test func settingsWindowPassesTheAuditOnEveryPane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let panes: [SettingsPane] = [
            .account(open.account.key, tab: .accountInformation), .account(open.account.key, tab: .devices), .notifications, .appearance,
            .messagesAndMedia, .calls, .privacyAndSecurity, .storage, .advanced,
        ]
        var findings: [String] = []
        var rows: [String] = []

        // Act
        for pane in panes {
            open.window.openSettings(pane)
            _ = await open.scene.rest()
            open.window.settings?.window?.layoutIfNeeded()
            findings += VoiceOverSweep.findings(of: open.window.settings?.window).map { "\(pane): \($0)" }
            rows = VoiceOverSweep.report(of: open.window.settings?.window).elements.filter { $0.role == .row }.map(\.label)
        }
        await open.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        let account = try #require(rows.first)
        #expect(account.components(separatedBy: AppScene.me.rawValue).count == 2, "the account row reads \(account)")
    }

    /// The value of every static text element of `window`, in tree order.
    static func staticValues(in window: NSWindow?) -> [String] {
        VoiceOverSweep.elements(of: window).filter { $0.accessibilityRole() == .staticText }.map { node in
            AccessibilityAudit.normalised((node.accessibilityValue() as? String) ?? node.accessibilityLabel() ?? "")
        }
    }
}
