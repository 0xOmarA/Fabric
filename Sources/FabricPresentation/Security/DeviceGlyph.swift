/// The symbol of one of the user's devices (DESIGN.md 3.14.1: `laptopcomputer`, `desktopcomputer`, `iphone`). Matrix
/// devices carry no kind, only a display name, so the glyph is read from the words a client puts in that name: phone
/// and tablet names take the phone, Mac laptops and "laptop" the laptop, and everything else, unnamed devices included,
/// the desktop.
nonisolated package enum DeviceGlyph: Sendable, Equatable, CaseIterable {
    /// `laptopcomputer`.
    case laptop
    /// `desktopcomputer`.
    case desktop
    /// `iphone`.
    case phone

    /// The glyph for a device named `name`.
    package init(name: String?) {
        let words = (name ?? "").lowercased()
        if Self.phoneWords.contains(where: words.contains) {
            self = .phone
        } else if Self.laptopWords.contains(where: words.contains) {
            self = .laptop
        } else {
            self = .desktop
        }
    }

    /// Words in the names clients give phones and tablets.
    private static let phoneWords = ["iphone", "ipad", "android", "pixel", "galaxy", "phone", "mobile"]
    /// Words in the names clients give laptops.
    private static let laptopWords = ["macbook", "laptop", "notebook"]
}
