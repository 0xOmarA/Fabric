import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The account pane's lines in the composed app (audit once-and-order-2, G5-1 and G5-2): a failed write's line stays
/// under its row until a write of that row succeeds, whatever other row ends after it, and a password change's result
/// lands on its own sheet, or under Change Password… once that sheet was closed, never reopening it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountPaneLinesCompositionTests {
    /// Where every profile write goes.
    private static let profile = "/_matrix/client/v3/profile/"
    /// Where a password change goes.
    private static let password = "/_matrix/client/v3/account/password"

    /// The name write fails, then a time-zone write succeeds after it: the name's line stays, the field still shows the
    /// stored name; a later name write that succeeds clears it.
    @Test func aFailedWritesLineStaysUntilItsOwnRowSucceeds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in SettingsOpenersCompositionTests.answerLegacyFacts(scene) }
        let transport = open.scene.transport
        transport.answer(.put, pathPrefix: Self.profile, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        _ = await open.scene.rest()
        let stored = form.facts.displayName
        form.perform(.setName("Ava Chen"))
        await open.scene.settle { form.facts.failure(of: .name) != nil }
        let namePath = try #require(transport.paths(.put, prefix: Self.profile).first)
        transport.answer(.put, namePath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        transport.answer(.put, pathPrefix: Self.profile, status: 200, body: "{}")

        // Act
        form.perform(.shareTimeZone(true))
        await open.scene.settle { transport.paths(.put, prefix: Self.profile).count == 2 }
        _ = await open.scene.rest()
        let afterTheOtherRow = form.facts
        transport.answer(.put, namePath, status: 200, body: "{}")
        form.perform(.setName("Ava Chen"))
        await open.scene.settle { transport.paths(.put, prefix: Self.profile).count == 3 }
        _ = await open.scene.rest()
        let afterItsOwnRow = form.facts
        await open.close()

        // Assert
        #expect(afterTheOtherRow.failure(of: .name)?.sentence.hasPrefix(AccountFormCopy.nameFailed) == true)
        #expect(afterTheOtherRow.failure(of: .timeZone) == nil)
        #expect(afterTheOtherRow.displayName == stored)
        #expect(afterItsOwnRow.failure(of: .name) == nil)
    }

    /// Where the person goes after sending a password change and closing its sheet.
    enum AfterClosing: CaseIterable, CustomTestStringConvertible {
        /// The sheet stays closed.
        case staysClosed
        /// Change Password… is pressed again while the change is still being sent.
        case opensChangePasswordAgain

        var testDescription: String {
            switch self {
            case .staysClosed: "the sheet stays closed"
            case .opensChangePasswordAgain: "Change Password… pressed again"
            }
        }
    }

    /// The person sends a change, closes the sheet while the server has not answered, and either leaves it closed or
    /// presses Change Password… again. Closed, the change's result never reopens the sheet: it is said under Change
    /// Password…. Pressed again, the button shows the change still sending, never fields a later result would replace,
    /// and the result lands there.
    @Test(arguments: AfterClosing.allCases)
    func aPasswordChangesResultLandsOnItsOwnSheetOrUnderTheButton(after closing: AfterClosing) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in SettingsOpenersCompositionTests.answerLegacyFacts(scene) }
        let transport = open.scene.transport
        transport.hold(.post, Self.password)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        _ = await open.scene.rest()
        form.perform(.changePassword)
        form.perform(.submitPassword(current: "old horse battery", new: "Correct-horse-9-battery", signOutOthers: false))
        await open.scene.settle { transport.paths(.post, prefix: Self.password).count == 1 }
        form.perform(.closePasswordSheet)
        if closing == .opensChangePasswordAgain {
            form.perform(.changePassword)
        }
        let whileSending = form.passwordSheet

        // Act
        transport.answerOnce(.post, Self.password, status: 200, body: "{}")
        await open.scene.settle { form.passwordSheet == .changed || form.facts.passwordLine != nil }
        _ = await open.scene.rest()
        let sheet = form.passwordSheet
        let line = form.facts.passwordLine
        await open.close()

        // Assert
        switch closing {
        case .staysClosed:
            #expect(whileSending == nil)
            #expect(sheet == nil)
            #expect(line == .changed)
        case .opensChangePasswordAgain:
            #expect(whileSending == .sending)
            #expect(sheet == .changed)
            #expect(line == nil)
        }
    }
}
