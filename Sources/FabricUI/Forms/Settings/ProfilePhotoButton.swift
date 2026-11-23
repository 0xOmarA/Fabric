package import AppKit
package import FabricComponents

/// The account form supplies translations, colour and actions to the library's editable portrait.
package final class ProfilePhotoButton: ProfilePictureEditorView {
    /// The account form and its photo loader share the editor's measured picture size.
    nonisolated package static let side = ProfilePictureEditorView.pictureSide

    /// Binds the account's photo button to the form's labels and focus policy.
    package init() {
        super.init(
            copy: ProfilePictureEditorCopy(label: AccountFormCopy.profilePhoto, edit: AccountFormCopy.edit,
                                           chooseMenu: AccountFormCopy.choosePhoto, chooseAction: AccountFormCopy.choosePhotoAction,
                                           remove: AccountFormCopy.removePhoto),
            editFont: FabricFont.font(size: Self.editFontSize, weight: .semibold, design: .standard),
            editInk: FabricColor.color(.viewerText),
            bandInk: FabricColor.color(.mediaDim),
            attachedWindow: FormKit.window(of:)
        )
    }

    /// Profile editors are created by the account form.
    package required init?(coder: NSCoder) { nil }
}

/// The data that distinguishes a photo, a monogram and an in-flight upload.
package typealias ProfilePhotoLook = ProfilePictureEditorLook
