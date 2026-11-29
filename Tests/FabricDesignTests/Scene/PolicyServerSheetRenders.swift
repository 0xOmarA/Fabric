import AppKit
import FabricStrings
import FabricTestHarness
import FabricUI
import Foundation
import Testing

extension SettingsSheetRenders {
    /// Set Policy Server (C-209: the sheet had no render), light and dark, as its check answers a typed name: checking;
    /// the server's key offered, with the line and Use Server; who must join first; the server unreachable; the room's
    /// members unread; and no policy server offered. Each render reads the words under the field, and only the offered
    /// key shows Use Server.
    @Test func policyServerSheetRendersEachAnswer() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "policy-server")
        let key = "l8Hft5qXKn1vfHrg3p4+W8gELQVo8N13JkluMfmn2sQ"
        let cases: [(state: String, typed: String, answer: PolicyServerCheck?, words: [String], offersUse: Bool)] = [
            ("policy-checking", "policy.example.org", nil, [L10n.roomAdminPolicyChecking(server: "policy.example.org")], false),
            ("policy-offered", "policy.example.org", .offered(server: "policy.example.org", key: key), [key], true),
            ("policy-needs-member", "policy.example.org", .needsMember(server: "policy.example.org"), [], false),
            ("policy-unreachable", "far.example.org", .unreachable(server: "far.example.org"), [L10n.roomAdminPolicyUnreachable(server: "far.example.org")], false),
            ("policy-members-unread", "policy.example.org", .membersUnread, [L10n.roomAdminPolicyMembersUnread()], false),
            ("policy-not-offered", "none.example.org", .notOffered(server: "none.example.org"), [L10n.roomAdminPolicyNotOffered(server: "none.example.org")], false),
        ]
        var outputs: [(state: String, words: [String], expected: [String], offersUse: Bool, expectedUse: Bool, shown: [String])] = []

        // Act
        for entry in cases {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let held = HeldReportCalls()
                let sheet = PolicyServerSheet()
                sheet.check = { _ in
                    guard let answer = entry.answer else {
                        await held.hold()
                        return .waiting
                    }
                    return answer
                }
                let window = FormsRenderFixtures.sheetWindow(sheet)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                sheet.type(entry.typed)
                if entry.answer == nil {
                    await held.arrival()
                } else {
                    await sheet.checked()
                }
                window.setContentSize(sheet.view.fittingSize)
                sheet.view.layoutSubtreeIfNeeded()
                let size = sheet.view.fittingSize
                let renderKey = try RenderKey(
                    surface: "s24-sheets", state: entry.state, appearance: appearance,
                    size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
                let output = try WindowRenderer.render(window, RenderRequest(key: renderKey), into: folder)
                let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
                outputs.append((entry.state, words, entry.words, sheet.offersUse, entry.offersUse, sheet.resultWords))
                window.close()
                await held.release()
                await sheet.checked()
            }
        }

        // Assert
        #expect(outputs.count == cases.count * 2)
        for output in outputs {
            #expect(output.offersUse == output.expectedUse, "\(output.state)")
            #expect(!output.shown.isEmpty, "\(output.state) shows nothing under the field")
            for word in output.expected {
                #expect(RenderedText.contains(word, in: output.words), "\(output.state): \(word) in \(output.words)")
            }
        }
    }
}
