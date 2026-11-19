package import AppKit
internal import SwiftUI
internal import Synchronization

/// The theme the running app draws with (DESIGN.md 2.7.6): Aubergine until the person chooses a theme they brought in,
/// one value for the whole process, so every window draws with the same theme. Views never hold it: `FabricColor`
/// reads it each time a [T] role resolves (through `FabricTheme.current`), the field reads it at each draw, and
/// SwiftUI views that ask `FabricColor` for a colour observe it, so a change reaches them without a relaunch.
///
/// ```swift
/// RunningTheme.shared.switchTo(.aubergine, windows: NSApplication.shared.windows)
/// ```
nonisolated package final class RunningTheme: Observable, Sendable {
    /// The process's theme.
    package static let shared = RunningTheme()

    /// Observation bookkeeping: SwiftUI bodies that resolve a colour read `theme` through `observe()`.
    private let registrar = ObservationRegistrar()
    /// The theme and the number of changes so far.
    private let state = Mutex(RunningThemeState(theme: .aubergine, changes: 0, content: [:]))

    /// A running theme at Aubergine; the app has one (`shared`), tests may make their own.
    package init() {}

    /// The theme views draw with now.
    package var theme: FabricTheme {
        registrar.access(self, keyPath: \.theme)
        return state.withLock { $0.theme }
    }

    /// The colour the running theme gives the content role `role` in `appearance`, or nil where Fabric's own value
    /// stays; read under the lock without copying the theme, as every drawing of a content colour asks.
    package func content(_ role: ColourRole, in appearance: DesignAppearance) -> SRGBValue? {
        state.withLock { $0.content[role]?.value(in: appearance) ?? nil }
    }

    /// How many times the theme changed in this process: an unchanged theme counts nothing.
    package var changes: Int {
        state.withLock { $0.changes }
    }

    /// Records a read of the theme for an observing SwiftUI body: a body that resolves a colour builds again when the
    /// theme changes.
    package func observe() {
        registrar.access(self, keyPath: \.theme)
    }

    /// Makes `theme` the one views draw with; whether it differed from the one before.
    @discardableResult
    package func replace(with theme: FabricTheme) -> Bool {
        let differs = state.withLock { $0.theme != theme }
        guard differs else {
            return false
        }
        registrar.withMutation(of: self, keyPath: \.theme) {
            let content = Self.content(of: theme)
            state.withLock { stored in
                stored.theme = theme
                stored.changes += 1
                stored.content = content
            }
        }
        return true
    }

    /// Makes `theme` the one views draw with and redraws every view of `windows` in place: nothing closes, moves or
    /// changes size, and an unchanged theme redraws nothing. Whether anything was redrawn.
    @MainActor
    @discardableResult
    package func switchTo(_ theme: FabricTheme, windows: [NSWindow]) -> Bool {
        guard replace(with: theme) else {
            return false
        }
        for window in windows {
            ThemeRedraw.redraw(window)
        }
        return true
    }
}

/// The running theme's state, under its lock.
nonisolated private struct RunningThemeState: Sendable {
    /// The theme.
    var theme: FabricTheme
    /// The changes so far.
    var changes: Int
    /// The theme's content colours by role, in light and dark (`FabricTheme.content`).
    var content: [ColourRole: AppearanceValues<SRGBValue?>]
}

nonisolated extension RunningTheme {
    /// `theme`'s content colours by role; a name that is no content role is left out.
    fileprivate static func content(of theme: FabricTheme) -> [ColourRole: AppearanceValues<SRGBValue?>] {
        var content: [ColourRole: AppearanceValues<SRGBValue?>] = [:]
        for (name, values) in theme.content ?? [:] {
            if let role = ColourRole(rawValue: name) {
                content[role] = AppearanceValues(values.light?.value, values.dark?.value, nil, nil)
            }
        }
        return content
    }
}

/// Redrawing a window in place after the theme changed: what a change of the window's appearance does, without one.
@MainActor
package enum ThemeRedraw {
    /// Tells every view of `window`'s content, and of its sheets and child windows, that its colours changed, as AppKit
    /// does when the effective appearance changes: each view re-reads the colours it set on its layers and draws again.
    /// Frames and the view tree are untouched. The title bar draws no theme colour.
    package static func redraw(_ window: NSWindow) {
        for sheet in window.sheets {
            redraw(sheet)
        }
        for child in window.childWindows ?? [] {
            redraw(child)
        }
        if let content = window.contentView {
            visit(content)
        }
    }

    /// `view` and every view under it.
    private static func visit(_ view: NSView) {
        view.viewDidChangeEffectiveAppearance()
        view.needsDisplay = true
        view.needsLayout = true
        for subview in view.subviews {
            visit(subview)
        }
    }
}
