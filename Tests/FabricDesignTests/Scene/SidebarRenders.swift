import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The list pane's Home list (DESIGN.md 3.4, 3.5, C32 to C34) rendered over the design corpus through `DesignScene`,
/// in light and dark: the sections with design-review selected, the Unread filter on, Rooms collapsed with Low
/// Priority open, the small window with the "Unread mentions" capsule, a space's scope chosen as the
/// rail chooses it (its tile ringed and scrolled into view), and the DMs view. Alice is online and Bob offline, as a
/// server with presence on reports them, so their rows show Slack's dot and ring. Each render shows the list header and
/// the conversations.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarRenders {
    /// The corpus parts the list's renders seed: rooms with unread messages and mentions, direct conversations (one
    /// with a refused send), the spaces' rooms, invitations, favourites, a user tag and Low Priority.
    nonisolated static let parts: [CorpusPart] = [
        .designReview(.conversation), .row(.aliceDirect), .row(.bobDirect), .row(.glassExperiments), .row(.community), .row(.spaces), .row(.invites),
        .row(.tags), .row(.announcements),
    ]

    /// The Home list in light and dark: as seeded with design-review shown, with the Unread filter on, with Rooms
    /// collapsed and Low Priority expanded, at 760 x 480 where Trail Planning's mention is below the visible rows (the
    /// capsule shows), in the Fabric Design space's scope (its name in the header), and in the DMs
    /// view ("Direct messages", no sections); every render's list pane shows its conversation rows, and the sections
    /// follow 3.4.3's order. Appearance changes colours, never content: the list holds the same sections after a state's
    /// light render as after its dark one, those scrolled out of view included. Read from the sidecars: each state's
    /// light and dark renders draw the same section headers in the list's visible rows, in one treatment
    /// (`SidebarLook.sectionHeaderProblems`: the icon or the caret shown, the same icon, caret, font and start), and no render holds glass
    /// outside a host (`GlassAudit`: the capsule sits in the pane's `list-capsule-host`).
    /// The rail's active tile in the assembled window, light and dark (C31, 3.5.1; the owner's report of 2026-11-16):
    /// Home, DMs, Mentions and the Fabric Design space chosen in turn from the View menu, Home last after the space and
    /// DMs. In each render the tile whose content shows draws the chosen look: the tab's `railTileSelected` square behind
    /// its filled glyph, or the space's plate, with Home's square kept under it, as Slack keeps Home lit in every
    /// workspace; no space plate in DMs or Mentions.
    @Test func railLightsOnlyTheShownTileInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let window = try #require(scene.composition.window)
            let rail = window.shell.rail
            let space = try #require(corpus.manifest.rooms[.fabricDesign])
            let states: [(String, MenuCommand?, @MainActor () -> Void)] = [
                ("rail-home", .home, {}),
                ("rail-dms", .directMessages, {}),
                ("rail-mentions", .mentions, {}),
                ("rail-space", nil, { session.chooseScope(.space(space)) }),
                ("rail-dms-after-space", .directMessages, {}),
                ("rail-home-after-space", .home, {}),
            ]
            var outputs: [RenderOutput] = []
            var lit: [String: [String]] = [:]
            for (state, command, change) in states {
                await scene.operate("scene.\(state)") {
                    if let command {
                        window.perform(command)
                    }
                    change()
                }
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s4", state: state, appearance: appearance, size: .standard)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                    let tabs = zip(["home", "dms", "mentions"], rail.tabTiles).filter { $0.1.drawsChosen }.map(\.0)
                    let spaces = session.rail.tiles.filter(\.drawsChosen).map { _ in "space" }
                    lit["\(state) \(appearance)"] = tabs + spaces
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s4-rail-active", context: .other, into: folder)
            return (outputs, lit)
        }

        // Assert
        #expect(run.value.0.count == 12)
        for output in run.value.0 {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        let expected = [
            "rail-home": ["home"], "rail-dms": ["dms"], "rail-mentions": ["mentions"], "rail-space": ["home", "space"], "rail-dms-after-space": ["dms"],
            "rail-home-after-space": ["home"],
        ]
        for (key, tiles) in run.value.1 {
            let state = String(key.split(separator: " ")[0])
            #expect(tiles == expected[state], "\(key): lit \(tiles)")
        }
    }

    /// Trail Planning's mention is below the small window's rows; at the standard size it is in view, and only
    /// unread conversations without a mention may lie below, which the capsule names as such (C-421).
    @Test func homeListRendersItsSectionsInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            try await scene.report(presence: [(try UserId(CorpusPerson.alice.userID), "online"), (try UserId(CorpusPerson.bob.userID), "offline")], in: session)
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            let list = session.list
            var outputs: [RenderOutput] = []
            var sections: [[SidebarSectionID]] = []
            let space = try #require(manifest.rooms[.fabricDesign])
            let rail = try #require(scene.composition.window).shell.rail
            let states: [(String, DesignSize, @MainActor () -> Void)] = [
                ("home", .standard, {}),
                ("home-unread", .standard, { list.setFilter(SidebarFilter(unread: true)) }),
                (
                    "home-collapsed", .standard,
                    {
                        list.setFilter(SidebarFilter())
                        list.toggle(.rooms)
                        list.toggle(.lowPriority)
                    }
                ),
                (
                    "home-small", .small,
                    {
                        list.toggle(.rooms)
                        list.toggle(.lowPriority)
                    }
                ),
                ("space", .standard, { session.chooseFilter(.space(space)) }),
                (
                    "dms", .standard,
                    {
                        rail.choose(.directMessages)
                        rail.onTab(.directMessages)
                    }
                ),
            ]
            var capsule: [String: String] = [:]
            var headers: [String] = []
            var ringed: [String: Bool] = [:]
            var listed: [String: [[SidebarSectionID]]] = [:]
            for (state, size, change) in states {
                await scene.operate("scene.\(state)", change)
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s4", state: state, appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                    listed[state, default: []].append(list.rows.compactMap { row in if case .header(let header) = row { header.section } else { nil } })
                }
                sections.append(list.rows.compactMap { row in if case .header(let header) = row { header.section } else { nil } })
                capsule[state] = list.mentionsCapsule.isHidden ? nil : list.mentionsCapsule.shownCaption
                headers.append(list.header.content.title)
                ringed[state] = session.rail.tiles.contains { $0.plateBounds != nil && Self.visible($0, in: session.rail) }
            }
            _ = try DesignAudits.write(outputs, surface: "s4-home", context: .other, into: folder)
            return SidebarRun(outputs: outputs, sections: sections, listed: listed, headers: headers, capsule: capsule, ringed: ringed)
        }

        // Assert
        #expect(run.value.outputs.count == 12)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(!RenderedTranscript.listRows(in: output.sidecar).isEmpty, "\(output.sidecar.render)")
        }
        #expect(run.value.headers.suffix(2) == ["Fabric Design", "Direct messages"])
        #expect(run.value.headers.first == "example.org")
        #expect(run.value.ringed["space"] == true && run.value.ringed["home"] == false)
        #expect(run.value.sections.last == [])
        #expect(run.value.capsule["home-small"] == "Unread mentions")
        #expect(run.value.capsule["home"] == nil || run.value.capsule["home"] == "Unread messages")
        for output in run.value.outputs {
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty, "\(output.sidecar.render): \(GlassAudit.findings(in: output.sidecar))")
        }
        for state in ["home", "home-unread", "home-collapsed", "home-small", "space"] {
            let pair = run.value.outputs.filter { $0.sidecar.render.state == state }.map(\.sidecar)
            let light = try #require(pair.first { $0.render.appearance == .light }), dark = try #require(pair.first { $0.render.appearance == .dark })
            let problems = SidebarLook.sectionHeaderProblems(light: light, dark: dark)
            #expect(problems.isEmpty, "\(state): \(problems)")
            let listed = try #require(run.value.listed[state])
            #expect(listed.count == 2 && Set(listed).count == 1, "\(state): the list's sections by appearance \(listed)")
        }
        let home = try #require(run.value.sections.first)
        #expect(home == home.sorted())
        #expect(home.first == .invitations)
        #expect(home.contains(.favourites) && home.contains(.rooms) && home.contains(.directMessages) && home.contains(.lowPriority))
    }

    /// The Home list with the group direct conversation (Ava's with Ben and Maya, a favourite) shown, so its row is the
    /// selected pill, in light and dark at window scale: its group glyph's 10 pt chip (on the 16 pt slot) takes the pill's
    /// own colour in both modes (C34), a notch in the avatar under the selected text's digits, never the white or
    /// near-black chip of the plain row, which would show as a square on the pill. The row is found by the start of what VoiceOver reads for it (its
    /// press target's label), its name; its preview ("You joined": the group has no message yet) follows.
    @Test func selectedGroupConversationRendersInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[.favourite(3)]), in: session)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s4", state: "home-group-selected", appearance: appearance, size: .standard)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 2)
        for output in run.value {
            let sidecar = output.sidecar
            let row = sidecar.views.first {
                $0.className == RenderedTranscript.listRowClass && RenderedTranscript.spoken($0, in: sidecar).hasPrefix(DesignCorpus.groupName)
            }
            let glyph = sidecar.views.first { $0.className == "FabricUI.GroupGlyphView" && $0.parent == row?.id }
            let body = sidecar.views.first { $0.className == "FabricComponents.GroupCountGlyph" && $0.parent == glyph?.id }
            let chipView = sidecar.views.first { view in
                view.parent == body?.id && view.frame.width == 10 && view.frame.height == 10
            }
            let chip = chipView?.colours.first { $0.slot == .background }?.colour.hex
            let appearance = sidecar.render.appearance
            let expected = FabricColor.resolved(ThemeColourRole.listSelected, in: appearance == .dark ? .dark : .light)
            #expect(row?.row == .selected, "\(appearance): \(String(describing: row))")
            let digits = String(expected.hex, radix: 16, uppercase: true)
            let wanted = "#" + String(repeating: "0", count: max(0, 6 - digits.count)) + digits
            #expect(chip == wanted, "\(appearance): the chip is \(chip ?? "missing")")
        }
    }

    /// Rooms whose names are longer than the list pane is wide, made in the running scene as people make them and
    /// favourited at the top of Favourites so they show at every window size; the second one has a message Noor has not
    /// read, so its row is bold.
    static let longNames = [
        "design-review-and-planning-for-the-q3-roadmap", "Customer escalations, incident reviews and follow-ups for the EMEA region",
    ]

    /// The list pane with long names, at its default width and dragged to its narrowest (`listMinimum`, Slack's sidebar
    /// minimum), in the standard and the smallest window, light and dark (the owner reported the narrow sidebar): every
    /// render shows both long-named rooms in the list's visible rows, the narrowest renders draw the list pane at
    /// `listMinimum`, and no long-named row reaches past the pane's trailing edge.
    @Test func longNamesRenderAtTheDefaultAndTheNarrowestListWidth() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
            var made: [RoomId] = []
            for (index, name) in Self.longNames.enumerated() {
                let room = try await corpus.createRoom(by: .sam, ["name": .string(name), "invite": noor])
                try await corpus.noorAccepts(room, named: false)
                try await corpus.noorDeviceTags(room, with: "m.favourite", order: "0.00\(index + 1)")
                made.append(room)
            }
            _ = try await corpus.rawSend(
                as: try corpus.account(.sam), in: made[1], type: "m.room.message", content: ["msgtype": "m.text", "body": "Escalation 4127 is back."])
            let list = session.list
            try await scene.settle("the long-named rooms in the list") {
                made.allSatisfy { room in list.rows.contains { if case .room(let item, _) = $0 { item.id == room } else { false } } }
            }
            var outputs: [RenderOutput] = []
            var widths: [String: CGFloat] = [:]
            let states: [(String, DesignSize, Bool)] = [
                ("long-names", .standard, false), ("narrowest-long-names", .standard, true), ("narrowest-long-names", .small, true),
            ]
            for (state, size, narrowest) in states {
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    if narrowest {
                        await scene.operate("scene.narrowestList") {
                            window.split.splitView.setPosition(MainSplitViewController.listMinimum, ofDividerAt: 0)
                            window.split.splitView.layoutSubtreeIfNeeded()
                        }
                    }
                    let key = try RenderKey(surface: "s4", state: state, appearance: appearance, size: size)
                    let output = try await scene.render(RenderRequest(key: key), into: folder)
                    outputs.append(output)
                    widths["\(state).\(size.token).\(appearance.rawValue)"] = window.split.listItem.viewController.view.frame.width
                }
            }
            return (outputs, widths)
        }

        // Assert
        let (outputs, widths) = run.value
        #expect(outputs.count == 6)
        for output in outputs {
            let sidecar = output.sidecar
            let render = sidecar.render
            let shown = RenderedTranscript.listRows(in: sidecar)
            for name in Self.longNames {
                #expect(shown.contains { $0.hasPrefix(name) }, "\(render): the list's visible rows \(shown)")
            }
            let pane = try #require(sidecar.views.first { $0.region == .listPane && $0.visibility == .shown }, "\(render): no list pane")
            if render.state.hasPrefix("narrowest") {
                #expect(widths["\(render.state).\(render.size.token).\(render.appearance.rawValue)"] == MainSplitViewController.listMinimum)
                #expect(pane.frame.width == Double(MainSplitViewController.listMinimum), "\(render): the list pane is \(pane.frame.width) pt wide")
            }
            let rows = sidecar.views.filter {
                $0.className == RenderedTranscript.listRowClass && $0.visibility == .shown
                    && Self.longNames.contains(where: RenderedTranscript.spoken($0, in: sidecar).hasPrefix)
            }
            for row in rows {
                #expect(row.frame.maxX <= pane.frame.maxX + 0.5, "\(render): a long-named row ends at \(row.frame.maxX), the pane at \(pane.frame.maxX)")
            }
        }
    }

    /// The sidebar's filters and scopes side by side, in light and dark, at the default and the narrowest list width
    /// (C-149, DESIGN.md 3.5.7): Home with no filter; the user tag Projects chosen, its two rooms only; the same tag
    /// chosen inside Fabric Design, which holds neither, so the list explains the empty result and offers Clear filters;
    /// the DMs view with Unread off and on. The native Filter menu cannot be drawn, so its model is read instead: the
    /// account's tags listed and the chosen one checked, in Home and in the space.
    @Test func filtersAndScopesRenderSideBySide() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sidebar")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let window = try #require(scene.composition.window)
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: session)
            let list = session.list
            let space = try #require(corpus.manifest.rooms[.fabricDesign])
            let rail = window.shell.rail
            let projects = SidebarFilter(tag: "Projects")
            let states: [(String, @MainActor () -> Void)] = [
                ("filter-off", { list.setFilter(SidebarFilter()) }),
                ("tag-projects", { rail.choose(.home); rail.onTab(.home); list.setFilter(projects) }),
                ("space-tag-empty", { session.chooseFilter(.space(space)); list.setFilter(projects) }),
                ("dms-unread-off", { list.setFilter(SidebarFilter()); rail.choose(.directMessages); rail.onTab(.directMessages) }),
                ("dms-unread-on", { list.setFilter(SidebarFilter(unread: true)) }),
            ]
            var outputs: [RenderOutput] = []
            var shown: [String: [RoomId]] = [:]
            var menus: [String: [String]] = [:]
            var emptyStates: [String: Bool] = [:]
            var normal: CGFloat = 0
            for narrowest in [false, true] {
                if narrowest {
                    normal = window.split.listItem.viewController.view.frame.width
                    await scene.operate("scene.narrowestList") {
                        window.split.splitView.setPosition(MainSplitViewController.listMinimum, ofDividerAt: 0)
                        window.split.splitView.layoutSubtreeIfNeeded()
                    }
                }
                for (state, change) in states where !narrowest || state != "filter-off" {
                    await scene.operate("scene.\(state)", change)
                    let name = narrowest ? "narrowest-\(state)" : state
                    for appearance in RenderSet.a.appearances {
                        try await ShellRenders.appear(appearance, in: scene)
                        let key = try RenderKey(surface: "s4", state: name, appearance: appearance, size: .standard)
                        outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                    }
                    shown[name] = list.shownRooms
                    emptyStates[name] = list.view.subviews.contains { $0 is SidebarEmptyFilterView }
                    if state.hasPrefix("tag") || state.hasPrefix("space") {
                        let tags = list.filterMenu().items.compactMap(\.submenu).first
                        menus[name] = tags?.items.map { "\($0.title)\($0.state == .on ? " (checked)" : "")" } ?? []
                    }
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s4-filters", context: .other, into: folder)
            return (outputs, shown, menus, emptyStates, normal)
        }

        // Assert
        let (outputs, shown, menus, emptyStates, normal) = run.value
        #expect(outputs.count == 18)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty, "\(output.sidecar.render): \(GlassAudit.findings(in: output.sidecar))")
        }
        #expect(normal > MainSplitViewController.listMinimum)
        for state in ["tag-projects", "narrowest-tag-projects"] {
            let rows = outputs.filter { $0.sidecar.render.state == state }.map { RenderedTranscript.listRows(in: $0.sidecar) }
            #expect(rows.allSatisfy { listed in DesignCorpus.projectNames.allSatisfy { name in listed.contains { $0.hasPrefix(name) } } }, "\(state): \(rows)")
            #expect((shown[state]?.count ?? 0) <= DesignCorpus.projectNames.count + 1, "\(state): \(String(describing: shown[state]))")
        }
        for state in ["space-tag-empty", "narrowest-space-tag-empty"] {
            #expect(emptyStates[state] == true, "\(state): \(String(describing: shown[state]))")
            #expect(menus[state]?.contains("Projects (checked)") == true, "\(state): \(String(describing: menus[state]))")
        }
        #expect(menus["tag-projects"]?.contains("Projects (checked)") == true)
        #expect((shown["dms-unread-on"]?.count ?? 0) < (shown["dms-unread-off"]?.count ?? 0))
        #expect((shown["filter-off"]?.count ?? 0) > (shown["tag-projects"]?.count ?? 0))
    }

    /// Whether `tile` lies whole inside the rail's space region as scrolled.
    static func visible(_ tile: NSView, in rail: SpacesRailViewController) -> Bool {
        let region = rail.scrollingView
        let frame = region.contentView.convert(tile.frame, from: region.documentView)
        return region.contentView.bounds.contains(frame)
    }
}

