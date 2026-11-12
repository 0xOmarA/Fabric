package import UniformTypeIdentifiers

/// The content types a picture chooser offers (DESIGN 3.24.2: Choose Photo… opens the open panel with
/// `allowedContentTypes = [.image]`): every image type the system knows. FabricMedia may import UniformTypeIdentifiers
/// (BB 1.1); the interface's open panels take the list from here.
///
/// ```swift
/// panel.allowedContentTypes = PictureTypes.chooserTypes
/// ```
package enum PictureTypes {
    /// The types the picture chooser offers.
    package static let chooserTypes: [UTType] = [.image]
}
