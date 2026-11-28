import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestTime
import Testing
@testable import FabricAccount
@testable import FabricUI

/// The authentication sheet names the account and purpose without sending an authentication request.
@MainActor
struct SetupAccountIdentityGalleryTests {
    /// Changing the account ID changes each visible sign-in reassurance without altering the password form.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func reauthenticationNamesTheAccountThroughChecking(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let server = SetupServer(name: "example.org")
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password), LoginFlow(type: .sso)]))
        let accounts = ["@noor:example.org", "@\(String(repeating: "sam", count: 30)):example.org"]
        let fixtures: [(ReauthState, ReauthAttempt?)] = [
            (.choosing(nil), nil), (.working, .browser), (.working, .password),
            (.checking(.finishing), .browser), (.choosing(.signIn(.wrongCredentials)), nil),
        ]

        // Act
        let pages = accounts.flatMap { account in
            fixtures.map { state, attempt in
                SetupReauthPages.page(state, options: options, server: server, context: SetupContext(), attempt: attempt, account: account)
            }
        }
        let rendered = pages.map { page in snapshot(page, appearance: appearance, expectsUncappedBody: true) }

        // Assert
        #expect(rendered.allSatisfy { $0 })
        for (account, pagesForAccount) in zip(accounts, [pages.prefix(fixtures.count), pages.suffix(fixtures.count)]) {
            #expect(pagesForAccount.allSatisfy { $0.body?.words.contains(account) == true })
            #expect(pagesForAccount.allSatisfy { $0.fields.map(\.id) == [.password] })
        }
        #expect(pages.first?.body != pages.last?.body)
    }

    /// Every operation's password prompt names the account and what it is for, the destructive one and a routine one
    /// alike, and both keep the same field and footer (C-174).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func deactivationPasswordNamesTheAccountAndOperation(_ appearance: ComponentGalleryAppearance) async throws {
        // Arrange
        let account = "@noor:example.org"
        let request = UIAStageRequest(session: nil, step: .collectPassword(.user(account)), previousAttempt: .none)
        let form = SetupStageForm.sheet(SetupServer(name: "example.org"))

        // Act
        let destructivePage = await stagePage(request, form: form, flow: .deactivateAccount)
        let routinePage = await stagePage(request, form: form, flow: .signOutDevices)
        let deactivation = try #require(destructivePage)
        let routine = try #require(routinePage)
        let pixels = snapshot(deactivation, appearance: appearance, expectsUncappedBody: true)

        // Assert
        #expect(pixels)
        #expect(deactivation.body?.words == "Enter the password for @noor:example.org to deactivate it.")
        #expect(routine.body?.words == "Enter the password for @noor:example.org to sign out the devices you chose.")
        #expect(deactivation.fields == routine.fields && deactivation.footer == routine.footer)
    }

    /// Asks the same driver the production sheet uses, through an exchange that can perform no server action.
    private func stagePage(_ request: UIAStageRequest, form: SetupStageForm, flow: StageFlow) async -> SetupPage? {
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let driver = SetupStageDriver(model: model, form: form, region: nil, open: { _ in })
        let ask: @MainActor () async -> Void = {
            _ = await model.responder(for: flow).respond(to: request)
        }
        activity.root("test.stageIdentity", operation: ask)
        await activity.quiescent()
        let page = driver.page(for: model.state)
        model.cancel()
        await activity.quiescent()
        return page
    }

    /// The page never mounts an NSWindow or its secure field editor.
    private func snapshot(_ page: SetupPage, appearance: ComponentGalleryAppearance, expectsUncappedBody: Bool = false) -> Bool {
        autoreleasepool {
            let options = DisplayOptions(contrast: appearance.increasedContrast ? .increased : .standard, motion: .reduced)
            let view = SetupPageView(page: page, appIcon: nil, options: .fixed(options))
            let bitmap = ComponentGallery.bitmap(size: CGSize(width: 520, height: 700), appearance: appearance) { _ in view }
            let reassurance = view.column.subviews.compactMap { $0 as? SetupLabel }.first { $0.stringValue == page.body?.words }
            return bitmap != nil && (!expectsUncappedBody || reassurance?.maximumNumberOfLines == 0)
        }
    }
}
