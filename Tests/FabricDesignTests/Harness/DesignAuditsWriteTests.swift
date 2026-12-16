import AppKit
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// `DesignAudits.write` (DESIGN.md 5.4 step 7, 5.5): the one place a scene's renders meet every audit, so a render
/// suite that writes its findings through it can never skip one. The flag tests prove each audit alone; this proves
/// the writer runs them all and writes what they found where the critic reads it.
@MainActor
@Suite(.scratchDirectory)
struct DesignAuditsWriteTests {
    /// One render of a window holding a mistake for each audit the writer calls (built from the flag tests' fixtures:
    /// glass in a card's document, a glass tint, Fabric's own material, the header's accessory at the soft edge, a card
    /// with no separation, the orchid planted on the field, an unlisted view class, Send Later, a symbol outside 2.8,
    /// the retired padlock, a Helvetica label, a key-view loop that ends, near-black text on the dark field, a literal
    /// colour, a rail tile off its token and an unlabelled image button) is written to `findings/<surface>.json`, which
    /// decodes to at least one finding of every audit, by the audit's name, and to both of `SymbolAudit`'s (the table and
    /// the padlock), which share it.
    @available(macOS 26.1, *)
    @Test func designAuditsWriteEveryAuditsFindings() throws {
        // Arrange
        let window = AuditMistakesFixture.window()
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let render = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "every-audit", appearance: .dark)), into: run)
        let orchid = try #require(SRGBColour(hex: "#E880D6"))
        let planted = RenderOutput(
            png: render.png, sidecarURL: render.sidecarURL, sidecar: render.sidecar,
            pixels: GlassRulesAuditTests.paint(orchid, in: AuditMistakesFixture.orchid, over: render.pixels), criticPixels: render.criticPixels,
            accessibility: render.accessibility)

        // Act
        _ = try DesignAudits.write([planted], surface: "fixture-every-audit", context: .other, into: run)

        // Assert
        let written = try AuditMistakesFixture.entries(in: Data(contentsOf: run.url.appending(path: "findings/fixture-every-audit.json")))
        let audits = Set(written.map(\.audit))
        let expected = Set(DesignAuditName.allCases.filter { $0 != .motion }.map(\.rawValue))
        #expect(expected.subtracting(audits).sorted() == [], "\(written)")
        #expect(written.contains(WrittenFinding(audit: DesignAuditName.symbol.rawValue, problem: AuditProblem.retiredPadlock(name: "lock.fill").description)), "\(written)")
        #expect(written.contains(WrittenFinding(audit: DesignAuditName.symbol.rawValue, problem: AuditProblem.symbolNotInTable(name: "cloud.sun").description)), "\(written)")
    }
}

/// The window of `designAuditsWriteEveryAuditsFindings`: the flag tests' planted mistakes side by side on the field, a
/// split item's accessories above and below.
@MainActor
enum AuditMistakesFixture {
    /// Where the orchid is painted on the field, in the render's points: right of every planted view, between the
    /// header's and the composer's accessories.
    static let orchid = DesignRect(x: 1300, y: 440, width: 40, height: 30)

