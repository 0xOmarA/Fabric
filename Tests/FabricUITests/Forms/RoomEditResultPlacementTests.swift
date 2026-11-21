import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// Room settings leave the editor and its section-specific draft in place until a submitted save succeeds.
@MainActor
struct RoomEditResultPlacementTests {
    /// Each edit has one result above Save Changes and retries the same change without warning the parent card.
    @Test(arguments: [SettingsEditSheet.Kind.name, .topic, .joinRule, .history])
    func aRefusedWriteKeepsItsEditorAndOneRetry(kind: SettingsEditSheet.Kind) async throws {
        // Arrange
        let room = try RoomId("!edit:example.org")
        let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let release = Gate()
        let requests = Mutex<[RoomSettingChange]>([])
        var script = ScriptedRoomGateways.Script()
        script.setting = { value in
            let isFirst = requests.withLock { calls in
                calls.append(value)
                return calls.count == 1
            }
            if isFirst {
                await release.wait()
                return .failed(.connection(.offline))
            }
            return .applied
        }
        let model = RoomSettingsModel(room: room, settings: current, editor: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let parent = RoomSettingsTabController(model: model)
        let parentWindow = DirectoryPointerTests.window(for: parent)
        let expected: RoomSettingChange
        let edit: RoomSettings
        switch kind {
        case .name:
            parent.editName()
            expected = .name("Travel")
            edit = current.with(name: "Travel")
        case .topic:
            parent.editTopic()
            expected = .topic("Monthly")
            edit = current.with(topic: "Monthly")
        case .joinRule:
            parent.editJoinRule()
            expected = .joinRule(.publicRoom)
            edit = current.with(joinRule: .publicRoom)
        case .history:
            parent.editHistory()
            expected = .history(.joined)
            edit = current.with(history: .joined)
        }
        let editor = try #require(parent.editSheet as? SettingsEditSheet)
        let window = DirectoryPointerTests.window(for: editor)
        defer {
            release.open()
            window.close()
            parentWindow.close()
        }
        editor.prefill(edit)
        let save = try #require(editor.sheet?.buttons.last)

        // Act
        save.performClick(nil)
        DirectoryPointerTests.apply(editor, in: window)
        let held = parent.editSheet === editor
        let disabled = editor.sheet?.buttons.last?.isEnabled == false
        release.open()
        await model.settled()
        DirectoryPointerTests.apply(parent, in: parentWindow)
        DirectoryPointerTests.apply(editor, in: window)
        let failedForm = try #require(editor.sheet)
        let notice = try #require(failedForm.notice as? FormWeatherLine)
        let retry = try #require(notice.button)
        let lowerAction = try #require(failedForm.buttons.last)
        let noticeInSheet = notice.convert(notice.bounds, to: failedForm)
        let actionInSheet = lowerAction.convert(lowerAction.bounds, to: failedForm)
        let retained = parent.editSheet === editor && editor.draft == edit
        let parentNotices = DirectoryPointerTests.views(of: FormWeatherLine.self, in: parent.view)
        retry.performClick(nil)
        await model.settled()
        DirectoryPointerTests.apply(editor, in: window)

        // Assert
        #expect(held && disabled)
        #expect(retained && parentNotices.isEmpty)
        #expect(retry.title == FormsCopy.tryAgain)
        #expect(failedForm.isFlipped ? noticeInSheet.maxY < actionInSheet.minY : actionInSheet.maxY < noticeInSheet.minY)
        #expect(failedForm.fittingSize.width == (kind == .joinRule ? 520 : 420))
        #expect(requests.withLock { $0 } == [expected, expected])
        #expect(parent.editSheet == nil)
    }
}
