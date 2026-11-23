import AppKit
import FabricComponents
import Testing

/// Checks the fixed window and in-window form layouts without ordering a window onscreen.
@MainActor
@Suite(.serialized)
struct SetupHostGalleryTests {
    /// The sign-in window has the measured page space and lets the title bar and VoiceOver use the page title.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func windowHasNativeChromeAndPageSize(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let title = "Sign in"
        let page = NSView()
        let size = CGSize(width: 1280, height: 800)

        // Act
        let window = SetupWindowChrome.window(for: page, title: title, size: size)
        window.appearance = NSAppearance(named: appearance.appearance)
        defer { window.close() }

        // Assert
        #expect(window.contentView === page && page.frame.size == size)
        #expect(window.title == title && window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent && !window.styleMask.contains(.resizable))
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled != true)
        #expect(window.toolbar == nil)
    }

    /// The embedded form uses the whole host, and a sheet sizes its page without adding title bar height.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func hostFillsItsContainerAndMeasuresSheet(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let container = SetupPageHost.container()
        let page = NSView()
        let controller = NSViewController()

        // Act
        SetupPageHost.install(page, in: controller)
        container.addSubview(page)
        let rendered = try #require(ComponentGallery.bitmap(size: CGSize(width: 760, height: 490), appearance: appearance) { _ in
            container
        })
        SetupPageHost.fill(page, in: container)
        let filled = page.frame
        let sheet = SetupPageHost.sheetSize(for: page, width: SetupPageMetrics.authenticationSheetWidth, measuringAt: 800) { 433.25 }

        // Assert
        #expect(controller.view === page)
        #expect(rendered.size == CGSize(width: 760, height: 490))
        #expect(filled == CGRect(x: 0, y: 0, width: 760, height: 490))
        #expect(sheet == CGSize(width: 520, height: 434))
    }

    /// A 760 × 480 pt parent keeps its side and bottom edges visible around Add Account.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func addAccountFitsInsideItsParent(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let parent = CGSize(width: 760, height: 480)
        let page = SetupPageHost.container()

        // Act
        let size = SetupPageHost.addAccountSize(in: parent, width: 520)
        let bitmap = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in page }

        // Assert
        #expect(bitmap?.size == CGSize(width: 520, height: 448))
        #expect(page.bounds.size == CGSize(width: 520, height: 448))
    }
}
