package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricMedia
package import SwiftUI

/// The picture Choose Photo… picked, as the Photo sheet shows it (DESIGN 3.24.2): its file, and its image with its
/// orientation applied, decoded away from the main actor before the sheet opened. Nothing is uploaded until Save.
package struct ProfilePhotoDraft: Equatable {
    /// The picked file.
    package let file: URL
    /// The picture with its orientation applied (a preview no larger than the renderer needs; the crop is in fractions of
    /// it, so its size does not change the square).
    package let image: CGImage

    /// A draft of its parts.
    package init(file: URL, image: CGImage) {
        self.file = file
        self.image = image
    }

    /// The square Save sends while the picture is as the sheet opened it: centred, filling the circle.
    package var openingCrop: ProfilePhotoCrop {
        ProfilePhotoFrame(pixels: CGSize(width: image.width, height: image.height)).crop
    }

    /// Two drafts are equal for the same file and image.
    package static func == (lhs: ProfilePhotoDraft, rhs: ProfilePhotoDraft) -> Bool {
        lhs.file == rhs.file && lhs.image === rhs.image
    }
}

/// The picture of the account's photo as Account Information draws it: the photo it is of, so a picture of a photo the
/// account no longer has is never drawn, and its image.
package struct ProfilePhotoPicture: Equatable {
    /// The photo.
    package let photo: MxcUri
    /// Its image.
    package let image: CGImage

    /// A picture of its parts.
    package init(photo: MxcUri, image: CGImage) {
        self.photo = photo
        self.image = image
    }

    /// Two pictures are equal for the same photo and image.
    package static func == (lhs: ProfilePhotoPicture, rhs: ProfilePhotoPicture) -> Bool {
        lhs.photo == rhs.photo && lhs.image === rhs.image
    }
}

/// How the Photo sheet frames a picture (DESIGN 3.24.2): the picture fills the 200 pt circle at zoom 1 and up to four
/// times that, moved by `offset` (points, x right, y down) from centred, never so far that the circle shows anything
/// beyond the picture. `crop` is the square behind the circle, which Save uploads.
package struct ProfilePhotoFrame: Equatable {
    /// The circle's diameter.
    package static let circle: CGFloat = 200
    /// The zoom slider's range: filling the circle, to four times that.
    package static let zooms: ClosedRange<CGFloat> = 1...4

    /// The picture's size in pixels.
    package let pixels: CGSize
    /// The zoom, within `zooms`.
    package private(set) var zoom: CGFloat = 1
    /// The picture's centre's distance from the circle's centre, in points.
    package private(set) var offset: CGSize = .zero

    /// A picture of `pixels` filling the circle, centred.
    package init(pixels: CGSize) {
        self.pixels = CGSize(width: max(pixels.width, 1), height: max(pixels.height, 1))
    }

    /// Points per pixel at the current zoom.
    package var scale: CGFloat {
        Self.circle / min(pixels.width, pixels.height) * zoom
    }

    /// The picture's size on screen at the current zoom.
    package var shownSize: CGSize {
        CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }

    /// Zooms to `zoom`, within `zooms`, keeping the picture over the whole circle.
    package mutating func zoom(to zoom: CGFloat) {
        self.zoom = min(max(zoom, Self.zooms.lowerBound), Self.zooms.upperBound)
        offset = clamped(offset)
    }

    /// Moves the picture by `delta` points, keeping it over the whole circle.
    package mutating func move(by delta: CGSize) {
        offset = clamped(CGSize(width: offset.width + delta.width, height: offset.height + delta.height))
    }

    /// `proposed` within the range that keeps the circle covered.
    private func clamped(_ proposed: CGSize) -> CGSize {
        let size = shownSize
        let room = CGSize(width: max((size.width - Self.circle) / 2, 0), height: max((size.height - Self.circle) / 2, 0))
        return CGSize(width: min(max(proposed.width, -room.width), room.width), height: min(max(proposed.height, -room.height), room.height))
    }

    /// The square behind the circle, as fractions of the picture from its top-left corner.
    package var crop: ProfilePhotoCrop {
        let side = Self.circle / scale
        let centre = CGPoint(x: pixels.width / 2 - offset.width / scale, y: pixels.height / 2 - offset.height / scale)
        return ProfilePhotoCrop(
            x: Double((centre.x - side / 2) / pixels.width), y: Double((centre.y - side / 2) / pixels.height), width: Double(side / pixels.width),
            height: Double(side / pixels.height))
    }
}

