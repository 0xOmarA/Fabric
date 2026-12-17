import AppKit
import FabricPresentation
import FabricUI
import Foundation
import Testing

@Suite
struct ThemeTests {
    /// AppKit colours stay dynamic. Controls and hints must not disappear under Increase Contrast.
    @Test func systemAndHighContrastColours() {
        let system: Set<ColourRole> = [.glassLabel, .glassSecondary, .placeholder, .disabledGlyph, .glassFill, .accent, .focusRing]
        let visible: [ColourRole] = [.primaryButton, .dialogFieldEdge, .dialogButtonEdge, .dialogHint, .newMessageRule, .composerCodeFill, .composerCodeEdge]

        let systemRoles = Set(ColourRole.allCases.filter(\.isSystemRole))
        let missing = visible.filter { role in
            DesignAppearance.allCases.contains { FabricColor.resolved(role, in: $0).alpha == 0 }
        }

        #expect(missing.isEmpty)
        #expect(systemRoles == system)
        #expect(ColourRole.glassLabel.uniformSystemColour == .label)
    }

    /// `callStage` is Slack's huddle window aubergine (#4A154B, the mini window's) in all four values; the call roles give
    /// their dark value in light, since call windows are always dark, as Slack's huddle window is; no call role is a theme
    /// role, so the stage keeps Slack's huddle colour whatever theme the main window wears.
    @Test func callRolesKeepSlacksHuddleColoursInBothModes() {
        let calls: [ColourRole] = [.callStage, .callBandLight, .callBandDark, .callControlOn, .callControlOff, .callControlOnGlyph, .callTileEdge, .callLeave]

        let stage = DesignAppearance.allCases.map { FabricColor.resolved(.callStage, in: $0) }
        let lightIsDark = calls.map { FabricColor.resolved($0, in: .light) == FabricColor.resolved($0, in: .dark) }

        #expect(stage.allSatisfy { $0 == SRGBValue(hex: 0x4A154B) }, "\(stage)")
        #expect(lightIsDark.allSatisfy { $0 }, "\(lightIsDark)")
        #expect(calls.allSatisfy { ThemeColourRole(rawValue: $0.rawValue) == nil })
    }

    /// Aubergine is the default and the only built-in theme; another theme is only one the person brought in, chosen in
    /// Settings › Appearance (D41, principle 18, 2.7.6). A new Appearance pane starts on "Aubergine" and
    /// the app menu bar has no theme chooser. Keyboard Shortcuts can name the controls in Settings.
    @MainActor
    @Test func builtInThemeIsTheDefault() {
        let menu = MainMenuBuilder.build(bindings: ShortcutBindings())

        let running = RunningTheme()
        let pane = ThemeSettingsModel(actions: .inert)
        let entries = MainMenuTests.items(of: menu.menu).filter { !$0.isHidden }.map(\.title)
        let choosing = entries.filter { title in ["Theme", "Aubergine"].contains { title.localizedCaseInsensitiveContains($0) } }

        #expect(running.theme == .aubergine && running.changes == 0)
        #expect(pane.chosen == nil && pane.listings.isEmpty && ThemePaneCopy.builtIn == "Aubergine")
        #expect(!entries.isEmpty)
        #expect(choosing.isEmpty, "\(choosing)")
    }
}
