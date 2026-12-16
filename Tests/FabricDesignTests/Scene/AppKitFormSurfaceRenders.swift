import AppKit
import FabricComponents
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// The toast uses real glass or an opaque capsule when transparency is reduced.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AppKitFormSurfaceRenders {
    @Test func confirmationsKeepTheirMeasuredStates() throws {
        let folder = try DesignRenders.folder(named: "forms")
        let toasts: [(String, Toast, String)] = [
            ("link-copied", .linkCopied, "Link copied"), ("code-copied", .codeCopied, "Copied"),
            ("forwarded", .forwarded(destination: "design-review"), "Forwarded to design-review"),
        ]

        for mode in DesignContrast.allCases {
            for lightOrDark in SnapshotAppearance.allCases {
                let appearance = FabricUI.DesignAppearance(bestMatch: lightOrDark == .light ? .aqua : .darkAqua)
                let current = mode == .high ? appearance.highContrast : appearance
                for (name, toast, text) in toasts {
                    for opaque in [false, true] {
                        let state = opaque ? name + "-opaque" : name
                        let view = ToastView(toast, text: text, transparency: opaque ? .reduced : .standard, appearance: current)
                        let size = DesignSize(width: Int(ceil(view.frame.width)) + 24, height: Int(ceil(view.frame.height)) + 24)
                        let window = FixtureWindows.make(size: size, styleMask: .borderless)
                        defer { window.close() }
                        let frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                        let backdrop = FixtureWindows.swatch(frame: frame, colour: FabricColor.color(.cardBackground))
                        window.contentView = backdrop
                        view.setFrameOrigin(CGPoint(x: 12, y: 12))
                        backdrop.addSubview(view)
                        let key = try RenderKey(surface: "c-appkit-form-surfaces", state: state, appearance: lightOrDark, contrast: mode, size: size)
                        _ = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)

                        #expect(view.frame.height == 28 && !view.acceptsFirstResponder)
                        #expect((view.capsule is NSGlassEffectView) != opaque)
                        #expect(!view.label.stringValue.isEmpty && view.symbol.frame.size == CGSize(width: 16, height: 16))
                    }
                }
            }
        }
    }
}