/// The Photo sheet ([C67], 420 pt; DESIGN 3.24.2): the chosen picture in a 200 pt circle, dragged to move it inside the
/// circle (the arrow keys move it too), a zoom slider under it from filling the circle to four times that, then Cancel
/// and Save (default, `primaryGreen`). Save sends the square behind the circle (`savePhoto`); Cancel and the close ×
/// upload nothing.
package struct ProfilePhotoSheet: View {
    /// The picture.
    let draft: ProfilePhotoDraft
    /// Carries out Save or Cancel.
    let perform: (AccountFormAction) -> Void
    /// How the picture is framed.
    @State private var frame: ProfilePhotoFrame
    /// The drag under way, applied as it moves.
    @State private var dragged = CGSize.zero

    /// The sheet of `draft`, whose buttons go to `perform`.
    package init(draft: ProfilePhotoDraft, perform: @escaping (AccountFormAction) -> Void) {
        self.draft = draft
        self.perform = perform
        _frame = State(initialValue: ProfilePhotoFrame(pixels: CGSize(width: draft.image.width, height: draft.image.height)))
    }

    /// The step the arrow keys move the picture by.
    private static let keyStep: CGFloat = 8

    /// The sheet.
    package var body: some View {
        let close = { perform(.closePhotoSheet) }
        let save = { perform(.savePhoto(frame.crop)) }
        FormSheet(AccountFormCopy.photoSheetTitle, size: .compact, close: close, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelProfilePhoto, perform: close),
            SheetShortcutAction(SearchCallFileShortcuts.saveProfilePhoto, perform: save),
        ]) {
            VStack(spacing: 16) {
                picture
                Slider(value: Binding(get: { frame.zoom }, set: { frame.zoom(to: $0) }), in: ProfilePhotoFrame.zooms)
                    .frame(width: ProfilePhotoFrame.circle)
                    .accessibilityLabel(AccountFormCopy.zoom)
            }
            .frame(maxWidth: .infinity)
        } footer: {
            Button(AccountFormCopy.cancel, action: close).buttonStyle(PrefsButtonStyle()).fixedSize()
                .keyboardShortcut(.cancelAction).accessibilityLabel(AccountFormCopy.cancel)
            Button(AccountFormCopy.save, action: save).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.save)
        }
    }

    /// The picture in its circle, moved by a drag and by the arrow keys.
    private var picture: some View {
        let size = frame.shownSize
        return Image(nsImage: NSImage(cgImage: draft.image, size: size))
            .resizable()
            .frame(width: size.width, height: size.height)
            .offset(x: frame.offset.width, y: frame.offset.height)
            .frame(width: ProfilePhotoFrame.circle, height: ProfilePhotoFrame.circle)
            .clipShape(Circle())
            .contentShape(Circle())
            .gesture(
                DragGesture()
                    .onChanged { drag in
                        frame.move(by: CGSize(width: drag.translation.width - dragged.width, height: drag.translation.height - dragged.height))
                        dragged = drag.translation
                    }
                    .onEnded { _ in dragged = .zero }
            )
            .accessibilityElement()
            .accessibilityLabel(AccountFormCopy.photoPosition)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: frame.zoom(to: frame.zoom + 0.25)
                case .decrement: frame.zoom(to: frame.zoom - 0.25)
                @unknown default: break
                }
            }
            // VoiceOver's adjust zooms; these move the picture as the arrow keys do, so a VoiceOver user can save a crop
            // other than the centred one without relying on keyboard focus following the VoiceOver cursor.
            .accessibilityAction(named: AccountFormCopy.photoMoveUp) { frame.move(by: CGSize(width: 0, height: -Self.keyStep)) }
            .accessibilityAction(named: AccountFormCopy.photoMoveDown) { frame.move(by: CGSize(width: 0, height: Self.keyStep)) }
            .accessibilityAction(named: AccountFormCopy.photoMoveLeft) { frame.move(by: CGSize(width: -Self.keyStep, height: 0)) }
            .accessibilityAction(named: AccountFormCopy.photoMoveRight) { frame.move(by: CGSize(width: Self.keyStep, height: 0)) }
            .focusable()
            .onMoveCommand { direction in
                switch direction {
                case .left: frame.move(by: CGSize(width: -Self.keyStep, height: 0))
                case .right: frame.move(by: CGSize(width: Self.keyStep, height: 0))
                case .up: frame.move(by: CGSize(width: 0, height: -Self.keyStep))
                case .down: frame.move(by: CGSize(width: 0, height: Self.keyStep))
                @unknown default: break
                }
            }
    }
}
