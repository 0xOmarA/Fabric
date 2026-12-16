import AppKit
import FabricComponents
import FabricTestViews
import FabricUI
import Testing

/// Check what the actual controls paint, both at first layout and after a live appearance change.
@MainActor
struct AppearanceSwitchTests {
    @Test(arguments: DesignAppearance.allCases)
    func rolesResolveAtDrawTime(from start: DesignAppearance) {
        let flipped: DesignAppearance = start.isDark ? .light : .dark
        let end = start.isHighContrast ? flipped.highContrast : flipped
        FabricColor.$accentSource.withValue(.multicolor) {
            let controls = Self.controls(in: start)
            let window = offscreenWindow()
            defer { window.close() }
            window.appearance = start.appearance
            for (view, _) in controls {
                window.contentView?.addSubview(view)
            }

            for appearance in [start, end] {
                window.appearance = appearance.appearance
                window.layoutIfNeeded()
                window.contentView?.displayIfNeeded()
                for (view, role) in controls {
                    view.layoutSubtreeIfNeeded()
                    let expected = FabricColor.resolved(role, in: appearance)
                    let layers = TestViews.all(in: view).compactMap(\.layer)
                    let colours = layers.flatMap { [$0] + ($0.sublayers ?? []) }.flatMap(Self.colours)
                    #expect(colours.contains(Self.rgba(expected)), "\(type(of: view)) \(appearance) missing \(role): \(colours)")
                }
            }
        }
    }

    private static func rgba(_ value: SRGBValue) -> UInt32 {
        (value.hex << 8) | UInt32(clamping: Int((value.alpha * 255).rounded()))
    }

    private static func colours(_ layer: CALayer) -> [UInt32] {
        let shape = layer as? CAShapeLayer
        let colours = [layer.backgroundColor, layer.borderColor, shape?.fillColor, shape?.strokeColor]
        return colours.compactMap { colour in
            guard let colour, let rgb = NSColor(cgColor: colour)?.usingColorSpace(.sRGB) else { return nil }
            return rgba(SRGBValue(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent))
        }
    }

    private static func controls(in appearance: DesignAppearance) -> [(NSView, PaintRole)] {
        let contrast: ContrastSetting = appearance.isHighContrast ? .increased : .standard
        func online(_ surface: AvatarSurface) -> AvatarView {
            let view = AvatarView(side: 36, surface: surface, contrast: contrast)
            view.show(.person("@ava:example.org"))
            view.mark = .presence(.online)
            return view
        }
        func tabs(_ key: Bool) -> SheetTabsView {
            let view = SheetTabsView(titles: ["About", "Members"], selected: 1, contrast: contrast)
            if !key { view.keyState = .notKey }
            return view
        }
        func skeleton(_ surface: SkeletonSurface) -> SkeletonView {
            SkeletonView(shapes: SkeletonView.railTiles, surface: surface, contrast: contrast, label: "Loading", frame: CGRect(x: 0, y: 0, width: 36, height: 80))
        }
        let notice = LocalNoticeBandView(
            notice: .identityChange, sentence: "Ava’s identity changed", detail: nil,
            actions: [StateAction(title: "Verify…") {}], contrast: contrast, appearance: appearance)
        notice.setFrameSize(CGSize(width: 620, height: 120))
        let retry = makeInlineRetryNotice(sentence: "Couldn't load members.", retry: StateAction(title: "Retry") {}, appearance: appearance)
        retry.setFrameSize(CGSize(width: 420, height: 60))
        return [
            (online(.card), .fixed(.presenceOnline)),
            (online(.listPane), .theme(.listPresence)),
            (CountTileView(count: 3, contrast: contrast), .theme(.listTileEdge)),
            (CountPillView(style: .list(.unselected), count: 1, isMention: false, contrast: contrast), .theme(.listCountPill)),
            (CountPillView(style: .list(.unselected), count: 3, isMention: true, contrast: contrast), .theme(.listCountPill)),
            (CountPillView(style: .iconOnly(.unselected), count: 1, isMention: true, contrast: contrast), .theme(.listCountPill)),
            (CountPillView(style: .list(.selectedInactive), count: 4, isMention: false, contrast: contrast), .theme(.listSelectedInactiveText)),
            (UnreadDotView(kind: .tab, contrast: contrast), .fixed(.accent)),
            (TypingDotsView(motion: .reduced, contrast: contrast), .theme(.listMeta)),
            (tabs(true), .theme(.tabUnderline)),
            (tabs(false), .fixed(.tabUnderlineNotKey)),
            (ContentCardView(rows: [.staticValue(title: "Local time", value: "4:12 PM"), .action(title: "Leave", isDestructive: true)], width: 420, appearance: appearance), .fixed(.hairline)),
            (notice, .fixed(.controlEdge)),
            (retry, .fixed(.controlEdge)),
            (skeleton(.card), .fixed(.skeleton)),
            (skeleton(.listPane), .theme(.listSkeleton)),
            (skeleton(.field), .theme(.railSkeleton)),
        ]
    }
}
