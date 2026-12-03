import AppKit
import FabricComponents
import FabricCore
import FabricMedia
import FabricPresentation
@testable import FabricUI
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// Account Information's profile photo (DESIGN 3.24.2) at the view level: the control the form draws, its menu and
/// VoiceOver actions wired to the form's actions, its "Edit" band on hover and focus, its uploading state, the photo it
/// draws, the open panel Choose Photo… runs, the Photo sheet the form presents and its square.
@MainActor
@Suite
struct ProfilePhotoTests {
    /// Noor's account.
    static func account() throws -> SettingsAccount {
        SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
    }

    /// The form's facts with the photo `editable`, `hasPhoto` and `photo` as given.
    static func facts(editable: Bool = true, hasPhoto: Bool = false, photo: MxcUri? = nil, uploading: Bool = false) throws -> AccountFormFacts {
        AccountFormFacts(
            account: try account(), server: "example.org", displayName: "Noor", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: nil, signOut: true, createAccount: false, signOutAll: false, deactivate: false, photoEditable: editable, hasPhoto: hasPhoto,
            photo: photo, photoUploading: uploading)
    }

    /// A 1 by 1 picture, decoded from a PNG.
    static func picture() throws -> CGImage {
        try RoomListAvatarTests.image()
    }

    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Account Information draws the photo control, and its Choose Photo… and Remove Photo reach the form as
    /// `.choosePhoto(file)` (the file the open panel gave) and `.removePhoto`: the form's own wiring, not a stand-in.
    @Test func accountInformationDrawsThePhotoWiredToTheForm() throws {
        // Arrange
        var performed: [AccountFormAction] = []
        let file = URL(filePath: "garden.png")
        let model = AccountFormModel(facts: try Self.facts(hasPhoto: true), chooser: FixedFileChooser(destination: nil, source: nil, picture: file)) {
            performed.append($0)
        }
        let host = NSHostingView(rootView: AccountInformationTab(model: model, settings: nil))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 640, height: 900))
        host.layoutSubtreeIfNeeded()

        // Act
        let photo = try #require(Self.descendants(of: host).compactMap { $0 as? ProfilePhotoButton }.first)
        let menu = photo.photoMenu()
        menu.performActionForItem(at: 0)
        menu.performActionForItem(at: 1)
        window.close()

        // Assert
        #expect(menu.items.map(\.title) == [AccountFormCopy.choosePhoto, AccountFormCopy.removePhoto])
        #expect(performed == [.choosePhoto(file), .removePhoto])
    }

    /// The menu offers Choose Photo… alone without a photo and both with one; VoiceOver reads one button "Profile photo"
    /// with the actions Choose Photo, and Remove Photo while a photo is set, each doing what its menu item does; a
    /// photo the server does not let change is a picture with no menu and no actions.
    @Test func photoMenuAndVoiceOverActionsFollowThePhoto() throws {
        // Arrange
        let photo = ProfilePhotoButton()
        var chosen = 0
        var removed = 0
        photo.onChoose = { chosen += 1 }
        photo.onRemove = { removed += 1 }
        let user = try UserId("@noor:example.org")

        // Act
        photo.show(ProfilePhotoLook(user: user, picture: nil, editable: true, hasPhoto: false, uploading: false))
        let without = (photo.photoMenu().items.map(\.title), (photo.accessibilityCustomActions() ?? []).map(\.name))
        photo.show(ProfilePhotoLook(user: user, picture: nil, editable: true, hasPhoto: true, uploading: false))
        let with = (photo.photoMenu().items.map(\.title), (photo.accessibilityCustomActions() ?? []).map(\.name), photo.accessibilityRole())
        for action in photo.accessibilityCustomActions() ?? [] {
            _ = action.handler?()
        }
        photo.show(ProfilePhotoLook(user: user, picture: nil, editable: false, hasPhoto: true, uploading: false))
        let managed = (photo.photoMenu().items.count, photo.accessibilityCustomActions() ?? [], photo.accessibilityRole(), photo.acceptsFirstResponder)

        // Assert
        #expect(without.0 == [AccountFormCopy.choosePhoto])
        #expect(without.1 == ["Choose Photo"])
        #expect(with.0 == [AccountFormCopy.choosePhoto, AccountFormCopy.removePhoto])
        #expect(with.1 == ["Choose Photo", "Remove Photo"])
        #expect(with.2 == .button)
        #expect(photo.accessibilityLabel() == "Profile photo")
        #expect(chosen == 1 && removed == 1)
        #expect(managed.0 == 0 && managed.1.isEmpty && managed.2 == .image && !managed.3)
    }

    /// Pointer hover and keyboard focus show "Edit" on a dark band across the photo's lower third; it goes when both
    /// end, and never shows on a photo that cannot be changed or while one uploads, which draws the photo at 50 percent
    /// under a spinner and offers no menu.
    @Test func editBandShowsOnHoverAndFocus() throws {
        // Arrange
        let photo = ProfilePhotoButton()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(photo)
        let user = try UserId("@noor:example.org")
        photo.show(ProfilePhotoLook(user: user, picture: nil, editable: true, hasPhoto: true, uploading: false))
        photo.layoutSubtreeIfNeeded()

        // Act
        let resting = photo.showsEditBand
        photo.pointerMoved(inside: true)
        let hovered = (photo.showsEditBand, photo.band.frame)
        photo.pointerMoved(inside: false)
        let left = photo.showsEditBand
        let focusedBecame = photo.becomeFirstResponder()
        let focused = photo.showsEditBand
        _ = photo.resignFirstResponder()
        let blurred = photo.showsEditBand
        photo.show(ProfilePhotoLook(user: user, picture: nil, editable: true, hasPhoto: true, uploading: true))
        photo.pointerMoved(inside: true)
        let uploading = (photo.showsEditBand, photo.subviews.first?.alphaValue, photo.photoMenu().items.count, photo.spinner.isDescendant(of: photo))
        window.close()

        // Assert
        #expect(!resting)
        #expect(hovered.0)
        #expect(hovered.1 == CGRect(x: 0, y: 0, width: 64, height: 21))
        #expect(!left)
        #expect(focusedBecame && focused)
        #expect(!blurred)
        #expect(!uploading.0)
        #expect(uploading.1 == 0.5)
        #expect(uploading.2 == 0)
        #expect(uploading.3)
    }

    /// The photo draws the picture of the account's photo once it arrived, and the monogram while there is none or the
    /// picture is of another photo (`ProfilePhotoLook(facts:picture:)`).
    @Test func photoDrawsThePictureOfTheAccountsPhoto() throws {
        // Arrange
        let photo = try MxcUri("mxc://example.org/new")
        let older = try MxcUri("mxc://example.org/old")
        let image = try Self.picture()

        // Act
        let shown = ProfilePhotoLook(facts: try Self.facts(hasPhoto: true, photo: photo), picture: ProfilePhotoPicture(photo: photo, image: image))
        let stale = ProfilePhotoLook(facts: try Self.facts(hasPhoto: true, photo: photo), picture: ProfilePhotoPicture(photo: older, image: image))
        let none = ProfilePhotoLook(facts: try Self.facts(), picture: nil)

        // Assert
        #expect(shown.picture === image)
        #expect(stale.picture == nil)
        #expect(none.picture == nil)
    }

    /// Account Information presents the Photo sheet (DESIGN 3.24.2) once Choose Photo… picked a picture: SwiftUI begins
    /// it on the form's window, and its Escape and Return press its Cancel, which asks the form to close it and so
    /// uploads nothing (`closePhotoSheet`), and its Save, which asks the form to send the square behind the circle as the
    /// sheet opened it (`savePhoto`); the form closing it ends the sheet. SwiftUI begins a sheet only on a shown window,
    /// so the window reads as visible only while SwiftUI begins it, and holds what is begun on it instead of asking the
    /// window server (`SheetHoldingWindow`): nothing shows and no modal session starts. SwiftUI may ask for the sheet it
    /// shows more than once; it is one sheet.
    @Test func accountInformationPresentsThePhotoSheet() async throws {
        // Arrange
        var performed: [AccountFormAction] = []
        let model = AccountFormModel(facts: try Self.facts()) { performed.append($0) }
        let draft = ProfilePhotoDraft(file: URL(filePath: "/picked/photo.png"), image: try Self.widePicture())
        let window = SheetHoldingWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            window.showing = false
            window.close()
        }
        let host = NSHostingView(rootView: AccountInformationTab(model: model, settings: nil))
        window.contentView = host
        host.setFrameSize(CGSize(width: 640, height: 900))
        host.layoutSubtreeIfNeeded()

        // Act
        window.showing = true
        model.showPhotoSheet(draft)
        host.layoutSubtreeIfNeeded()
        await Self.turns { !window.held.isEmpty }
        window.showing = false
        let sheets = Set(window.held.map(ObjectIdentifier.init))
        let sheet = try #require(window.held.first)
        let content = try #require(sheet.contentView)
        content.layoutSubtreeIfNeeded()
        let escaped = content.performKeyEquivalent(with: try Self.key("\u{1b}", code: 53))
        await Self.turns { performed.count >= 1 }
        let afterEscape = performed
        let returned = content.performKeyEquivalent(with: try Self.key("\r", code: 36))
        await Self.turns { performed.count >= 2 }
        model.showPhotoSheet(nil)
        host.layoutSubtreeIfNeeded()
        await Self.mainQueueTurn()
        await Self.mainQueueTurn()

        // Assert
        #expect(sheets.count == 1, "\(window.held)")
        #expect(escaped && returned)
        #expect(afterEscape == [.closePhotoSheet])
        #expect(performed == [.closePhotoSheet, .savePhoto(draft.openingCrop)])
        #expect(draft.openingCrop != .whole)
        #expect(window.ended.map { $0 === sheet } == [true])
    }

    /// A key-down event of `characters` with the virtual key `code`, as the sheet's window would hand it on.
    static func key(_ characters: String, code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// Runs the blocks the main queue holds now: SwiftUI begins and ends a sheet, and runs a pressed button's action, a
    /// main-queue turn after the update or key that asks for it.
    static func mainQueueTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    /// Runs main-queue turns until `reached` holds, at most `bound` of them: the effect a SwiftUI act asks for (a sheet
    /// begun, a button's action run) comes a turn or more after it, and a test that counts turns fails or passes early
    /// when SwiftUI's schedule changes. Records an issue when the bound passes first, so the test fails instead of
    /// hanging.
    static func turns(
        until reached: () -> Bool, bound: Int = 50, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<bound {
            if reached() {
                return
            }
            await mainQueueTurn()
        }
        if !reached() {
            Issue.record("the effect did not come within \(bound) main-queue turns", sourceLocation: sourceLocation)
        }
    }

    /// A 4 by 2 picture, decoded from a PNG: wider than tall, so the square the Photo sheet opens with is its middle.
    static func widePicture() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGNwaDjwHxkzoAsAAEm1E/lCt48FAAAAAElFTkSuQmCC"))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Choose Photo…'s open panel (DESIGN 3.24.2) offers one file of the image types alone, read from the panel kind
    /// the production chooser configures its panel from. No panel is made: making an `NSOpenPanel` in the test process
    /// reaches the system's panel service on the main thread and can stall the whole bundle.
    @Test func picturePanelOffersImagesOnly() {
        // Arrange
        let kind = FilePanelKind.openPicture

        // Act
        let offer = (picturesOnly: kind.offersPicturesOnly, several: kind.allowsMultipleSelection)

        // Assert
        #expect(offer.picturesOnly && PictureTypes.chooserTypes == [.image])
        #expect(!offer.several)
        #expect(!FilePanelKind.openFile.offersPicturesOnly)
    }

    /// The Photo sheet's square: a 400 by 200 picture fills the 200 pt circle with its middle 200 by 200 at zoom 1; at
    /// zoom 2 a quarter of its height, moved right as far as the circle stays covered, ends at the picture's left edge.
    @Test func photoFrameCropsTheSquareBehindTheCircle() {
        // Arrange
        var frame = ProfilePhotoFrame(pixels: CGSize(width: 400, height: 200))

        // Act
        let centred = frame.crop
        frame.zoom(to: 2)
        frame.move(by: CGSize(width: 10_000, height: 0))
        let moved = frame.crop
        frame.zoom(to: 9)
        let zoom = frame.zoom

        // Assert
        #expect(centred == ProfilePhotoCrop(x: 0.25, y: 0, width: 0.5, height: 1))
        #expect(moved == ProfilePhotoCrop(x: 0, y: 0.25, width: 0.25, height: 0.5))
        #expect(zoom == 4)
    }
}

/// A window that stands in for one on screen for SwiftUI's sheets: it reads as visible while `showing`, so a hosted
/// `.sheet` begins on it, and it holds each sheet begun (as its attached sheet until it ends) and records each one ended
/// instead of asking the window server.
private final class SheetHoldingWindow: NSWindow {
    /// Whether the window reads as visible: only while the test lets SwiftUI begin a sheet.
    var showing = false
    /// The sheets begun, in order.
    private(set) var held: [NSWindow] = []
    /// The sheets ended, in order.
    private(set) var ended: [NSWindow] = []

    /// `showing`, never the window server's answer.
    override var isVisible: Bool {
        showing
    }

    /// The sheet begun and not ended, as AppKit attaches it.
    override var attachedSheet: NSWindow? {
        held.last { sheet in !ended.contains { $0 === sheet } }
    }

    /// Holds `sheetWindow`.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        held.append(sheetWindow)
    }

    /// Records `sheetWindow` ended.
    override func endSheet(_ sheetWindow: NSWindow) {
        ended.append(sheetWindow)
    }

    /// Records `sheetWindow` ended.
    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        ended.append(sheetWindow)
    }
}
