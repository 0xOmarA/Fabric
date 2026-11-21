import AppKit
import FabricComponents
import Testing

/// The Settings rail mounts its content at the measured inset and exposes one accessible element per row.
@MainActor
struct SettingsNavigationRailGalleryTests {
    /// The first row keeps its spacing, and a transparent accessibility element leaves the pointer path to that row.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsRailKeepsItsNativeScrollAndRowReading(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let dark = native.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let table = AppKitSettingsNavigationTable(frame: .zero)
        let scroll = table.makeScrollView()
        let specimen = RailRows(ink: dark ? .white : .black)
        table.dataSource = specimen
        table.delegate = specimen
        table.rowHeight = SettingsRowPlate.Variant.navigationHeight
        let width = AppKitSettingsNavigationTable.railWidth
        let measure = CGSize(width: width, height: 126)
        let pressed = SettingsNavigationElement(frame: CGRect(x: 0, y: 0, width: width, height: 32))

        // Act
        pressed.row = specimen
        let mounted = try #require(ComponentGallery.bitmap(size: measure, appearance: appearance) { _ in
            let root = NSView(frame: CGRect(origin: .zero, size: measure))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor(white: dark ? 0.12 : 0.98, alpha: 1).cgColor
            scroll.frame = root.bounds
            root.addSubview(scroll)
            table.reloadData()
            return root
        })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = mounted.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-rail-\(appearance).png"))
        }
        let accepted = pressed.accessibilityPerformPress()

        // Assert
        #expect(mounted.pixelsWide == Int(width) * 2)
        #expect(scroll.contentInsets.top == 14)
        #expect(scroll.scrollerStyle == .overlay && table.headerView == nil)
        #expect(pressed.isAccessibilityElement() && pressed.accessibilityRole() == .cell)
        #expect(pressed.accessibilityLabel() == specimen.spoken)
        #expect(pressed.hitTest(CGPoint(x: 10, y: 10)) == nil)
        #expect(accepted && specimen.pressCount == 1)
    }

    /// The row choices and selection actions a Settings model supplies.
    private final class RailRows: NSObject, NSTableViewDelegate, NSTableViewDataSource, SettingsNavigationReadingDelegate {
        /// The frame's simple label role in this fixture.
        private let ink: NSColor
        /// The wanted owner input, in visible row order.
        private let titles = ["Account", "Notifications", "Appearance", "Privacy & security"]
        /// The first row's combined label.
        let spoken = "Account @member:example.org"
        /// The frame exposes a normal choice row.
        let reading = SettingsNavigationReading.choice
        /// Whether the fixture reports the first row selected.
        let isSelected = false
        /// Presses dispatched by the transparent element.
        private(set) var pressCount = 0

        /// Uses the selected gallery appearance's label colour.
        init(ink: NSColor) { self.ink = ink }

        /// Counts a dispatched press without changing the fixture.
        func press() -> Bool {
            pressCount += 1
            return true
        }

        /// Returns the available fixture rows.
        func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

        /// Uses the same kit content as the app's Settings rail.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let names = ["person.crop.circle", "bell", "sun.max", "lock"]
            let image = NSImage(systemSymbolName: names[row], accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: AppKitSettingsNavigationCell.symbolSize, weight: .regular))
            return AppKitSettingsNavigationCell(.pane(titles[row], symbol: image, badge: nil), attributes: { [ink] _, _, _ in
                [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink]
            }, tileColour: { _ in .clear })
        }
    }
}
