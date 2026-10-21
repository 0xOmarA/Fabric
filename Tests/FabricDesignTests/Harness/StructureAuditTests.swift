import AppKit
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The structural audits of DESIGN.md 5.5 over real AppKit view trees: `GlassAudit`, `CustomViewAudit` and
/// `FeatureAudit` each flag the defect their fixture reproduces and nothing next to it that is correct.
@MainActor
@Suite(.scratchDirectory)
struct StructureAuditTests {
    /// Glass inside the transcript's document view is glass in the content layer (a blocker); glass inside the
    /// composer's container is allowed; glass sitting in no host is flagged as outside every host.
    @Test func glassAuditFlagsGlassInContent() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let transcript = NSView(frame: NSRect(x: 0, y: 100, width: 700, height: 520))
        transcript.identifier = NSUserInterfaceItemIdentifier(DesignRegion.transcriptDocument.identifier)
        transcript.addSubview(NSGlassEffectView(frame: NSRect(x: 40, y: 40, width: 120, height: 36)))
        let composer = NSGlassEffectContainerView(frame: NSRect(x: 0, y: 0, width: 700, height: 60))
        composer.identifier = NSUserInterfaceItemIdentifier(DesignRegion.composerContainer.identifier)
        let field = NSGlassEffectView(frame: NSRect(x: 50, y: 11, width: 600, height: 32))
        let fieldHolder = NSView(frame: composer.bounds)
        fieldHolder.addSubview(field)
        composer.contentView = fieldHolder
        let stray = NSGlassEffectView(frame: NSRect(x: 800, y: 300, width: 36, height: 36))
        for view in [transcript, composer, stray] {
            content.addSubview(view)
        }
        let key = try RenderKey(surface: "fixture", state: "glass", appearance: .dark)

        // Act
        let findings = GlassAudit.findings(in: Self.sidecar(of: window, key: key))

        // Assert
        #expect(
            findings.map(\.problem) == [
                .glassInContent(className: "NSGlassEffectView", region: .transcriptDocument), .glassOutsideHost(className: "NSGlassEffectView"),
            ])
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
        #expect(elsewhere.map(\.problem) == [.excludedFeature(entry: "Recording voice messages", found: "mic.fill", place: .symbol)], "\(elsewhere)")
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

    /// The sidecar of `window` without a render, for audits that read only the view tree.
    static func sidecar(of window: NSWindow, key: RenderKey, menus: [SidecarMenu] = []) -> RenderSidecar {
        window.appearance = NSAppearance(named: RenderAppearance.name(for: key.appearance, contrast: key.contrast))
        window.layoutIfNeeded()
        return RenderSidecar(
            render: key, set: .a, scale: WindowRenderer.scale, displayOptions: .standard, transcriptTextSize: 13, media: .ready,
            views: ViewSnapshotter.views(of: window), menus: menus)
    }
}
