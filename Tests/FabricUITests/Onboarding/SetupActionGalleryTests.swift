import AppKit
import FabricAPI
import FabricComponents
import FabricPresentation
import FabricUI
import Testing

/// The setup page preserves its native actions across a same-title redraw.
@MainActor
struct SetupActionGalleryTests {
    /// Catches replacement of a native primary, method or quiet action during the wait and retry states.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func samePageKeepsItsNativeActions(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let primary = SetupFooterButton("Continue", action: .submitServer)
        let quiet = SetupFooterButton("Cancel", action: .cancel)
        let method = SetupMethod("Use another device", action: .signInWithAnotherDevice)
        let page = SetupPage(layout: .step, header: .none, title: "Sign in", parts: [.method(method)], footer: SetupFooter(leading: quiet, trailing: primary))
        let busy = SetupPage(
            layout: .step, header: .none, title: page.title, parts: page.parts + [.notice(.status("Looking up example.org…"))],
            footer: SetupFooter(leading: quiet, trailing: primary.running()), isBusy: true)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(DisplayOptions(motion: .reduced)))
        view.contrast = appearance.increasedContrast ? .increased : .standard
        let firstPrimary = try #require(view.trailingButton)
        let firstQuiet = try #require(view.leadingButton)
        let firstMethod = try #require(view.column.subviews.compactMap { $0 as? SetupMethodButton }.first)

        // Act
        view.show(busy)
        let waiting = render(view, appearance: appearance)
        let running = firstPrimary.activity
        let unavailable = !firstMethod.isEnabled
        let sameWhileBusy = view.trailingButton === firstPrimary && view.leadingButton === firstQuiet && firstMethod.isDescendant(of: view.column)
        view.show(page)
        let idle = render(view, appearance: appearance)

        // Assert
        #expect(waiting != nil && idle != nil)
        #expect(sameWhileBusy && unavailable && running == .running)
        #expect(view.trailingButton === firstPrimary && firstPrimary.frame.height == 44)
        #expect(view.leadingButton === firstQuiet && view.column.subviews.contains { $0 === firstQuiet.plateView })
        #expect(view.keyViewOrder.contains { $0 === firstMethod } && firstMethod.isEnabled)
        #expect(firstPrimary.activity == .idle)
    }

    /// Removing the focused method transfers focus to the next available action.
    @Test func removedMethodHandsFocusToItsReplacement() throws {
        // Arrange
        let method = SetupMethod("Use another device", action: .signInWithAnotherDevice)
        let replacement = SetupMethod("Use a recovery key", action: .verifyWithRecoveryKey)
        let footer = SetupFooter(leading: SetupFooterButton("Cancel", action: .cancel))
        let page = SetupPage(header: .none, title: "Verify this Mac", parts: [.method(method), .method(replacement)], footer: footer)
        let changed = SetupPage(header: .none, title: page.title, parts: [.method(replacement)], footer: footer)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        view.keyboardNavigation = { true }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.frame.size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let methods = view.keyViewOrder.compactMap { $0 as? SetupMethodButton }
        let focused = try #require(methods.first)
        let next = try #require(methods.last)

        // Act
        let focusedBefore = window.makeFirstResponder(focused)
        view.show(changed)
        view.layoutSubtreeIfNeeded()

        // Assert
        #expect(focusedBefore)
        #expect(!focused.isDescendant(of: view))
        #expect(next.isDescendant(of: view.column))
        #expect(window.firstResponder === next)
    }

    /// A real password refusal restores Continue on the same native button that displayed progress.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func passwordRetryRestoresContinue(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let server = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        var context = SetupContext(serverName: "example.org", values: [.account: "noor"])
        context.retry = .signInWithPassword
        let ready = SetupPages.page(for: .choosing(server, nil), context: context)
        let checking = SetupPages.page(for: .working(server, .password), context: context)
        let refused = SetupPages.page(for: .choosing(server, .wrongCredentials), context: context)
        let options = DisplayOptions(contrast: appearance.increasedContrast ? .increased : .standard, motion: .reduced)
        let view = SetupPageView(page: ready, appIcon: nil, options: .fixed(options))
        let button = try #require(view.trailingButton)
        let field = try #require(view.field(.password))

        // Act
        let readyImage = try #require(render(view, appearance: appearance))
        view.show(checking)
        let checkingImage = try #require(render(view, appearance: appearance))
        let progress = button.spinner != nil && button.attributedTitle.string.isEmpty
        view.show(refused)
        let refusedImage = try #require(render(view, appearance: appearance))
        let retryTitle = button.attributedTitle.string
        try SetupGalleryImage.write(readyImage, named: "password-ready-\(appearance)")
        try SetupGalleryImage.write(checkingImage, named: "password-checking-\(appearance)")
        try SetupGalleryImage.write(refusedImage, named: "password-refused-\(appearance)")

        // Assert
        #expect(progress)
        #expect(view.trailingButton === button && view.field(.password) === field)
        #expect(button.isEnabled && button.spinner == nil)
        #expect(retryTitle == SetupCopy.continueButton)
        #expect(view.page.notice?.isRefusalOfInput == true)
    }

    /// The method and choice keep their native frames while their enabled and selected faces change.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func methodAndChoiceGallery(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let method = SetupMethod("Use another device", image: .symbol(.qrcode), action: .signInWithAnotherDevice)
        let title = "Sign out of your other devices"
        let ready = SetupPage(header: .none, title: "Sign in", parts: [.method(method), .checkbox(SetupCheckbox(title, isOn: false))], footer: .empty)
        let held = SetupPage(header: .none, title: ready.title, parts: [.method(method), .checkbox(SetupCheckbox(title, isOn: true))], footer: .empty, isBusy: true)
        let contrast: ContrastSetting = appearance.increasedContrast ? .increased : .standard
        let options = DisplayOptions(contrast: contrast, motion: .reduced)
        let view = SetupPageView(page: ready, appIcon: nil, options: .fixed(options))
        let action = try #require(view.column.subviews.compactMap { $0 as? SetupMethodButton }.first)
        let choice = try #require(view.column.subviews.compactMap { $0 as? SetupCheckboxButton }.first)

        // Act
        let idle = try #require(render(view, appearance: appearance))
        let readyFrames = [action.frame, choice.frame]
        action.pointerHoverChanged(true)
        choice.state = .on
        let selected = try #require(render(view, appearance: appearance))
        view.show(held)
        let disabled = try #require(render(view, appearance: appearance))
        let heldChoice = try #require(view.column.subviews.compactMap { $0 as? SetupCheckboxButton }.first)
        try SetupGalleryImage.write(idle, named: "method-and-choice-ready-\(appearance)")
        try SetupGalleryImage.write(selected, named: "method-hover-choice-selected-\(appearance)")
        try SetupGalleryImage.write(disabled, named: "method-and-choice-disabled-\(appearance)")

        // Assert
        #expect(readyFrames == [action.frame, heldChoice.frame])
        #expect(action.title == method.title && !action.isEnabled)
        #expect(heldChoice.state == .on && !heldChoice.isEnabled)
    }

    /// Renders the same view with its original controls still attached.
    private func render(_ view: SetupPageView, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        ComponentGallery.bitmap(size: CGSize(width: 760, height: 480), appearance: appearance) { _ in view }
    }
}