    /// The window: the field as the split item's view, the header's accessory at the soft edge and the composer's at
    /// the automatic one, and the planted views in the field's left part.
    @available(macOS 26.1, *)
    static func window() -> NSWindow {
        let window = FixtureWindows.make()
        let size = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let field = FieldView(state: FieldState(options: .fixed(.standard)), frame: size)
        let split = NSSplitViewController()
        let pane = NSViewController()
        pane.view = field
        let item = NSSplitViewItem(viewController: pane)
        split.addSplitViewItem(item)
        let header = NSSplitViewItemAccessoryViewController()
        header.view = GlassFixtures.region(.conversationHeader, frame: NSRect(x: 0, y: 0, width: 1440, height: 78))
        header.preferredScrollEdgeEffectStyle = .soft
        let composer = NSSplitViewItemAccessoryViewController()
        composer.view = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 0, y: 0, width: 1440, height: 60))
        composer.preferredScrollEdgeEffectStyle = .automatic
        item.addTopAlignedAccessoryViewController(header)
        item.addBottomAlignedAccessoryViewController(composer)
        window.contentViewController = split
        window.setFrame(size, display: false)
        let planted = plants(keyLoopEnd: field)
        for view in planted {
            field.addSubview(view)
        }
        window.initialFirstResponder = planted.first { $0 is NSSearchField }
        return window
    }

    /// The planted views, in the field's coordinates (x under 1100); the key-view loop runs from the search field
    /// through Send Later to `keyLoopEnd`, which leads nowhere.
    private static func plants(keyLoopEnd: NSView) -> [NSView] {
        let document = GlassFixtures.region(.cardDocument, frame: NSRect(x: 20, y: 120, width: 200, height: 80))
        document.addSubview(GlassFixtures.capsule(frame: NSRect(x: 20, y: 20, width: 120, height: 36), control: true))
        let pills = GlassFixtures.region(.floatingControls, frame: NSRect(x: 240, y: 120, width: 200, height: 40))
        let tinted = GlassFixtures.capsule(frame: NSRect(x: 0, y: 0, width: 120, height: 28), control: true)
        tinted.tintColor = .systemPurple
        pills.addSubview(tinted)
        let material = FabricMaterialFixture(frame: NSRect(x: 460, y: 120, width: 80, height: 80))
        let card = GlassFixtures.region(.card, frame: NSRect(x: 560, y: 120, width: 200, height: 120))
        let unlisted = UnlistedFixtureView(frame: NSRect(x: 780, y: 120, width: 60, height: 60))
        let sendLater = NSButton(title: "Send Later", target: nil, action: nil)
        sendLater.frame = NSRect(x: 20, y: 260, width: 120, height: 32)
        let cloud = symbol("cloud.sun", at: NSPoint(x: 160, y: 264))
        let padlock = symbol("lock.fill", at: NSPoint(x: 200, y: 264))
        let helvetica = FixtureWindows.label("Helvetica", frame: NSRect(x: 240, y: 264, width: 120, height: 20), colour: .white)
        helvetica.font = NSFont(name: "Helvetica", size: 13)
        let faint = FixtureWindows.label("Barely there", frame: NSRect(x: 380, y: 264, width: 160, height: 20), colour: NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        let stray = FixtureWindows.swatch(frame: NSRect(x: 560, y: 264, width: 30, height: 30), colour: NSColor(srgbRed: 0x13 / 255, green: 0x57 / 255, blue: 0x9B / 255, alpha: 1))
        let rail = GlassFixtures.region(.rail, frame: NSRect(x: 620, y: 260, width: 72, height: 200))
        let tile = NSView(frame: NSRect(x: 18, y: 20, width: 40, height: 36))
        tile.identifier = NSUserInterfaceItemIdentifier(GeometryPart.railTile.identifier)
        rail.addSubview(tile)
        let unlabelled = NSButton(image: NSImage(size: NSSize(width: 16, height: 16)), target: nil, action: nil)
        unlabelled.frame = NSRect(x: 720, y: 264, width: 28, height: 28)
        unlabelled.imagePosition = .imageOnly
        let search = NSSearchField(frame: NSRect(x: 780, y: 264, width: 200, height: 28))
        ViewTreeIsland.setNextKeyView(of: search, to: sendLater)
        ViewTreeIsland.setNextKeyView(of: sendLater, to: keyLoopEnd)
        return [document, pills, material, card, unlisted, sendLater, cloud, padlock, helvetica, faint, stray, rail, unlabelled, search]
    }

    /// An image view of the system symbol `name` at `origin`, 24 pt square.
    private static func symbol(_ name: String, at origin: NSPoint) -> NSImageView {
        let view = NSImageView(frame: NSRect(origin: origin, size: NSSize(width: 24, height: 24)))
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        return view
    }

    /// The findings the file `data` holds, each as its audit's name and its problem's text.
    static func entries(in data: Data) throws -> [WrittenFinding] {
        let document = try JSONDocument.parse(Array(data))
        guard case .array(let findings) = try document.root.value() else {
            return []
        }
        return findings.compactMap { finding -> WrittenFinding? in
            guard case .object(let object) = finding, case .string(let audit) = object[JSONKey("audit")],
                case .string(let problem) = object[JSONKey("problem")]
            else {
                return nil
            }
            return WrittenFinding(audit: audit, problem: problem)
        }
    }
}

/// One finding as a findings file holds it: the audit's name and the problem's text.
struct WrittenFinding: Hashable, CustomStringConvertible {
    /// The audit's name.
    let audit: String
    /// The problem's text.
    let problem: String

    /// `audit: problem`.
    var description: String { "\(audit): \(problem)" }
}
