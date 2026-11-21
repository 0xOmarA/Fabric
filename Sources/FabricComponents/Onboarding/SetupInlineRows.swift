package import AppKit

/// The measured secondary rows of the sign-in and first-run forms (DESIGN 3.22.2 and 3.22.12).
@MainActor
package enum SetupInlineRows {
    /// Space between a registration lead-in and its link on a shared line.
    private static let registrationGap: CGFloat = 2
    /// Space between an agreement's checkbox and its policy link.
    private static let agreementGap: CGFloat = 4
    /// The uncommon-methods link's chevron.
    package static let menuChevron: CGFloat = 9
    /// The position of a native pop-up menu below its link.
    package static let menuClearance: CGFloat = 4

    /// Places a fixed-size part at a native alignment, measured independently of the width offered to the column.
    package static func aligned(
        _ kind: SetupRowKind, view: NSView, size: CGSize, alignment: NSTextAlignment, place: ((CGRect) -> Void)? = nil
    ) -> SetupRow {
        SetupRow(kind: kind, height: size.height, views: [view]) { frame in
            let x: CGFloat
            switch alignment {
            case .right: x = frame.maxX - size.width
            case .center: x = frame.midX - size.width / 2
            default: x = frame.minX
            }
            let slot = CGRect(x: x.rounded(), y: frame.minY, width: size.width, height: size.height)
            if let place {
                place(slot)
            } else {
                view.frame = slot
            }
        }
    }

    /// Centres the lead-in and link as a single line, or stacks them when they do not fit together.
    package static func registration(_ lead: SetupFormLabel, link: NSButton, width: CGFloat) -> SetupRow {
        let size = link.intrinsicContentSize
        let leadWidth = min(lead.unwrappedWidth, width)
        let leadHeight = lead.height(forColumnWidth: leadWidth)
        let oneLine = leadWidth + registrationGap + size.width <= width
        let height = oneLine ? max(size.height, leadHeight) : leadHeight + size.height
        return SetupRow(kind: .createAccount, height: height, views: [lead, link]) { frame in
            if oneLine {
                let x = (frame.midX - (leadWidth + registrationGap + size.width) / 2).rounded()
                lead.frame = CGRect(x: x, y: frame.minY + (height - leadHeight) / 2, width: leadWidth, height: leadHeight)
                link.frame = CGRect(
                    x: x + leadWidth + registrationGap, y: frame.minY + (height - size.height) / 2, width: size.width, height: size.height)
            } else {
                let fittedLinkWidth = min(size.width, frame.width)
                lead.frame = CGRect(x: (frame.midX - leadWidth / 2).rounded(), y: frame.minY, width: leadWidth, height: leadHeight)
                link.frame = CGRect(
                    x: (frame.midX - fittedLinkWidth / 2).rounded(), y: frame.minY + leadHeight, width: fittedLinkWidth, height: size.height)
            }
        }
    }

    /// Keeps the policy link and independently actionable checkbox in reading order on one row.
    package static func agreement(_ checkbox: NSButton, link: NSButton) -> SetupRow {
        let boxSize = checkbox.intrinsicContentSize
        let linkSize = link.intrinsicContentSize
        return SetupRow(kind: .checkbox, height: boxSize.height, views: [checkbox, link]) { frame in
            checkbox.frame = CGRect(origin: frame.origin, size: boxSize)
            link.frame = CGRect(
                x: checkbox.frame.maxX + agreementGap, y: (frame.minY + (boxSize.height - linkSize.height) / 2).rounded(),
                width: linkSize.width, height: linkSize.height)
        }
    }
}
