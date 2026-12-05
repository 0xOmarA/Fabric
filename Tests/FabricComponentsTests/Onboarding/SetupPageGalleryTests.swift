import AppKit
import FabricComponents
import Foundation
import Testing

/// Geometry of sign-in and onboarding pages in each gallery appearance.
@MainActor
struct SetupPageGalleryTests {
    /// Catches drift in the title and field positions when a sign-in page starts to scroll.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func signInKeepsItsHeaderAndTitleAnchors(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let view = SetupPageLayoutView(frame: .zero, arrangement: .centred)
        let header = NSView()
        let title = NSView()
        let field = NSView()
        view.install([row(.header, height: 64, view: header), row(.title, height: 52, view: title), row(.field, height: 46, view: field)])

        // Act
        let wide = render(view, size: CGSize(width: 1280, height: 800), appearance: appearance)
        let wideField = field.frame
        let wideScrolled = view.viewport != nil
        let narrow = render(view, size: CGSize(width: 360, height: 240), appearance: appearance)

        // Assert
        #expect(wide != nil && narrow != nil)
        #expect(!wideScrolled)
        #expect(wideField == CGRect(x: 440, y: 178, width: 400, height: 46))
        #expect(header.frame.midY == 38)
        #expect(title.frame.minY == 94)
        #expect(field.frame == CGRect(x: 20, y: 178, width: 320, height: 46))
        let scroll = try #require(view.viewport)
        #expect(scroll.documentView === view.contentColumn)
        #expect(scroll.scrollerStyle == .overlay)
        #expect(scroll.contentView.bounds.origin == .zero)
        #expect(view.contentColumn.frame.height == 256)
    }

    /// Catches losing the first-run inset, kicker clearance or title anchor when the viewport narrows.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func stepKeepsItsTitleAndFitsTheLeadingInset(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let view = SetupPageLayoutView(frame: .zero, arrangement: .step)
        let kicker = NSView()
        let title = NSView()
        view.install([row(.kicker, height: 14, view: kicker), row(.title, height: 52, view: title)])

        // Act
        let wide = render(view, size: CGSize(width: 1280, height: 800), appearance: appearance)
        let wideTitle = title.frame
        let narrow = render(view, size: CGSize(width: 440, height: 220), appearance: appearance)

        // Assert
        #expect(wide != nil && narrow != nil)
        #expect(wideTitle == CGRect(x: 77, y: 120, width: 660, height: 52))
        #expect(title.frame == CGRect(x: 20, y: 120, width: 400, height: 52))
        #expect(kicker.frame.maxY == 92)
        #expect(view.viewport == nil)
    }

    /// Catches an oversized gap in the account-setup waiting page.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func accountSetupKeepsItsSpinnerNearTheTitle(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let view = SetupPageLayoutView(frame: .zero, arrangement: .centred)
        let title = NSView()
        let spinner = NSView()
        view.install([row(.title, height: 52, view: title), row(.spinner, height: 16, view: spinner)])

        // Act
        let pixels = render(view, size: CGSize(width: 760, height: 480), appearance: appearance)

        // Assert
        #expect(pixels != nil)
        #expect(spinner.frame.minY - title.frame.maxY == 16)
    }

    /// The notice slot stays in place when empty, and expands for a refusal that needs another line.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func reservedNoticeKeepsItsRowAndFitsLongerContent(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let view = SetupPageLayoutView(frame: .zero, arrangement: .step)
        let title = NSTextField(labelWithString: "Enter your recovery key")
        title.font = .boldSystemFont(ofSize: 26)
        let actions = NSButton(title: "Continue", target: nil, action: nil)
        let warning = NSTextField(wrappingLabelWithString: "That key could not verify this Mac. Check the key and try again.")
        let dark = appearance == .dark || appearance == .increasedDark
        view.applySurface(background: dark ? NSColor(white: 0.12, alpha: 1) : .white)
        title.textColor = dark ? .white : .black
        warning.textColor = dark ? .lightGray : .darkGray
        let titleRow = row(.title, height: 52, view: title)
        let actionsRow = row(.buttons, height: 44, view: actions)
        let measure = row(.notice, height: 22, view: NSView())
        let empty = measure.reservingSpace(for: nil)
        let refusal = measure.reservingSpace(for: row(.fieldLine, height: 36, view: warning))
        let size = CGSize(width: 760, height: 480)

        // Act
        view.install([titleRow, empty, actionsRow])
        let ready = try #require(render(view, size: size, appearance: appearance))
        let initialY = actions.frame.minY
        view.install([titleRow, refusal, actionsRow])
        let failed = try #require(render(view, size: size, appearance: appearance))
        try SetupGalleryPNG.write(ready, name: "notice-reserved-\(appearance)")
        try SetupGalleryPNG.write(failed, name: "notice-expanded-\(appearance)")

        // Assert
        #expect(empty.views.isEmpty && empty.height == 22)
        #expect(refusal.kind == .notice)
        #expect(warning.frame.height == 36)
        #expect(actions.frame.minY == initialY + 14)
    }

    /// A centred label for the device-grant gallery.
    private func centredLabel(_ words: String, size: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: words)
        label.font = .systemFont(ofSize: size)
        label.alignment = .center
        return label
    }

    /// A fixed-height row that fills the space given to it by the page.
    private func row(_ kind: SetupRowKind, height: CGFloat, view: NSView) -> SetupRow {
        SetupRow(kind: kind, height: height, views: [view]) { view.frame = $0 }
    }

    /// Renders the page without a window or a field editor.
    private func render(_ view: SetupPageLayoutView, size: CGSize, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        ComponentGallery.bitmap(size: size, appearance: appearance) { current in
            view.appearance = NSAppearance(named: current.appearance)
            view.frame.size = size
            view.layoutRows()
            return view
        }
    }
}
