import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// Account Information's profile photo (DESIGN 3.24.2) at the view level: the control the form draws, its menu and
/// VoiceOver actions wired to the form's actions, its "Edit" band on hover and focus, its uploading state, the photo it
/// draws, the open panel Choose Photo… runs, and the Photo sheet's square.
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
    /// `.choosePhoto` and `.removePhoto`: the form's own wiring, not a stand-in.
    @Test func accountInformationDrawsThePhotoWiredToTheForm() throws {
        // Arrange
        var performed: [AccountFormAction] = []
        let model = AccountFormModel(facts: try Self.facts(hasPhoto: true)) { performed.append($0) }
        let host = NSHostingView(rootView: SettingsPaneViews.accountInformation(model))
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
        #expect(performed == [.choosePhoto, .removePhoto])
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

    /// Choose Photo…'s open panel (DESIGN 3.24.2) offers one file of the image types alone and no folder: read from the
    /// panel the production chooser runs (`PanelFileChooser.picturePanel()`), configured and never shown.
    @Test func picturePanelOffersImagesOnly() {
        // Arrange
        let panel = PanelFileChooser.picturePanel()

        // Act
        let types = panel.allowedContentTypes
        let choices = (files: panel.canChooseFiles, several: panel.allowsMultipleSelection, folders: panel.canChooseDirectories)

        // Assert
        #expect(types == [.image])
        #expect(choices.files && !choices.several && !choices.folders)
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
