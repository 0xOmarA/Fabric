import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The shared editable Settings portrait in the form and in its crop editor.
@MainActor
struct ProfilePictureEditorGalleryTests {
    /// The existing photo, the editable overlay and the uploading picture have distinct states on the same surface.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsPortraitAndCropShareTheirGeometry(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let dark = native.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let picture = try #require(Self.picture())
        let tray = CGRect(x: 0, y: 0, width: 360, height: 342)
        let surface = WindowFieldSurface.windowRoot(frame: tray) { _ in NSColor(white: dark ? 0.13 : 0.97, alpha: 1) }
        let copy = ProfilePictureEditorCopy(label: "Profile photo", edit: "Edit", chooseMenu: "Choose Photo…",
                                            chooseAction: "Choose Photo", remove: "Remove Photo")
        let crops = ProfilePhotoCropCopy(position: "Photo position", zoom: "Zoom", up: "Up", down: "Down", left: "Left", right: "Right")
        let crop = ProfilePhotoCropEditor(image: picture, size: CGSize(width: 240, height: 200), offset: .zero, zoom: .constant(1),
                                          zooms: 1...4, copy: crops) { _ in }
        let preview = NSHostingView(rootView: crop)
        preview.frame = CGRect(x: 45, y: 16, width: 270, height: 232)
        surface.addSubview(preview)
        let editors = (0..<3).map { index in
            let view = ProfilePictureEditorView(copy: copy, editFont: .systemFont(ofSize: 10, weight: .semibold),
                                                editInk: .white, bandInk: NSColor(white: 0, alpha: 0.62))
            view.frame.origin = CGPoint(x: 60 + index * 88, y: 262)
            view.show(ProfilePictureEditorLook(user: nil, picture: picture, editable: true, hasPhoto: true, uploading: index == 2))
            view.pointerMoved(inside: index != 0)
            surface.addSubview(view)
            return view
        }

