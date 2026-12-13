import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// Room settings leave the editor and its section-specific draft in place until a submitted save succeeds.
@MainActor
struct RoomEditResultPlacementTests {
    @Test(arguments: [SettingsEditSheet.Kind.name, .topic])
    func returnSavesOnlyAChangedTextField(kind: SettingsEditSheet.Kind) async throws {
        // Arrange
        let room = try RoomId("!edit:example.org")
        let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let requests = Mutex<[RoomSettingChange]>([])
        var script = ScriptedRoomGateways.Script()
        script.setting = { value in
            requests.withLock { $0.append(value) }
            return .applied
        }
        let model = RoomSettingsModel(room: room, settings: current, editor: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let editor = SettingsEditSheet(model: model, kind: kind)
        let window = DirectoryPointerTests.window(for: editor)
        defer { window.close() }
        DirectoryPointerTests.apply(editor, in: window)
        let box = try #require(DirectoryPointerTests.views(of: FormTextBox.self, in: editor.view).first)
        let text = kind == .name ? "Studio" : "A place for this week’s work, pending questions for the review and the gallery opening dates."
        let originalHeight = box.bounds.height
        let line = try #require(box.field.font).pointSize
        let key = #selector(NSResponder.insertNewline(_:))

        // Act
        let field = NSTextView()
        _ = box.control(box.field, textView: field, doCommandBy: key)
        let unchanged = requests.withLock { $0 }
        box.text = text
        box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box.field))
        DirectoryPointerTests.apply(editor, in: window)
        let typedHeight = box.bounds.height
        let handled = box.control(box.field, textView: field, doCommandBy: key)
        await model.settled()

        // Assert
        #expect(unchanged.isEmpty)
        #expect(handled)
        #expect(typedHeight == originalHeight)
        if kind == .topic {
            #expect(box.field.cell?.wraps == true)
            #expect(typedHeight >= 4 * line)
        }
        let result: RoomSettingChange = kind == .name ? .name(text) : .topic(text)
        #expect(requests.withLock { $0 } == [result])
    }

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
        let initialWidth = try #require(editor.sheet).fittingSize.width
        let expectedSize: SheetShellSize = switch kind {
        case .name, .history: .compact
        case .topic, .joinRule: .standard
        }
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
        let failedWidth = failedForm.fittingSize.width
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
        #expect(initialWidth == expectedSize.width)
        #expect(failedWidth == initialWidth)
        #expect(requests.withLock { $0 } == [expected, expected])
        #expect(parent.editSheet == nil)
    }
}
