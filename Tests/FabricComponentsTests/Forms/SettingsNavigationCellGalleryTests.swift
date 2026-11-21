import AppKit
import FabricComponents
import Testing

/// The five visible Settings navigation row contents across window appearances.
@MainActor
struct SettingsNavigationCellGalleryTests {
    /// The inactive selection has matching glyph and label ink, and a held choice uses a distinct neutral face.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsSelectionKeepsItsSymbolAndHeldFace(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let dark = native.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let activeInk = Self.grey(1)
        let quietInk = dark ? Self.grey(0.9) : Self.grey(0.15)
        let restFill = Self.grey(dark ? 0.12 : 0.97)
        let quietFill = Self.grey(dark ? 0.27 : 0.86)
        let activeFill = NSColor(srgbRed: 0.07, green: 0.39, blue: 0.64, alpha: 1)
        let hover = Self.grey(dark ? 0.23 : 0.91)
        let pressed = Self.grey(dark ? 0.35 : 0.82)
        let palette = SettingsRowPlate.Palette(hover: hover, selected: activeFill, inactive: quietFill,
                                               selectedFocus: activeInk, commandHalo: .systemBlue, commandLine: activeInk, pressed: pressed)
        let lock = try #require(Self.symbol("lock", size: AppKitSettingsNavigationCell.symbolSize))
        let plus = try #require(Self.symbol("plus", size: AppKitSettingsNavigationCell.commandSymbolSize))
        let bell = try #require(Self.symbol("bell", size: AppKitSettingsNavigationCell.symbolSize))
        let holding = SettingsRowPlate.State.pick(chosen: false, hovered: true, pressed: true)
        let picture = NSBox()
        picture.boxType = .custom
        picture.fillColor = .systemIndigo
        picture.borderWidth = 0
        picture.titlePosition = .noTitle
        picture.cornerRadius = PersonPictureTokens.radius(side: AppKitSettingsNavigationCell.pictureSide)
        let button = NSButton(title: "Dismiss", target: nil, action: nil)
        button.bezelStyle = .push
        button.controlSize = .small
        let fixtures: [(AppKitSettingsNavigationCell.Content, AppKitSettingsNavigationCell.Selection, SettingsRowPlate.State, CGFloat)] = [
            (.pane("Privacy & security", symbol: lock, badge: nil), .notKey, .selected(active: false, keyboard: false), 32),
            (.pane("Privacy & security", symbol: lock, badge: nil), .key, .selected(active: true, keyboard: true), 32),
            (.pane("Notifications", symbol: bell, badge: nil), .none, holding, 32),
            (.account("Example account", detail: "@name:example.org", titleBreak: .byTruncatingTail,
                      detailBreak: .byTruncatingMiddle, picture: picture), .none, .rest, 32),
            (.command("Add Account…", symbol: plus), .none, .command(hovered: true), 32),
            (.note("Accounts could not be loaded."), .none, .rest, 42),
            (.notice("The other session has signed out.", button: button), .none, .rest, 78),
        ]
        let size = CGSize(width: 221, height: fixtures.reduce(0) { $0 + $1.3 })

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let root = NSView(frame: CGRect(origin: .zero, size: size))
            root.wantsLayer = true
            root.layer?.backgroundColor = restFill.cgColor
            var top = size.height
            for (content, selection, state, height) in fixtures {
                top -= height
                let frame = CGRect(x: 0, y: top, width: size.width, height: height)
                let plate = SettingsRowPlateView(variant: .navigation, state: state, palette: palette)
                plate.frame = frame
                root.addSubview(plate)
                let entry = AppKitSettingsNavigationCell(content, attributes: { _, selection, _ in
                    [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: selection == .key ? activeInk : quietInk]
                }, tileColour: { _ in hover })
                entry.frame = frame
                entry.selection = selection
                if selection == .notKey {
                    for glyph in entry.subviews.compactMap({ $0 as? NSImageView }) {
                        glyph.cell?.backgroundStyle = .emphasized
                    }
                }
                root.addSubview(entry)
            }
            return root
        })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-navigation-\(appearance).png"))
        }
        let image = try #require(bitmap.cgImage)
        let pixels = try #require(image.dataProvider?.data as Data?)
        let stride = image.bytesPerRow
        /// The gallery bitmap is premultiplied sRGB, with fully opaque row plates.
        func red(_ x: Int, _ y: Int) -> CGFloat { CGFloat(pixels[y * stride + x * 4]) / 255 }
        let quietSymbol = (48..<81).contains { x in
            (14..<49).contains { y in abs(red(x, y) - quietInk.redComponent) < 0.08 }
        }
        let activeSymbol = (48..<81).contains { x in
            (78..<113).contains { y in abs(red(x, y) - activeInk.redComponent) < 0.08 }
        }

        // Assert
        #expect(quietSymbol)
        #expect(activeSymbol)
        #expect(holding == .pressed)
        #expect(SettingsRowPlate.State.pick(chosen: true, hovered: true, pressed: true) == .selected(active: true, keyboard: false))
        #expect(abs(red(410, 158) - pressed.redComponent) < 0.02)
        #expect(abs(red(410, 94) - activeFill.redComponent) < 0.02)
        #expect(button.frame.minX == 42)
        #expect(picture.frame.size == CGSize(width: 20, height: 20))
    }

    /// Configures the same native symbol scale the Settings navigation uses.
    private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: size, weight: .regular, scale: .medium)
        )
    }

    /// A neutral sRGB fixture role.
    private static func grey(_ component: CGFloat) -> NSColor {
        NSColor(srgbRed: component, green: component, blue: component, alpha: 1)
    }

}
