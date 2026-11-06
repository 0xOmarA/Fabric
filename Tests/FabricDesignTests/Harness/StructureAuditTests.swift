import AppKit
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The structural audits of DESIGN.md 5.5 over real AppKit view trees: `GlassAudit`, `CustomViewAudit` and
/// `FeatureAudit` each flag the defect their fixture reproduces and nothing next to it that is correct.
@MainActor
@Suite(.scratchDirectory)
struct StructureAuditTests {
    /// Revision 3's glass rules (DESIGN.md 2.9.7, 2.9.13): glass in a card's document view is glass in content; glass
    /// in no region is outside every host; glass inside another glass view's content is glass on glass; a glass shape
    /// holding no enabled control, and a second shape of the bottom accessory outside its container, are each flagged;
    /// a view naming a region retired with the Messages look is flagged. The composer's glass, in the bottom accessory
    /// with Send beside it in one container and a control inside, passes.
    @Test func glassAuditFlagsGlassInContent() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let document = GlassFixtures.region(.cardDocument, frame: NSRect(x: 0, y: 100, width: 700, height: 520))
        document.addSubview(GlassFixtures.capsule(frame: NSRect(x: 40, y: 40, width: 120, height: 36), control: true))
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 0, y: 0, width: 700, height: 60))
        let composer = NSGlassEffectContainerView(frame: accessory.bounds)
        let field = GlassFixtures.capsule(frame: NSRect(x: 50, y: 11, width: 560, height: 36), control: true)
        let holder = NSView(frame: composer.bounds)
        holder.addSubview(field)
        holder.addSubview(GlassFixtures.bezel(frame: NSRect(x: 620, y: 11, width: 36, height: 36)))
        composer.contentView = holder
        accessory.addSubview(composer)
        accessory.addSubview(GlassFixtures.capsule(frame: NSRect(x: 660, y: 11, width: 36, height: 36), control: true))
        let stray = GlassFixtures.capsule(frame: NSRect(x: 800, y: 300, width: 36, height: 36), control: true)
        let pills = GlassFixtures.region(.floatingControls, frame: NSRect(x: 800, y: 400, width: 200, height: 40))
        pills.addSubview(GlassFixtures.capsule(frame: NSRect(x: 0, y: 0, width: 120, height: 28), control: false))
        let header = GlassFixtures.region(.headerCapsules, frame: NSRect(x: 800, y: 500, width: 200, height: 40))
        let capsules = NSGlassEffectContainerView(frame: header.bounds)
        let outer = GlassFixtures.capsule(frame: NSRect(x: 0, y: 0, width: 200, height: 36), control: true)
        outer.contentView?.addSubview(GlassFixtures.capsule(frame: NSRect(x: 40, y: 4, width: 28, height: 28), control: true))
        capsules.contentView = outer
        header.addSubview(capsules)
        let retired = GlassFixtures.region(.composerContainer, frame: NSRect(x: 800, y: 600, width: 100, height: 40))
        for view in [document, accessory, stray, pills, header, retired] {
            content.addSubview(view)
        }
        let key = try RenderKey(surface: "fixture", state: "glass", appearance: .dark)

        // Act
        let findings = GlassAudit.findings(in: Self.sidecar(of: window, key: key))

        // Assert
        #expect(
            findings.map(\.problem) == [
                .glassInContent(className: "NSGlassEffectView", region: .cardDocument), .glassOutsideHost(className: "NSGlassEffectView"),
                .glassWithoutControl(className: "NSGlassEffectView"), .glassOnGlass(className: "NSGlassEffectView"),
                .retiredRegion(className: "NSView", region: .composerContainer),
                .glassNotInOneContainer(className: "NSGlassEffectView", host: .bottomAccessory),
            ], "\(findings)")
    }

    /// A view subclass that neither DESIGN.md 2.1 nor a package's registered list names is flagged; a registered
    /// subclass and AppKit's own views are not.
    @Test func customViewAuditFlagsUnlistedViews() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        content.addSubview(UnlistedFixtureView(frame: NSRect(x: 20, y: 20, width: 100, height: 100)))
        content.addSubview(RegisteredFixtureView(frame: NSRect(x: 140, y: 20, width: 100, height: 100)))
        content.addSubview(FixtureWindows.label("Alice Chen", frame: NSRect(x: 260, y: 20, width: 200, height: 20), colour: .labelColor))
        let catalog = CustomViewCatalog.designSystem.adding([
            ListedView(className: NSStringFromClass(RegisteredFixtureView.self), listedBy: .package("W14.2"), reason: "the audit's own fixture")
        ])
        let key = try RenderKey(surface: "fixture", state: "custom-views", appearance: .dark)

        // Act
        let findings = CustomViewAudit.findings(in: Self.sidecar(of: window, key: key), catalog: catalog)

        // Assert
        #expect(findings.map(\.problem) == [.unlistedView(className: "FabricDesignTests.UnlistedFixtureView")])
    }

    /// A menu with a Send Later item fails the feature audit (DESIGN.md 1.4, rubric G17), and a Reply item beside it
    /// passes; a Send Later button and a recording waveform symbol are flagged too.
    @Test func featureAuditFlagsExcludedItems() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let button = NSButton(title: "Send Later", target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 20, width: 120, height: 32)
        content.addSubview(button)
        let waveform = NSImageView(frame: NSRect(x: 160, y: 20, width: 24, height: 24))
        waveform.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        content.addSubview(waveform)
        let menu = NSMenu(title: "Message")
        menu.addItem(withTitle: "Reply…", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Send Later…", action: nil, keyEquivalent: "")
        let key = try RenderKey(surface: "fixture", state: "features", appearance: .dark)
        let sidecar = Self.sidecar(of: window, key: key, menus: ViewSnapshotter.menus([menu]))

        // Act
        let findings = FeatureAudit.findings(in: sidecar, context: .other, traces: .notChecked)

        // Assert
        #expect(
            findings.map(\.problem) == [
                .excludedFeature(entry: "Send Later", found: "Send Later", place: .text),
                .excludedFeature(entry: "Send Later", found: "Send Later", place: .accessibilityLabel),
                .excludedFeature(entry: "Recording voice messages", found: "waveform", place: .symbol),
                .excludedFeature(entry: "Send Later", found: "Send Later…", place: .menuItem),
            ], "\(findings)")
    }

    /// The microphone belongs to calls: a `mic.fill` symbol passes in a call window and fails anywhere else.
    @Test func featureAuditAllowsTheMicrophoneOnlyInCalls() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let microphone = NSImageView(frame: NSRect(x: 20, y: 20, width: 24, height: 24))
        microphone.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
        content.addSubview(microphone)
        let sidecar = Self.sidecar(of: window, key: try RenderKey(surface: "fixture", state: "microphone", appearance: .dark))

        // Act
        let inCall = FeatureAudit.findings(in: sidecar, context: .calls, traces: .notChecked)
        let elsewhere = FeatureAudit.findings(in: sidecar, context: .other, traces: .notChecked)

        // Assert
        #expect(inCall.isEmpty)
        #expect(elsewhere.count == 1, "\(sidecar.views.flatMap(\.symbols).map(\.name))")
        #expect(elsewhere.allSatisfy { if case .excludedFeature("Recording voice messages", _, .symbol) = $0.problem { true } else { false } })
    }

    /// With a menu trace table, a menu item that maps to no feature row of DESIGN.md 1.5 is flagged and a traced one
    /// is not (W14.3's menu test supplies the menu bar's table).
    @Test func featureAuditFlagsMenuItemsWithoutATraceRow() throws {
        // Arrange
        let window = FixtureWindows.make()
        let menu = NSMenu(title: "Conversation")
        menu.addItem(withTitle: "Pin", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Make Coffee", action: nil, keyEquivalent: "")
        let table = MenuTraceTable(rows: ["Pin": "Favourites and low priority"])
        let sidecar = Self.sidecar(of: window, key: try RenderKey(surface: "fixture", state: "traces", appearance: .dark), menus: ViewSnapshotter.menus([menu]))

        // Act
        let findings = FeatureAudit.findings(in: sidecar, context: .other, traces: .against(table))

        // Assert
        #expect(findings.map(\.problem) == [.menuItemWithoutTrace(menu: "Conversation", title: "Make Coffee")])
    }

    /// Following the next key views from the window's initial first responder reaches the search field and both
    /// buttons and comes back; a button outside the loop is flagged as unreachable, and a loop whose last view leads
    /// nowhere is flagged as open.
    @Test func keyViewLoopAuditFlagsUnreachableControlsAndOpenLoops() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let search = NSSearchField(frame: NSRect(x: 20, y: 600, width: 200, height: 28))
        let first = NSButton(title: "Reply", target: nil, action: nil)
        first.frame = NSRect(x: 20, y: 500, width: 90, height: 32)
        let second = NSButton(title: "Forward", target: nil, action: nil)
        second.frame = NSRect(x: 120, y: 500, width: 90, height: 32)
        let stray = NSButton(title: "Pin", target: nil, action: nil)
        stray.frame = NSRect(x: 220, y: 500, width: 90, height: 32)
        for view in [search, first, second, stray] {
            content.addSubview(view)
        }
        window.initialFirstResponder = search
        ViewTreeIsland.setNextKeyView(of: search, to: first)
        ViewTreeIsland.setNextKeyView(of: first, to: second)
        ViewTreeIsland.setNextKeyView(of: second, to: search)
        let key = try RenderKey(surface: "fixture", state: "key-views", appearance: .dark)
        let closed = Self.sidecar(of: window, key: key)
        ViewTreeIsland.setNextKeyView(of: second, to: content)

        // Act
        let closedFindings = KeyViewLoopAudit.findings(in: closed)
        let openFindings = KeyViewLoopAudit.findings(in: Self.sidecar(of: window, key: key))

        // Assert
        #expect(
            closedFindings.map(\.problem) == [.unreachableByKeyboard(className: "NSButton")],
            "\(closedFindings.compactMap { $0.view.flatMap(closed.view) }.map { view in ([view] + closed.ancestors(of: view)).map { "\($0.className) \($0.identifier ?? "")" } })")
        #expect(openFindings.map(\.problem).contains(.keyViewLoopOpen(lastClassName: "NSView")), "\(openFindings)")
    }

    /// A colour no role of the palette resolves to is flagged with its nearest role; `systemRed` on a plain view is
    /// flagged and the same red on a destructive button is not; in light mode a role whose light value Fabric made
    /// up is flagged once.
    @Test func colourAuditFlagsColoursWithoutARoleAndRedOutsideFailure() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let red = try #require(RenderAuditTests.srgb(.systemRed, in: .aqua))
        let blue = try #require(RenderAuditTests.srgb(.systemBlue, in: .aqua))
        let invented = try #require(SRGBColour(hex: "#7A3FB2"))
        content.addSubview(FixtureWindows.swatch(frame: NSRect(x: 20, y: 20, width: 60, height: 60), colour: .systemRed))
        content.addSubview(FixtureWindows.swatch(frame: NSRect(x: 100, y: 20, width: 60, height: 60), colour: .systemBlue))
        content.addSubview(FixtureWindows.swatch(frame: NSRect(x: 180, y: 20, width: 60, height: 60), colour: NSColor(srgbHex: "#13579B") ?? .black))
        let delete = NSButton(title: "Delete", target: nil, action: nil)
        delete.frame = NSRect(x: 260, y: 20, width: 90, height: 32)
        delete.hasDestructiveAction = true
        delete.bezelColor = .systemRed
        content.addSubview(delete)
        content.addSubview(FixtureWindows.swatch(frame: NSRect(x: 360, y: 20, width: 60, height: 60), colour: NSColor(srgbHex: "#7A3FB2") ?? .black))
        let light = AppearanceVariant(appearance: .light, contrast: .standard)
        let palette = ColourRolePalette(
            roles: [
                ColourRole(name: "systemRed", values: [light: [red]], light: .system, usage: .red),
                ColourRole(name: "systemBlue", values: [light: [blue]], light: .system, usage: .general),
                ColourRole(name: "madeUp", values: [light: [invented]], light: .fabricOwn, usage: .general),
            ], redAllowedRoles: ["failure", "destructive"])
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let sidecar = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "colours", appearance: .light)), into: run).sidecar
        let views = sidecar.views.filter { $0.className == "FabricDesignTests.SwatchView" || $0.className == "NSButton" }

        // Act
        let findings = ColourAudit.findings(in: RenderSidecar(
            render: sidecar.render, set: .a, scale: 2, displayOptions: .standard, transcriptTextSize: 13, media: .ready, views: views, menus: []), palette: palette)

        // Assert
        let problems = findings.map(\.problem)
        #expect(problems.contains(.redOutsideFailure(className: "FabricDesignTests.SwatchView")), "\(findings)")
        #expect(!problems.contains(.redOutsideFailure(className: "NSButton")), "\(findings)")
        #expect(problems.contains { if case .colourWithoutRole(let colour, _, _) = $0 { colour.hex == "#13579B" } else { false } }, "\(findings)")
        #expect(problems.filter { $0 == .lightRoleNotSystem(role: "madeUp") }.count == 1, "\(findings)")
    }

    /// A symbol outside DESIGN.md 2.8's table is flagged; one in the table is not.
    @Test func symbolAuditFlagsSymbolsOutsideTheTable() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        for (index, name) in ["square.and.pencil", "cloud.sun"].enumerated() {
            let symbol = NSImageView(frame: NSRect(x: 20 + CGFloat(index) * 40, y: 20, width: 24, height: 24))
            symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            content.addSubview(symbol)
        }
        let sidecar = Self.sidecar(of: window, key: try RenderKey(surface: "fixture", state: "symbols", appearance: .dark))

        // Act
        let findings = SymbolAudit.findings(in: sidecar)

        // Assert
        #expect(findings.map(\.problem) == [.symbolNotInTable(name: "cloud.sun")], "\(findings)")
    }

    /// `SymbolAudit`'s table is DESIGN.md 2.8's Symbol column, no more and no less: a symbol the design adds and the
    /// audit lacks would flag a package's correct glyph, and one the audit keeps after the design drops it would pass
    /// a glyph nobody chose. Every renamed name stands for a symbol of the table. It reads revision 3's 2.8 (W14.17),
    /// the four custom symbols included.
    @Test func symbolTableMatchesDesignSectionTwoEight() throws {
        // Arrange
        let design = try String(contentsOf: DesignRepository.root.appending(path: "docs/design/DESIGN.md"), encoding: .utf8)

        // Act
        let listed = try Self.sectionTwoEightSymbols(of: design)

        // Assert
        #expect(listed.subtracting(SymbolAudit.documented).sorted() == [], "in DESIGN.md 2.8, missing from SymbolAudit")
        #expect(SymbolAudit.documented.subtracting(listed).sorted() == [], "in SymbolAudit, not in DESIGN.md 2.8")
        #expect(Set(SymbolAudit.sdkNames.keys).subtracting(listed).sorted() == [])
    }

    /// `encryptionNeverUsesThePadlock` (DESIGN.md 2.8, 3.14.1): beside an "Encrypted" label the padlock is flagged and
    /// the shield is not; beside a "Private" join-rule label the shield is flagged and the padlock is not; and a retired
    /// padlock (`lock.fill`) is flagged wherever it stands, here beside nothing.
    @Test func encryptionNeverUsesThePadlock() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let cases: [(symbol: String, label: String)] = [
            ("lock", "Encrypted"), ("checkmark.shield", "Encrypted"), ("checkmark.shield", "Private"), ("lock", "Private"), ("lock.fill", ""),
        ]
        for (index, place) in cases.enumerated() {
            let group = NSView(frame: NSRect(x: 20, y: 20 + CGFloat(index) * 40, width: 300, height: 32))
            let symbol = NSImageView(frame: NSRect(x: 0, y: 4, width: 24, height: 24))
            symbol.image = NSImage(systemSymbolName: place.symbol, accessibilityDescription: nil)
            group.addSubview(symbol)
            if !place.label.isEmpty {
                group.addSubview(NSTextField(labelWithString: place.label))
                group.subviews.last?.frame = NSRect(x: 30, y: 4, width: 200, height: 24)
            }
            content.addSubview(group)
        }
        let sidecar = Self.sidecar(of: window, key: try RenderKey(surface: "fixture", state: "padlocks", appearance: .dark))

        // Act
        let findings = SymbolAudit.padlockFindings(in: sidecar)

        // Assert
        #expect(
            findings.map(\.problem) == [.padlockOnEncryption(name: "lock"), .shieldOnJoinRule(name: "checkmark.shield"), .retiredPadlock(name: "lock.fill")],
            "\(findings)")
    }

    /// The symbol names in the Symbol column of DESIGN.md 2.8's table. A backticked suffix such as `.fill` names that
    /// variant of every symbol before it in the cell; colours, configurations and view names are not symbol names;
    /// `face.smiling.inverse` is named only as the variant the table rejects.
    static func sectionTwoEightSymbols(of design: String) throws -> Set<String> {
        let section = try #require(design.components(separatedBy: "\n### 2.8 Symbols\n").dropFirst().first?.components(separatedBy: "\n### ").first)
        let rejected: Set<String> = ["face.smiling.inverse"]
        var symbols: Set<String> = []
        for line in section.split(separator: "\n") where line.hasPrefix("| ") && !line.hasPrefix("| Job ") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
            guard cells.count > 2 else { continue }
            var inCell: [String] = []
            for match in cells[2].matches(of: /`([^`]*)`/) {
                let token = String(match.output.1)
                if token.wholeMatch(of: /[a-z0-9]+(\.[a-z0-9]+)*/) != nil {
                    inCell.append(token)
                } else if token.wholeMatch(of: /(\.[a-z0-9]+)+/) != nil {
                    inCell += inCell.map { $0 + token }
                }
            }
            symbols.formUnion(inCell)
        }
        return symbols.subtracting(rejected)
    }

    /// The sidecar of `window` without a render, for audits that read only the view tree.
    static func sidecar(of window: NSWindow, key: RenderKey, menus: [SidecarMenu] = []) -> RenderSidecar {
        window.appearance = NSAppearance(named: RenderAppearance.name(for: key.appearance, contrast: key.contrast))
        window.layoutIfNeeded()
        FrameView.of(window)?.displayIfNeeded()
        let snapshot = ViewSnapshotter.snapshot(of: window)
        return RenderSidecar(
            render: key, set: .a, scale: WindowRenderer.scale, displayOptions: .standard, transcriptTextSize: 13, media: .ready,
            views: snapshot.views, menus: menus, initialKeyView: snapshot.initialKeyView)
    }
}