        // Act
        let render = try #require(ComponentGallery.bitmap(size: tray.size, appearance: appearance) { _ in surface })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = render.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-photo-editor-\(appearance).png"))
        }

        // Assert
        #expect(render.pixelsWide == 720 && render.pixelsHigh == 684)
        #expect(editors.map(\.showsEditBand) == [false, true, false])
        #expect(editors.map(\.editCursor) == [.pointingHand, .pointingHand, .arrow])
        #expect(editors.map { $0.photoMenu().items.count } == [2, 2, 0])
        #expect(editors[1].band.frame.size == CGSize(width: 64, height: 21))
        #expect(editors[2].subviews.first?.alphaValue == 0.5)
        #expect(ProfilePhotoCropEditor.viewportSide == 200)
    }

    /// The same tab strip used by conversations fits Settings typography and only activates available tabs.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsAccountTabsUseTheSharedStrip(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let dark = native.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink: NSColor = dark ? .white : .black
        let style = TabStripStyle(font: .systemFont(ofSize: 13, weight: .bold), spacing: 24,
                                  underlineGap: 7, underlineHeight: 2, underlineRadius: 1)
        let stripe = TabStripView(style: style) { _ in
            TabStripColours(rest: ink.withAlphaComponent(0.7), selected: ink, underline: .systemBlue)
        }
        stripe.allowsArrowSelection = false
        stripe.selectionFollowsHost = true
        stripe.reach = .local
        stripe.pointerChanged = { _, _ in }
        let items = [StripItem(id: "profile", title: "Account information"), StripItem(id: "devices", title: "Devices"),
                     StripItem(id: "server", title: "Server settings", isEnabled: false)]
        var chosen: String?
        stripe.show(items, selected: "devices") { chosen = $0 }
        let bounds = CGRect(x: 0, y: 0, width: 460, height: 158)
        let backing = WindowFieldSurface.windowRoot(frame: bounds) { _ in NSColor(white: dark ? 0.13 : 0.97, alpha: 1) }
        let caption = NSFont.systemFont(ofSize: 15)
        let server = "example.org"
        let alice = "@alpha-" + String(repeating: "localpart", count: 9) + ":example.org"
        let bob = "@bravo-" + String(repeating: "localpart", count: 9) + ":example.org"
        let id = SettingsAccountIdentifier(alice, server: server, font: caption)
        let other = SettingsAccountIdentifier(bob, server: server, font: caption)
        let close = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) ?? NSImage()
        let heading = NSHostingView(rootView: VStack(alignment: .leading, spacing: 8) {
            FormTitleBar(style: .settings, surface: Color(nsColor: NSColor(white: dark ? 0.13 : 0.97, alpha: 1)),
                         separator: Color(nsColor: .separatorColor)) {
                Text("Settings").font(.system(size: 22, weight: .black)).foregroundStyle(Color(nsColor: ink))
            } close: {
                FormTitleCloseButton("Close", glyph: close, ink: Color(nsColor: ink), style: CloseGalleryStyle()) {}
            }
            SettingsAccountIdentity(identifier: id, displayName: String(repeating: "Shared name ", count: 10),
                                    font: .systemFont(ofSize: 18, weight: .bold), ink: Color(nsColor: ink)) { visible in
                Text(visible).font(Font(caption)).foregroundStyle(Color(nsColor: ink))
            }
            .padding(.leading, 28)
        })
        heading.frame = CGRect(x: 0, y: 32, width: 460, height: 126)
        backing.addSubview(heading)
        stripe.frame = CGRect(origin: CGPoint(x: 28, y: 8), size: stripe.intrinsicContentSize)
        backing.addSubview(stripe)

        // Act
        let picture = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in backing })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = picture.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-account-tabs-\(appearance).png"))
        }
        let selection = stripe.buttons.map { $0.isAccessibilitySelected() }
        stripe.buttons[2].performClick(nil)
        let disabledDoesNothing = chosen == nil
        stripe.buttons[0].performClick(nil)
        let heldSelection = stripe.buttons.map { $0.isAccessibilitySelected() }
        stripe.show(items, selected: "profile") { chosen = $0 }

        // Assert
        #expect(selection == [false, true, false] && heldSelection == selection)
        #expect(stripe.buttons.map { $0.isAccessibilitySelected() } == [true, false, false])
        #expect(stripe.buttons.count == 3 && stripe.buttons[0].subviews.contains { $0 is ControlHoverView })
        #expect(disabledDoesNothing && chosen == "profile")
        #expect(stripe.buttons[0].acceptsFirstMouse(for: nil) && !stripe.buttons[2].acceptsFirstMouse(for: nil))
        #expect(id.displayed.hasPrefix("@alpha") && id.displayed.hasSuffix(":example.org"))
        #expect(other.displayed.hasPrefix("@bravo") && other.displayed.hasSuffix(":example.org"))
        #expect(id.displayed != other.displayed)
        #expect(picture.pixelsWide == 920)
    }

    /// A resting title button displays its label without altering the component's size.
    private struct CloseGalleryStyle: ButtonStyle {
        /// Shows the test's title control with its normal face.
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    /// Uploading a focused photo advances past disabled controls and leaves the new focus alone when it ends.
    @Test func uploadingPhotoPassesFocusToTheNextEnabledControl() throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 340, height: 118)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let surface = WindowFieldSurface.windowRoot(frame: bounds) { _ in .windowBackgroundColor }
        let labels = ProfilePictureEditorCopy(label: "Profile photo", edit: "Edit", chooseMenu: "Choose Photo…",
                                              chooseAction: "Choose Photo", remove: "Remove Photo")
        let photo = ProfilePictureEditorView(copy: labels, editFont: .systemFont(ofSize: 10, weight: .semibold),
                                             editInk: .white, bandInk: NSColor(white: 0, alpha: 0.35),
                                             attachedWindow: { [weak window] _ in window })
        photo.frame.origin = CGPoint(x: 14, y: 26)
        let unavailable = NSTextField(string: "Unavailable")
        unavailable.frame = CGRect(x: 96, y: 46, width: 108, height: 24)
        let next = NSTextField(string: "Display name")
        next.frame = CGRect(x: 220, y: 46, width: 106, height: 24)
        for view in [photo, unavailable, next] {
            surface.addSubview(view)
        }
        window.contentView = surface
        let picture = try #require(Self.picture())
        let ready = ProfilePictureEditorLook(user: nil, picture: picture, editable: true, hasPhoto: true, uploading: false)
        let inFlight = ProfilePictureEditorLook(user: nil, picture: picture, editable: true, hasPhoto: true, uploading: true)
        photo.show(ready)
        window.recalculateKeyViewLoop()
        window.selectKeyView(following: photo)
        let second = window.firstResponder
        try #require(second != nil && (second === unavailable || second === unavailable.currentEditor()))
        unavailable.isEnabled = false
        try #require(window.makeFirstResponder(photo))
        try #require(window.firstResponder === photo)

        // Act
        photo.show(inFlight)
        let during = window.firstResponder
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: .light) { _ in surface })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("profile-upload-focus.png"))
        }
        photo.show(ready)
        let after = window.firstResponder

        // Assert
        #expect(during != nil && (during === next || during === next.currentEditor()))
        #expect(after === during)
        #expect(photo.acceptsFirstResponder)
    }

    /// A synthetic, directional picture helps the crop's visible boundary stand out.
    private static func picture() -> CGImage? {
        guard let bitmap = ComponentGallery.blankBitmap(pixelsWide: 240, pixelsHigh: 200),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let canvas = context.cgContext
        canvas.setFillColor(CGColor(srgbRed: 0.13, green: 0.36, blue: 0.47, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 240, height: 200))
        canvas.setFillColor(CGColor(srgbRed: 0.43, green: 0.67, blue: 0.69, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 54, width: 240, height: 146))
        canvas.setFillColor(CGColor(srgbRed: 0.95, green: 0.78, blue: 0.43, alpha: 1))
        canvas.fillEllipse(in: CGRect(x: 78, y: 82, width: 84, height: 84))
        return bitmap.cgImage
    }
}
