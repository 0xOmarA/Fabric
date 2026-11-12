import AppKit
import FabricTestHarness
import FabricUI
import Foundation

/// The window-level facts a revision 3 sidecar records beside its views (DESIGN.md 5.4 step 6): the live scroll edge
/// style of every accessory, read before the render forces them hard; the field's theme, glows and veil; and the
/// toolbar items drawn `.prominent`.
@MainActor
enum WindowFacts {
    /// Every scroll edge accessory of `window` with its live style: the titlebar's accessories and the top and bottom
    /// accessories of every split view item under the window's content view controller. `preferredScrollEdgeEffectStyle`
    /// is macOS 26.1 API (2.9.8); before it there is nothing to read. A window without a titlebar (a panel such as the
    /// composer's suggestions) has no titlebar accessories, and AppKit raises when they are asked for.
    static func scrollEdges(of window: NSWindow) -> [LiveScrollEdge] {
        guard #available(macOS 26.1, *) else {
            return []
        }
        let titlebar = window.styleMask.contains(.titled) ? window.titlebarAccessoryViewControllers : []
        var edges = titlebar.map { accessory in
            edge(view: accessory.view, accessory: "NSTitlebarAccessoryViewController", get: { accessory.preferredScrollEdgeEffectStyle }) {
                accessory.preferredScrollEdgeEffectStyle = $0
            }
        }
        for split in splitViewControllers(under: window.contentViewController) {
            for item in split.splitViewItems {
                for accessory in item.topAlignedAccessoryViewControllers + item.bottomAlignedAccessoryViewControllers {
                    edges.append(
                        edge(view: accessory.view, accessory: "NSSplitViewItemAccessoryViewController", get: { accessory.preferredScrollEdgeEffectStyle }) {
                            accessory.preferredScrollEdgeEffectStyle = $0
                        })
                }
            }
        }
        return edges
    }

    /// One accessory's edge: its live style now, and what forces it hard and puts it back.
    @available(macOS 26.1, *)
    private static func edge(
        view: NSView, accessory: String, get: @escaping () -> NSScrollEdgeEffectStyle, set: @escaping (NSScrollEdgeEffectStyle) -> Void
    ) -> LiveScrollEdge {
        let live = get()
        return LiveScrollEdge(view: view, accessory: accessory, style: style(of: live)) {
            set(.hard)
            return { set(live) }
        }
    }

    /// Forces the hard style on every accessory of `edges` (5.4's artefacts: soft and automatic edges blank the pane
    /// offscreen) and returns what puts each one back.
    static func forceHard(_ edges: [LiveScrollEdge]) -> [ScrollEdgeRestore] {
        edges.map { ScrollEdgeRestore(put: $0.forceHard()) }
    }

    /// Puts back the styles `forceHard` replaced.
    static func restore(_ restores: [ScrollEdgeRestore]) {
        for restore in restores {
            restore.put()
        }
    }

    /// The sidecar's record of `style`.
    @available(macOS 26.1, *)
    static func style(of style: NSScrollEdgeEffectStyle) -> ScrollEdgeStyle {
        if style == .hard {
            return .hard
        }
        return style == .soft ? .soft : .automatic
    }

    /// The field of `window`'s tree as it draws now, or `nil` for a window without one.
    static func field(of window: NSWindow) -> SidecarField? {
        guard let root = window.contentView, let field = first(FieldView.self, under: root) else {
            return nil
        }
        let painter = field.painter
        return SidecarField(theme: painter.theme.name, glows: painter.lifts.count, veil: field.state.keyState == .notKey ? .on : .off)
    }

    /// The toolbar items of `window` drawn with the `.prominent` style.
    static func toolbarTints(of window: NSWindow) -> [SidecarToolbarTint] {
        (window.toolbar?.items ?? []).filter { $0.style == .prominent }.map { item in
            SidecarToolbarTint(
                item: item.itemIdentifier.rawValue,
                role: item.backgroundTintColor.flatMap { Resolved.record($0, slot: .tint, in: window.effectiveAppearance)?.role })
        }
    }

    /// The split view controllers in `controller`'s tree, `controller` first.
    private static func splitViewControllers(under controller: NSViewController?) -> [NSSplitViewController] {
        guard let controller else {
            return []
        }
        let own = (controller as? NSSplitViewController).map { [$0] } ?? []
        return own + controller.children.flatMap(splitViewControllers(under:))
    }

    /// The first view of `type` under `root`, depth first, `root` included.
    private static func first<View: NSView>(_ type: View.Type, under root: NSView) -> View? {
        if let match = root as? View {
            return match
        }
        for subview in root.subviews {
            if let match = first(type, under: subview) {
                return match
            }
        }
        return nil
    }
}

/// One accessory's live scroll edge, with what forces it hard.
@MainActor
struct LiveScrollEdge {
    /// The accessory's view.
    let view: NSView
    /// The accessory's class.
    let accessory: String
    /// Its live style, read when the record was made.
    let style: ScrollEdgeStyle
    /// Forces the hard style and returns what puts the live one back.
    let forceHard: () -> () -> Void
}

/// What puts one accessory's style back after a render forced it hard.
@MainActor
struct ScrollEdgeRestore {
    /// Puts the style back.
    let put: () -> Void
}
