import AppKit
import FabricComponents
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// Renders the native sheet cards, key and inactive tabs, and glass or opaque confirmation capsule.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AppKitFormSurfaceRenders {
    private typealias Example = (state: String, view: NSView)

    private static func examples(in appearance: FabricUI.DesignAppearance, contrast: ContrastSetting) -> [Example] {
        let tabs = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1, contrast: contrast)
        tabs.layoutSubtreeIfNeeded()
        let notKey = SheetTabsView(titles: ["About", "Members", "Settings"], selected: 1, contrast: contrast)
        notKey.keyState = .notKey
        notKey.layoutSubtreeIfNeeded()
        let card = ContentCardView(
            rows: [
                .labelValue(label: "Topic", value: "Weekly design review", edit: "Edit"), .staticValue(title: "Local time", value: "4:12 PM"),
                .action(title: "Leave Conversation…", isDestructive: true),
            ], width: 420, appearance: appearance)
        card.layoutSubtreeIfNeeded()
        var examples: [Example] = [("tabs", tabs), ("tabs-not-key", notKey), ("content-card", card)]
        let toasts: [(String, Toast, String)] = [
            ("link-copied", .linkCopied, "Link copied"), ("code-copied", .codeCopied, "Copied"),
            ("forwarded", .forwarded(destination: "design-review"), "Forwarded to design-review"),
        ]
        for (name, toast, text) in toasts {
            examples.append((name, ToastView(toast, text: text, transparency: .standard, appearance: appearance)))
            examples.append(("\(name)-opaque", ToastView(toast, text: text, transparency: .reduced, appearance: appearance)))
        }
        return examples
    }

    /// The delivered surfaces retain their row order, tab selection and native transparency variants.
    @Test func nativeSurfacesKeepTheirMeasuredStates() throws {
        let folder = try DesignRenders.folder(named: "forms")
        var renders: [(RenderOutput, Example, FabricUI.DesignAppearance)] = []

        for mode in DesignContrast.allCases {
            for lightOrDark in SnapshotAppearance.allCases {
                let contrast: ContrastSetting = mode == .high ? .increased : .standard
                let appearance = FabricUI.DesignAppearance(bestMatch: lightOrDark == .light ? .aqua : .darkAqua)
                let current = contrast == .increased ? appearance.highContrast : appearance
                for tile in Self.examples(in: current, contrast: contrast) {
                    let size = DesignSize(width: Int(tile.view.frame.width.rounded(.up)) + 24, height: Int(tile.view.frame.height.rounded(.up)) + 24)
                    let window = FixtureWindows.make(size: size, styleMask: .borderless)
                    defer { window.close() }
                    let backdrop = FixtureWindows.swatch(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                                                         colour: FabricColor.color(.cardBackground))
                    window.contentView = backdrop
                    tile.view.setFrameOrigin(CGPoint(x: 12, y: 12))
                    backdrop.addSubview(tile.view)
                    let key = try RenderKey(surface: "c-appkit-form-surfaces", state: tile.state, appearance: lightOrDark, contrast: mode, size: size)
                    renders.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), tile, current))
                }
            }
        }

        #expect(renders.count == (3 + 6) * 4)
        for (_, cell, appearance) in renders {
            if let card = cell.view as? ContentCardView {
                #expect(card.rowViews.count == 3)
                #expect(card.rowViews.allSatisfy { $0.isFlipped && $0.frame.height >= 44 })
                #expect(card.layer?.cornerRadius == 12)
            }
            if let tabs = cell.view as? SheetTabsView {
                let role: PaintRole = cell.state == "tabs" ? .theme(.tabUnderline) : .fixed(.tabUnderlineNotKey)
                let mountedSelection = tabs.tabs.first { $0.state == .on }
                let selected = try #require(mountedSelection)
                let capturedUnderline = tabs.layer?.sublayers?.first { $0.frame.height == 2 && $0.frame.width == selected.frame.width }
                let underline = try #require(capturedUnderline)
                #expect(tabs.selectedIndex == 1)
                #expect(selected.title == "Members" && selected.cell?.accessibilityRole() == .radioButton)
                #expect(underline.backgroundColor == FabricColor.resolved(role, in: appearance).color.cgColor)
            }
            if let toast = cell.view as? ToastView {
                #expect(toast.frame.height == 28 && !toast.acceptsFirstResponder)
                #expect((toast.capsule is NSGlassEffectView) != cell.state.hasSuffix("-opaque"))
                #expect(!toast.label.stringValue.isEmpty && toast.symbol.frame.size == CGSize(width: 16, height: 16))
            }
        }
    }
}