extension DesignScene {
    /// Gives `people` their presence as a server with presence on reports it: the server answers each one's presence
    /// read with their state ("online", "unavailable", "offline") and the account reads it through its lease, as the
    /// Details header reads someone it shows; the scene settles once the account holds each state.
    ///
    /// Each read runs as a tracked task of the scene's clock, busy from the moment it is made: a plain task started from
    /// the test is untracked, so on a loaded machine the scene could come to rest before the task sent its request and
    /// fail the wait with the read never asked, as `operate(_:_:)` explains for the window's own actions.
    func report(presence people: [(UserId, String)], in session: AccountSession) async throws {
        let reads = session.surface.presence
        let relay = session.surface.ephemeral
        for (user, state) in people {
            worlds.org.routes.setPresence(user.rawValue, state)
            let read = time.activity.root("scene.presenceRead") { await reads.refresh(user) }
            try await settle("presence of \(user.rawValue)") { relay.snapshot().presence[user]?.state == state }
            _ = await read.value
        }
    }
}

/// What the sidebar's run produced.
struct SidebarRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The sections each state listed, top to bottom.
    let sections: [[SidebarSectionID]]
    /// The sections the list held after each of a state's renders, light then dark, top to bottom: the whole list,
    /// the sections scrolled out of the visible rows included.
    let listed: [String: [[SidebarSectionID]]]
    /// The list header's name after each state.
    let headers: [String]
    /// The capsule's caption after each state's renders, nil while it was hidden.
    let capsule: [String: String]
    /// Whether a ringed space tile showed whole in the rail after each state's renders.
    let ringed: [String: Bool]
}
