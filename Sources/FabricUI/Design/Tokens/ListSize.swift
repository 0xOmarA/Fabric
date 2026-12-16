package import Foundation

/// The list pane's size (DESIGN.md 2.1, 3.0): the system's sidebar icon size, from System Settings > Appearance.
///
/// It sets the "list" text roles of 2.2 and the list metrics of 2.5 and nothing else, so the rail and the cards never
/// move when it changes (`listFollowsTheSidebarSize`). The global default `NSTableViewDefaultSizeMode` holds 1, 2 or 3;
/// a missing or unknown value is the medium size, the system's own default.
nonisolated package enum ListSize: Int, Sendable, Hashable, CaseIterable {
    /// Small: 24 pt rows, 13 pt names.
    case small = 1
    /// Medium, the default: 28 pt rows, 14 pt names.
    case medium = 2
    /// Large: 32 pt rows, 16 pt names.
    case large = 3

    /// The size a global default value names.
    package init(defaultSizeMode value: Int?) {
        self = value.flatMap(ListSize.init(rawValue:)) ?? .medium
    }

    /// The size `defaults` holds in its global domain.
    package static func reading(_ defaults: UserDefaults) -> ListSize {
        ListSize(defaultSizeMode: defaults.object(forKey: defaultsKey) as? Int)
    }

    /// The global default the system sidebar size is stored under.
    package static let defaultsKey = "NSTableViewDefaultSizeMode"

    package var rowPitch: CGFloat { value(small: 24, medium: 28, large: 32) }
    package var avatarSide: CGFloat { value(small: 14, medium: 16, large: 20) }
    package var countPillHeight: CGFloat { value(small: 16, medium: 18, large: 20) }
    package var roomGlyph: CGFloat { value(small: 13, medium: 14.5, large: 16.5) }
    package var trailingGlyph: CGFloat { value(small: 12, medium: 14, large: 16) }

    private func value(small: CGFloat, medium: CGFloat, large: CGFloat) -> CGFloat {
        switch self {
        case .small: small
        case .medium: medium
        case .large: large
        }
    }
}
