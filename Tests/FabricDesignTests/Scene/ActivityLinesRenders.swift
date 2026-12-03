import AppKit
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import SwiftUI
import Testing

/// The activity line choices' renders (DESIGN 3.8.8.4, 3.8.8.5, 3.8.8.8), light and dark: Settings › Messages & media
/// with its "Activity in conversations" section (every kind shown, one kind refused with its line, a newer version's
/// read-only rows), and a conversation's Activity sheet (every kind following Settings, a mixed conversation under a
/// Settings that hides two kinds, a newer version's read-only sheet, a save that could not be recorded). Each draws its
/// words, and no pop-up or label is cut short in the sheet's 520 pt (`TextFitAudit`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityLinesRenders {
    /// The section's states, the pane drawn whole at its fitting height.
    @Test func messagesAndMediaDrawsTheActivitySection() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "activity-lines")
        let states: [(String, ActivityLinesSectionFacts, [String])] = [
            ("settings-activity-default", .rows(.standard, refused: nil), [L10n.settingsActivityTitle(), L10n.settingsActivityDescription()] + Self.settingsTitles),
            (
                "settings-activity-refused", .rows(ActivityLineSettings(hidden: [.pins], origin: .readable), refused: .pins),
                [L10n.settingsActivityPins(), L10n.settingsActivityWriteFailed()]
            ),
            ("settings-activity-newer", .rows(ActivityLineSettings(hidden: [], origin: .newerVersion), refused: nil), [L10n.settingsActivityNewerVersion()]),
            ("settings-activity-guest", .guest, [L10n.settingsActivityGuest()]),
        ]
        var outputs: [(RenderOutput, [String], String)] = []

        // Act
        for (state, facts, words) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let section = ActivityLinesSettingsModel(facts: facts) { _ in }
                let local = SettingsLocalModel(values: .standard, actions: .inert)
                let view = MessagesAndMediaPane(model: local, activity: .account(.ready(section)), accountPicker: nil)
                let window = Self.window(NSHostingController(rootView: view.frame(width: 560).padding(32)), appearance: appearance)
                outputs.append((try Self.render(window, surface: "s24-activity", state: state, appearance: appearance, into: folder), words, state))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == states.count * 2)
        for (output, words, state) in outputs {
            let texts = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
            for word in words {
                #expect(RenderedText.contains(word, in: texts), "\(state): \(word) not drawn")
            }
        }
    }

    /// Both appearances keep the chosen account reachable while its activity settings open or fail.
    @Test func messagesAndMediaKeepsTheAccountDuringAnUnavailableRead() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "activity-lines")
        let selected = try AccountKey(String(repeating: "a", count: 32))
        let next = try AccountKey(String(repeating: "b", count: 32))
        let settings = SettingsModel()
        settings.showAccounts([
            SettingsAccount(key: selected, userId: try UserId("@noor:example.org"), displayName: nil, access: .member),
            SettingsAccount(key: next, userId: try UserId("@ben:example.org"), displayName: nil, access: .member),
        ])
        settings.chooseAccount(next)
        let local = SettingsLocalModel(values: .standard, actions: .inert)
        let states: [(String, ActivityLinesSectionChoice, String?, Bool)] = [
            ("account-not-offered", .notOffered, nil, false),
            ("account-signed-out", .noAccount, SettingsCopy.signInFirst, false),
            ("account-opening", .account(.waiting(SettingsCopy.accountLoading)), SettingsCopy.accountLoading, true),
            ("account-unavailable", .account(.waiting(SettingsCopy.accountUnavailable)), SettingsCopy.accountUnavailable, true),
        ]
        var samples: [([String], String?, Bool)] = []

        // Act
        for (state, choice, message, hasPicker) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let body = MessagesAndMediaPane(model: local, activity: choice, accountPicker: .whenNeeded(for: settings))
                let window = Self.window(NSHostingController(rootView: body.frame(width: 560).padding(32)), appearance: appearance)
                let output = try Self.render(window, surface: "s24-activity", state: state, appearance: appearance, into: folder)
                let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
                samples.append((words, message, hasPicker))
                window.close()
            }
        }

        // Assert
        #expect(samples.count == states.count * 2)
        let statuses = [SettingsCopy.signInFirst, SettingsCopy.accountLoading, SettingsCopy.accountUnavailable]
        for (words, message, hasPicker) in samples {
            #expect(statuses.filter { RenderedText.contains($0, in: words) } == [message].compactMap { $0 })
            #expect(words.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "Account" } == hasPicker)
        }
    }

    /// The sheet's states.
    @Test func activitySheetDrawsEachState() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "activity-lines")
        let hiding: [ActivityLineKind: ActivityLineSetting] = [.joinsAndLeaves: .hide, .profileChanges: .hide]
        let mixed = ConversationChoicesShown(settings: hiding, overrides: [.joinsAndLeaves: .alwaysShow, .pins: .alwaysHide], origin: .readable)
        let states: [(String, ConversationChoicesShown, Bool, [String])] = [
            ("sheet-default", .standard, false, [L10n.activitySheetTitle(), L10n.activitySheetLine(), L10n.activityResetToSettings(), L10n.activitySave()] + Self.labels),
            ("sheet-mixed", mixed, false, [L10n.activityChoiceAlwaysShow(), L10n.activityChoiceAlwaysHide(), L10n.activityChoiceSameHidden()]),
            ("sheet-newer", ConversationChoicesShown(settings: [:], overrides: [:], origin: .newerVersion), false, [L10n.settingsActivityNewerVersion()]),
            ("sheet-failed", mixed, true, [L10n.activitySaveFailed()]),
        ]
        var outputs: [(RenderOutput, [String], String, [TextFitFinding])] = []

        // Act
        for (state, choices, failed, words) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = ConversationActivityModel(choices: choices) { _ in }
                if failed {
                    model.choose(.alwaysHide, for: .unsupported)
                    model.failed()
                }
                let window = FormsRenderFixtures.sheetWindow(FormHosting.activityLines(model) {})
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                window.setContentSize(window.contentView?.fittingSize ?? .zero)
                let output = try Self.render(window, surface: "s13-activity-sheet", state: state, appearance: appearance, into: folder)
                outputs.append((output, words, state, TextFitAudit.findings(in: window)))
                window.close()
            }
        }

        // Assert
        for (output, words, state, findings) in outputs {
            let texts = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
            for word in words {
                #expect(RenderedText.contains(word, in: texts), "\(state): \(word) not drawn")
            }
            #expect(findings.filter(\.blocksWhateverTheWords).isEmpty, "\(state): \(findings)")
        }
    }

    /// Settings' checkbox titles.
    static let settingsTitles = ActivityLineKind.allCases.map(ActivityLineCopy.settingsTitle)
    /// The sheet's labels.
    static let labels = ActivityLineKind.allCases.map(ActivityLineCopy.label)

    /// A render window holding `controller` at its fitting size.
    static func window(_ controller: NSViewController, appearance: FabricTestHarness.DesignAppearance) -> NSWindow {
        let window = FormsRenderFixtures.sheetWindow(controller)
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        window.setContentSize(controller.view.fittingSize)
        return window
    }

    /// Renders `window` as `state` of `surface`, at its size.
    static func render(_ window: NSWindow, surface: String, state: String, appearance: FabricTestHarness.DesignAppearance, into folder: RenderRunFolder) throws -> RenderOutput {
        let size = window.contentView?.fittingSize ?? .zero
        let key = try RenderKey(
            surface: surface, state: state, appearance: appearance, size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
        return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
    }
}
