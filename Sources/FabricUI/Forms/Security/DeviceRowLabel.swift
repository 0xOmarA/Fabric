package import FabricPresentation
internal import FabricComponents
internal import FabricCore
package import Foundation
package import SwiftUI
internal import AppKit

/// One row of the devices list (DESIGN.md 3.14.13): the device's glyph, its name, "This Mac" or when it was last seen,
/// and whether its owner cross-signed it.
nonisolated package struct DeviceRowContent: Sendable, Equatable, Identifiable {
    /// The device's ID.
    package let id: String
    /// The name the row shows.
    package let name: String
    /// The line under the name: "This Mac", when it was last seen, or its ID, with the note of an old session of this Mac.
    package private(set) var detail: String
    /// The device's glyph.
    package let glyph: DeviceGlyph
    /// Whether the seal shows: the account's owner cross-signed this device.
    package let isVerified: Bool
    /// Whether this is This Mac.
    package let isCurrent: Bool
    /// Whether the device has no name, so the row's name is its ID.
    package let isUnnamed: Bool

    /// What VoiceOver reads for the device: its name, or for a device without one that it has none, then its ID, so the
    /// ID shown as a name is never taken for one (C-336).
    package var spokenName: String {
        isUnnamed ? "\(SessionsCopy.unnamed), \(id)" : name
    }

    /// The row of `session` at `now`, `verified` when its owner cross-signed it. A device with no display name shows its
    /// device ID as its name; a listed device the server never saw shows no time, only its device ID, or, when the ID is
    /// already its name, that no activity was recorded, so the ID is never printed twice (C-336).
    package init(_ session: DeviceSession, verified: Bool, now: Date, locale: Locale = .autoupdatingCurrent) {
        id = session.id.rawValue
        let typed = session.name?.revealForDisplay()
        let named = typed.flatMap { $0.isEmpty ? nil : $0 }
        name = named ?? session.id.rawValue
        isUnnamed = named == nil
        glyph = DeviceGlyph(name: typed)
        isVerified = verified
        isCurrent = session.isCurrent
        if session.isCurrent {
            detail = DeviceRowCopy.thisMac
        } else if let seen = session.lastSeen {
            detail = DeviceRowCopy.lastSeen(seen, now: now, locale: locale)
        } else if named == nil {
            detail = DeviceRowCopy.noActivity
        } else {
            detail = session.id.rawValue
        }
        if case .oldSessionOfThisMac = session.origin {
            detail += " · " + SessionsCopy.oldSession
        }
    }
}

/// The words of the devices list.
nonisolated package enum DeviceRowCopy {
    /// This Mac's detail line.
    package static let thisMac = "This Mac"
    /// The detail line of a device with no name the server never saw active.
    package static let noActivity = "No activity recorded"
    /// The seal's tooltip.
    package static let verifiedHelp = "Verified"
    /// "Last seen 2 days ago" for a device last seen at `seen`, read at `now`: under a minute "Last seen just now".
    package static func lastSeen(_ seen: Date, now: Date, locale: Locale) -> String {
        guard now.timeIntervalSince(seen) >= 60 else {
            return "Last seen just now"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return "Last seen " + formatter.localizedString(for: seen, relativeTo: now)
    }
}

/// The visible tile, name, detail and verification seal used by the Devices tab (DESIGN.md 3.14.13).
struct DeviceRowLabel: View {
    /// The row.
    let row: DeviceRowContent
    /// Whether it is the persistent current choice.
    let selected: Bool
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The label of `row`.
    init(_ row: DeviceRowContent, selected: Bool = false) {
        self.row = row
        self.selected = selected
    }

    /// The current device anatomy with the selection's coordinated inks.
    var body: some View {
        let nameColour: ColourRole = selected ? .prefsNavSelectedText : .bodyText
        let text = colour(nameColour)
        let use = SymbolUse(row.glyph.symbolName, DeviceListMetrics.glyphSize, rendering: .hierarchical)
        let glyph = FabricSymbol.image(use, hierarchicalColour: FabricColor.color(.fixed(nameColour), contrast: contrast))
        let seal = row.isVerified ? FabricSymbol.image(SymbolUse(.checkmarkSealFill, DeviceListMetrics.sealSize)) : nil
        return SecurityDeviceLabel(
            name: row.name, detail: row.detail, glyph: glyph, seal: seal, verifiedHelp: DeviceRowCopy.verifiedHelp,
            nameFont: Font(FabricFont.font(size: DeviceListMetrics.nameSize, weight: .semibold, design: .standard)),
            detailFont: Font(FabricFont.font(size: DeviceListMetrics.detailSize, weight: .regular, design: .standard)),
            ink: .init(
                name: text,
                detail: selected ? SecurityDeviceLabel.selectedDetail(text) : colour(.metaText),
                tile: selected ? SecurityDeviceLabel.selectedTile(text) : colour(.glyphTileFill),
                seal: selected ? text : colour(.securityMark)))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
