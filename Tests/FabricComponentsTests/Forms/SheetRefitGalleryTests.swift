import AppKit
import FabricComponents
import Observation
import SwiftUI
import Testing

/// An attached Settings sheet follows its form when fields appear or go, so its title and actions stay inside it.
@MainActor
struct SheetRefitGalleryTests {
    /// Fields or a refusal line appearing grow the attached window to the form; their going shrinks it back, for a
    /// fitted form (Change Password) and a bounded review (Set Up Recovery) alike.
    @Test(arguments: [SheetBodyFit.fitted, .settingsReview])
    func anAttachedSheetFollowsItsFields(fit: SheetBodyFit) async throws {
        // Arrange
        let model = Choice()
        let host = NSHostingView(rootView: Sample(choice: model, fit: fit))
        // A SwiftUI `.sheet` keeps its presented size after it appears; the plain host must not resize the window either.
        host.sizingOptions = []
        let start = Self.measure(model, fit: fit)
        let parent = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let sheet = NSWindow(contentRect: CGRect(origin: .zero, size: start), styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        sheet.contentView = host
        parent.beginSheet(sheet, completionHandler: nil)
        defer {
            parent.endSheet(sheet)
            sheet.close()
            parent.close()
        }
        await Self.settle(host)
        let attached = sheet.sheetParent === parent

        // Act
        model.passphrase = true
        await Self.settle(host)
        let grown = (fit: Self.measure(model, fit: fit).height, window: Self.contentHeight(of: sheet))
        model.passphrase = false
        await Self.settle(host)
        let shrunk = (fit: Self.measure(model, fit: fit).height, window: Self.contentHeight(of: sheet))

        // Assert
        #expect(attached)
        #expect(grown.fit > start.height + 40)
        #expect(abs(grown.window - grown.fit) < 1)
        #expect(abs(shrunk.fit - start.height) < 1)
        #expect(abs(shrunk.window - shrunk.fit) < 1)
    }

    /// The form's own fitted size for `choice`, measured apart from the attached host.
    private static func measure(_ choice: Choice, fit: SheetBodyFit) -> CGSize {
        NSHostingView(rootView: Sample(choice: choice, fit: fit)).fittingSize
    }

    /// The height of `window`'s content area.
    private static func contentHeight(of window: NSWindow) -> CGFloat {
        window.contentRect(forFrameRect: window.frame).height
    }

    /// Lays out `host` and lets the main queue run the deferred fit.
    private static func settle(_ host: NSView) async {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// The method chosen in the sample.
    @Observable final class Choice {
        /// Whether the two passphrase fields show.
        var passphrase = false
    }

    /// Set Up Recovery's shell with the method's fields.
    private struct Sample: View {
        /// The chosen method.
        let choice: Choice
        /// How the body fits.
        let fit: SheetBodyFit

        /// The sheet.
        var body: some View {
            SheetShell("Set Up Recovery", size: .standard, surface: Color(nsColor: .windowBackgroundColor), bodyFit: fit) {
                Text("Set Up Recovery").font(.title2.bold())
            } close: {
                Button("×") {}.frame(width: 28, height: 28)
            } content: {
                Text("Make a recovery key for me")
                Text("Use a passphrase")
                if choice.passphrase {
                    SecureField("Passphrase", text: .constant("example words")).textFieldStyle(.roundedBorder)
                    SecureField("Repeat passphrase", text: .constant("example word")).textFieldStyle(.roundedBorder)
                    Text("The passphrases don’t match.").foregroundStyle(.secondary)
                }
            } footer: {
                Button("Cancel") {}
                Button("Continue") {}
            }
        }
    }
}
