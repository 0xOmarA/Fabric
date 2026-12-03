internal import AppKit
internal import SwiftUI

/// The renderer owns the space between content and its enclosing surface.
nonisolated enum SurfaceInterior {
    /// An entry in a grouped list, optionally followed by an independent action.
    case listEntry(trailingAction: Bool)
    /// The notice shown in an empty grouped list.
    case emptyNotice
    /// A compact label and value in room settings.
    case settingsValue
    /// A room setting with a title, value, optional help and an independent edit action.
    case roomSetting
    /// An action or a potentially multiline message in a room administration card.
    case roomEntry
    /// A room member with a role or a moderation record.
    case roomPerson(AppKitSettingsPersonLayout.Variant)

    /// Minimum clearance between the content of a compact control and its edge.
    private static let controlEdge: CGFloat = 4

    /// Logical insets so the action edge follows the reading direction.
    private var insets: EdgeInsets {
        switch self {
        case .listEntry(let action):
            return EdgeInsets(top: Self.controlEdge, leading: 12, bottom: Self.controlEdge, trailing: action ? 6 : 12)
        case .emptyNotice:
            return EdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        case .roomSetting:
            return EdgeInsets(top: DetailsRowMetrics.labelRowPadding, leading: DetailsRowMetrics.rowInset,
                              bottom: DetailsRowMetrics.labelRowPadding, trailing: DetailsRowMetrics.rowInset)
        case .roomEntry, .roomPerson:
            let clearance = DetailsRowMetrics.labelRowPadding / 2
            return EdgeInsets(top: clearance, leading: DetailsRowMetrics.rowInset, bottom: clearance, trailing: DetailsRowMetrics.rowInset)
        case .settingsValue:
            return EdgeInsets(top: Self.controlEdge, leading: DetailsRowMetrics.rowInset, bottom: Self.controlEdge, trailing: DetailsRowMetrics.rowInset)
        }
    }

    /// Small content keeps a usable target; larger content increases the fitted height.
    var minimumHeight: CGFloat {
        switch self {
        case .listEntry: 36
        case .emptyNotice: 48
        case .roomPerson(let variant): variant.pitch
        case .roomEntry: DetailsRowMetrics.row
        case .roomSetting: DetailsRowMetrics.labelRowMinimum
        case .settingsValue: 28
        }
    }

    /// Aligns list separators with the leading edge of the content.
    var leading: CGFloat { insets.leading }

    /// Text receives the usable width and can return its full height before the minimum is applied.
    @MainActor func fitting<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .fixedSize(horizontal: false, vertical: true)
            .padding(insets)
            .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
    }

    /// A native surface measures from a guide with the same protected edges as a SwiftUI surface.
    @MainActor func installGuide(in surface: NSView) -> NSLayoutGuide {
        let guide = NSLayoutGuide()
        surface.addLayoutGuide(guide)
        NSLayoutConstraint.activate([
            surface.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight),
            guide.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: insets.leading),
            guide.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -insets.trailing),
            guide.topAnchor.constraint(equalTo: surface.topAnchor, constant: insets.top),
            guide.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -insets.bottom),
        ])
        return guide
    }
}
