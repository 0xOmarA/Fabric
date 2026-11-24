import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The revision 3 shell (DESIGN.md 3.3, C30, C31, C35) rendered over the design corpus through `DesignScene`: the
/// window with nothing selected, with design-review shown at set B's window sizes, with the right card open, with the
/// list pane collapsed and in Increase Contrast, each in light and dark, with the shell's audits and critic packet (right
/// to left is `ShellRightToLeftRenders`', in a process of its own).
/// Each render draws the field, the rail, the list pane and the conversation card; a shown conversation draws its
/// header.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRenders {
    /// The corpus parts the shell's renders seed: design-review with its files, a direct conversation, the spaces of
    /// row 8 for the rail's space tiles, and the announcements room.
    nonisolated static let parts: [CorpusPart] = [.designReview(.files), .row(.aliceDirect), .row(.spaces), .row(.announcements)]

    /// A freshly synced account with no rooms has both first-conversation actions in each empty region (C-15).
    @Test func theNewAccountRendersBothFirstConversationStates() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")
        let actions = [L10n.menuNewMessage(), L10n.menuBrowsePublicRooms()]

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let window = try #require(scene.composition.window)
            try await scene.settle("the first-conversation list and card") {
                session.list.emptyAccountView != nil && window.pane.tabContent?.view is TextStateView
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await Self.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-new-account", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        for output in run.value {
            let views = output.sidecar.views
            let tree = SidecarTree(output.sidecar)
            #expect(RenderedTranscript.listRows(in: output.sidecar).isEmpty)
            for (identifier, heading) in [(ShellIdentifier.listPane, "No Conversations"), (ShellIdentifier.conversationCard, "No Conversation Selected")] {
                let region = try #require(views.first { $0.identifier == identifier.rawValue && $0.visibility == .shown })
                let shown = tree.descendants(of: region).filter { $0.visibility == .shown && $0.frame.width > 0 && $0.frame.height > 0 }
                #expect(shown.contains { $0.textRuns.map(\.text).joined() == heading }, "\(output.sidecar.render)")
                for action in actions {
                    #expect(shown.contains { view in
                        view.control == .enabled && (view.accessibility?.label == action || view.textRuns.map(\.text).joined() == action)
                    }, "\(output.sidecar.render): \(heading), \(action)")
                }
            }
        }
    }

    /// Nothing selected at 1440 x 900 and 760 x 480, light and dark: the card holds "No Conversation Selected" and no
    /// header; the rail and the list pane show. With no saved selection the launch opens no conversation (the lead's
    /// decision of 2026-11-23).
    @Test func shellRendersWithNothingSelected() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, _ in
            var outputs: [RenderOutput] = []
            for size in [DesignSize.standard, .small] {
                for appearance in RenderSet.a.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-no-selection", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "s3-shell-no-selection", context: .other, into: folder)
            return outputs
        }

        // Assert
        #expect(run.value.count == 4)
        for output in run.value {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(Self.regions(of: output.sidecar).isSuperset(of: [.field, .rail, .listPane, .card]), "\(output.sidecar.render)")
            #expect(!Self.regions(of: output.sidecar).contains(.conversationHeader) || Self.headerHidden(in: output.sidecar), "\(output.sidecar.render)")
        }
    }

    /// design-review shown at every set B window size, light and dark, then with the right card opened on the room's
    /// threads at 1440 x 900 and at 1099 x 800 (opened at that size, so it collapses the list pane), with the list pane
    /// collapsed, and in Increase Contrast; every render draws the shell's regions and the conversation header, and the
    /// critic packet lists them. Set C's renders inject Increase Contrast into Fabric's drawing (5.3): their sidecars
    /// record it, and the conversation card carries its 1 pt `cardEdge` in light and dark (2.9.6,
    /// `cardsCarryTheirSeparation`), which a render that only names the high-contrast appearance never draws offscreen.
    /// In every render the header and the rail draw at the render's contrast (`expectShellFollowsTheContrast`).
    @Test func shellRendersTheConversationAcrossTheMatrix() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell")
        let references = ReferenceLibrary.open(ReferenceLibrary.defaultRoot(repository: DesignRepository.root, environment: ProcessInfo.processInfo.environment))

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
            var outputs: [RenderOutput] = []
            for size in DesignSize.setB {
                for appearance in RenderSet.b.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-design-review", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key, set: .b), into: folder))
                }
            }
            for appearance in RenderSet.c.appearances {
                try await Self.appear(appearance, contrast: .high, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-design-review", appearance: appearance, contrast: .high)
                outputs.append(try await scene.render(RenderRequest(key: key, set: .c), into: folder))
            }
            let window = try #require(scene.composition.window)
            for size in [DesignSize.standard, DesignSize(width: 1099, height: 800)] {
                await scene.operate("scene.openRightCard") {
                    window.split.showRightCard(false)
                    if let frame = window.window?.frame {
                        window.window?.setFrame(NSRect(origin: frame.origin, size: NSSize(width: size.width, height: size.height)), display: false)
                    }
                    window.window?.layoutIfNeeded()
                    window.perform(.threads)
                }
                for appearance in RenderSet.a.appearances {
                    try await Self.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s3", state: "shell-right-card", appearance: appearance, size: size)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            await scene.operate("scene.closeRightCard") {
                window.split.showRightCard(false)
                window.split.toggleListPane()
            }
            for appearance in RenderSet.a.appearances {
                try await Self.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-list-collapsed", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let findings = try DesignAudits.write(outputs, surface: "s3-shell", context: .other, into: folder)
            let packet = try CriticPacketBuilder.build(
                CriticPacketRequest(
                    surface: "s3", subjects: ["s3", "s7"], specSections: ["DESIGN.md 3.3", "DESIGN.md C30", "DESIGN.md C31", "DESIGN.md C35"], run: folder,
                    references: references, repository: DesignRepository.root, findings: findings))
            return ShellRun(outputs: outputs, packet: packet)
        }

        // Assert
        let outputs = run.value.outputs
        #expect(outputs.count == DesignSize.setB.count * 2 + 2 + 4 + 2)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(Self.regions(of: output.sidecar).isSuperset(of: [.field, .rail, .listPane, .card, .conversationHeader]), "\(output.sidecar.render)")
        }
        #expect(Set(run.value.packet.renders.map(\.png.lastPathComponent)).isSuperset(of: outputs.map(\.png.lastPathComponent)))
        let increased = outputs.filter { $0.sidecar.render.contrast == .high }
        #expect(increased.map(\.sidecar.render.appearance).sorted { $0.rawValue < $1.rawValue } == [.dark, .light])
        for output in increased {
            #expect(output.sidecar.displayOptions.increaseContrast == .on, "\(output.sidecar.render)")
            #expect(CardSeparationAudit.findings(in: output.sidecar, roles: CardRoles.values).isEmpty, "\(output.sidecar.render)")
            let edge = Self.cardEdge(output.sidecar.render.appearance)
            #expect(Self.cardEdges(in: output.sidecar).contains { $0.deltaE(to: edge) <= 1 && abs($0.alpha - edge.alpha) <= 0.02 }, "\(output.sidecar.render)")
        }
        for output in outputs {
            Self.expectShellFollowsTheContrast(of: output.sidecar)
        }
    }

    /// The window's header and rail draw at the contrast of the display options the scene injects into the app's
    /// parts (5.3), through the production window's composition: the conversation header's underline in
    /// `tabUnderline` and its hairline in `hairline` (3.7.4); the account and space tiles' faces in `accountTile` with
    /// their initials in `accountTileText`, the own avatar's presence dot in `presenceOnTheme`, and the selected tab
    /// tile's 1 pt inner edge in `railGlyph` under Increase Contrast only (C31), each at the render's contrast. A part
    /// that read the Mac's own settings instead draws its standard values in the Increase Contrast renders.
    static func expectShellFollowsTheContrast(of sidecar: RenderSidecar) {
        let render = sidecar.render
        let tree = SidecarTree(sidecar)
        let headers = sidecar.views.filter { $0.identifier == ShellIdentifier.conversationHeader.rawValue && $0.visibility == .shown }
        let headerParts = headers.flatMap(tree.descendants(of:)).filter { $0.visibility == .shown }
        let underline = headerParts.filter { $0.className.hasSuffix(".HeaderUnderline") }.flatMap(\.colours).filter { $0.slot == .background }.map(\.colour)
        let hairline = headerParts.filter { $0.identifier == ShellIdentifier.headerHairline.rawValue }.flatMap(\.colours).filter { $0.slot == .background }
            .map(\.colour)
        #expect(!underline.isEmpty && underline.allSatisfy { Self.matches($0, Self.value(of: .theme(.tabUnderline), in: render)) }, "\(render) \(underline)")
        #expect(!hairline.isEmpty && hairline.allSatisfy { Self.matches($0, Self.value(of: .fixed(.hairline), in: render)) }, "\(render) \(hairline)")
        let tiles = sidecar.views.filter {
            [ShellIdentifier.railTile.rawValue, ShellIdentifier.railSpace.rawValue].contains($0.identifier) && $0.visibility == .shown
        }
        let tileIDs = Set(tiles.map(\.id))
        let tileParts = sidecar.views.filter { view in view.parent.map { tileIDs.contains($0) } == true && view.visibility == .shown }
        let faces = tiles.flatMap(\.colours).filter { $0.slot == .background && $0.source == .colour }.map(\.colour)
        // A tile's initials are AppKit labels or a `CentredLineLabel`, which puts their capitals on the tile's middle.
        let initials = tileParts.filter { $0.className == "NSTextField" || $0.className.hasSuffix(".CentredLineLabel") }.flatMap(\.textRuns)
            .compactMap(\.ink.declared)
        let presence = tileParts.filter { $0.className.hasSuffix(".AvatarView") }.flatMap(\.colours).filter { $0.slot == .fill }.map(\.colour)
        #expect(faces.count > 1 && faces.allSatisfy { Self.matches($0, Self.value(of: .theme(.accountTile), in: render)) }, "\(render) \(faces)")
        #expect(initials.count > 1 && initials.allSatisfy { Self.matches($0, Self.value(of: .theme(.accountTileText), in: render)) }, "\(render) \(initials)")
        #expect(!presence.isEmpty && presence.allSatisfy { Self.matches($0, Self.value(of: .theme(.presenceOnTheme), in: render)) }, "\(render) \(presence)")
        let tabEdges = sidecar.views.filter { $0.identifier == ShellIdentifier.railTab.rawValue && $0.visibility == .shown }.flatMap(\.colours)
            .filter { $0.slot == .border }.map(\.colour)
        if render.contrast == .high {
            #expect(tabEdges.count == 1 && tabEdges.allSatisfy { Self.matches($0, Self.value(of: .theme(.railGlyph), in: render)) }, "\(render) \(tabEdges)")
        } else {
            #expect(tabEdges.isEmpty, "\(render) \(tabEdges)")
        }
    }

    /// `role`'s value in `render`'s appearance at its contrast, as a sidecar records it.
    static func value(of role: PaintRole, in render: RenderKey) -> SRGBColour {
        let appearance: FabricUI.DesignAppearance =
            switch (render.appearance, render.contrast) {
            case (.light, .standard): .light
            case (.dark, .standard): .dark
            case (.light, .high): .highContrastLight
            case (.dark, .high): .highContrastDark
            }
        let value = FabricColor.resolved(role, in: appearance)
        return SRGBColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue), alpha: Double(value.alpha))
    }

    /// Whether a recorded colour is `expected`: within 1 ΔE00 and two hundredths of alpha.
    static func matches(_ colour: SRGBColour, _ expected: SRGBColour) -> Bool {
        colour.deltaE(to: expected) <= 1 && abs(colour.alpha - expected.alpha) <= 0.02
    }

    /// The border colours the conversation card's edge overlay draws in a render.
    static func cardEdges(in sidecar: RenderSidecar) -> [SRGBColour] {
        let tree = SidecarTree(sidecar)
        let cards = sidecar.views.filter { $0.identifier == ShellIdentifier.conversationCard.rawValue && $0.visibility == .shown }
        return cards.flatMap { card in
            tree.descendants(of: card).filter { CardSeparationAudit.overlayClasses.contains($0.className) }.flatMap(\.colours).filter { $0.slot == .border }
                .map(\.colour)
        }
    }

    /// `cardEdge`'s increased-contrast value in `appearance`, as the sidecar records it.
    static func cardEdge(_ appearance: FabricTestHarness.DesignAppearance) -> SRGBColour {
        let value = FabricColor.resolved(.cardEdge, in: appearance == .dark ? .highContrastDark : .highContrastLight)
        return SRGBColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue), alpha: Double(value.alpha))
    }

    /// Gives the window `appearance` at `contrast` inside a scene operation before a render, so what follows the
    /// window's appearance (the transcript's restyle and its rows' preparation) is done when the render waits for the
    /// window to be renderable; the renderer then sets the same appearance and nothing changes.
    static func appear(_ appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard, in scene: DesignScene) async throws {
        let window = try #require(scene.window)
        let name = RenderAppearance.name(for: appearance, contrast: contrast)
        await scene.operate("scene.appearance") {
            window.appearance = NSAppearance(named: name)
        }
    }

    /// The design regions a render's views name.
    static func regions(of sidecar: RenderSidecar) -> Set<DesignRegion> {
        Set(sidecar.views.compactMap(\.region))
    }

    /// Whether the header's views are hidden in a render.
    static func headerHidden(in sidecar: RenderSidecar) -> Bool {
        sidecar.views.filter { $0.region == .conversationHeader }.allSatisfy { $0.visibility != .shown }
    }
}

/// What the conversation's run produced.
struct ShellRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The shell's critic packet.
    let packet: CriticPacket
}
