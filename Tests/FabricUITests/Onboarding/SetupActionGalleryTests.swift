import AppKit
import FabricComponents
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

    /// Renders the same view with its original controls still attached.
    private func render(_ view: SetupPageView, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        ComponentGallery.bitmap(size: CGSize(width: 760, height: 480), appearance: appearance) { _ in view }
    }
}
