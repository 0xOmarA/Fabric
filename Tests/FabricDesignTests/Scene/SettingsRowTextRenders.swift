import AppKit
import FabricComponents
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// Checks the production permissions and cache actions against the standard Settings measure.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsRowTextRenders {
    /// Permission and cache actions stay beside their own status at the standard width.
    @Test func permissionAndCacheActionsStayBesideTheirStatus() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let account = StoragePanePressTests.ava
        let facts = SettingsMachineFacts(cameras: [], camera: .notAllowed, microphone: .notAllowed, mediaCache: .measured(2048))
        let model = SettingsLocalModel(values: .standard, facts: facts, actions: .inert)
        var samples: [(RenderOutput, String, String)] = []

        // Act
        for appearance in RenderSet.a.appearances {
            let calls = SettingsPressWindow(account: account, pane: .calls) { _ in SettingsPaneViews.calls(model) }
            defer { calls.close() }
            let callPicture = try render(calls.window, state: "permission-actions", appearance: appearance, into: folder)
            for permission in [CapturePrivacyPane.camera, .microphone] {
                samples.append((callPicture, LocalPaneCopy.permission(permission, .notAllowed), LocalPaneCopy.privacyAction(permission)))
            }
            let messages = SettingsPressWindow(account: account, pane: .messagesAndMedia) {
                SettingsPaneViews.messagesAndMedia(model, activity: .notOffered, settings: $0)
            }
            defer { messages.close() }
            let cachePicture = try render(messages.window, state: "cache-action", appearance: appearance, into: folder)
            samples.append((cachePicture, LocalPaneCopy.mediaCache(facts.mediaCache), LocalPaneCopy.clearMediaCache))
        }

        // Assert
        #expect(samples.count == 6)
        for (output, status, operation) in samples {
            let words = output.sidecar.drawnText
            let matchingLine = words.first { $0.text == status }
            let line = try #require(matchingLine)
            let closest = words.filter { $0.text == operation && $0.role == "AXButton" }.min {
                abs($0.frame.y - line.frame.y) < abs($1.frame.y - line.frame.y)
            }
            let button = try #require(closest)
            #expect(abs(button.frame.y - line.frame.y) < 14)
            #expect(button.frame.x >= 500)
            #expect(button.frame.x > line.frame.x + line.frame.width)
        }
    }

    /// Captures the mounted form at its current width.
    private func render(
        _ window: NSWindow, state: String, appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard,
        into folder: RenderRunFolder
    ) throws -> RenderOutput {
        let size = window.frame.size
        let key = try RenderKey(surface: "c-settings-row-text", state: state, appearance: appearance, contrast: contrast,
                                size: DesignSize(width: Int(size.width), height: Int(size.height)))
        return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
    }
}
