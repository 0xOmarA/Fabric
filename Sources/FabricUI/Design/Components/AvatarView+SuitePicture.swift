internal import FabricCore
package import FabricPlatform

/// What the in-app driver reads of an avatar as drawn (`SuitePictures`): whose picture it is and what it draws, so a
/// real-app row can tell that one person's picture has one colour in every place (the owner's report of 2026-11-17).
extension AvatarView: SuiteDrawnPicture {
    /// The avatar's content as the driver names it.
    package var suitePicture: SuitePictureState? {
        switch content {
        case .photo: SuitePictureState(owner: "", kind: "photo", view: self)
        case .defaultAvatar(let userID): SuitePictureState(owner: userID.rawValue, kind: "generated", view: self)
        case .roomMonogram(let roomID, _): SuitePictureState(owner: roomID, kind: "monogram", view: self)
        case .personNotKnown: SuitePictureState(owner: "", kind: "not-known", view: self)
        }
    }
}
