/// DESIGN.md 5.5 `CustomViewAudit` over one render's sidecar: every view class in the window is the system's (AppKit,
/// SwiftUI or another framework under `/System`), or one of the design system's components that DESIGN.md 2.1 lists,
/// or listed by a package's registered list with a reason. An unlisted subclass is how a surface package would draw
/// its own version of something the system or the design system already draws.
package enum CustomViewAudit {
    /// The findings of `sidecar` against `catalog`, one per view whose class is not allowed, in view order.
    package static func findings(in sidecar: RenderSidecar, catalog: CustomViewCatalog) -> [DesignFinding] {
        sidecar.views.compactMap { view in
            switch view.origin {
            case .system:
                return nil
            case .app:
                guard !catalog.lists(view.className) else {
                    return nil
                }
                return DesignFinding(audit: .customView, render: sidecar.render, view: view.id, problem: .unlistedView(className: view.className))
            }
        }
    }
}

/// The custom view classes a render may hold: DESIGN.md 2.1's components and each package's registered list.
package struct CustomViewCatalog: Sendable, Equatable {
    /// Every listed class.
    package let entries: [ListedView]

    /// A catalog of `entries`.
    package init(entries: [ListedView]) {
        self.entries = entries
    }

    /// Whether `className` (module-qualified) is listed.
    package func lists(_ className: String) -> Bool {
        entries.contains { $0.className == className }
    }

    /// This catalog with `more` entries, a package's registered list.
    package func adding(_ more: [ListedView]) -> CustomViewCatalog {
        CustomViewCatalog(entries: entries + more)
    }

    /// The components of DESIGN.md 2.1 and 2.11, which W14.16 builds in `Sources/FabricUI/Design/` (revision 3): the
    /// views among them. Renderers (`MonogramRenderer`, `FieldPainter`) are no views and need no entry; revision 2's
    /// bubble, tapback and glass-circle views left with their code (CR-W14-51).
    package static let designSystem = CustomViewCatalog(
        entries: [
            "AvatarView", "MemberStackView", "CountTileView", "FacepileView", "CountPillView", "UnreadDotView", "TypingDotsView", "FieldView",
            "ListWashView", "FloatingCardView", "BannerCardView", "TextStateView", "ListStateView", "FullPageStateView", "SkeletonView",
            "LocalNoticeBandView", "ContentButton", "SheetHeaderView", "SheetTabsView", "ContentCardView",
            "ToastView", "NewMessagesCapsule", "CardEdgeOverlay", "TintedPushButton", "DecorativeImageView",
        ].map { ListedView(className: "FabricUI." + $0, listedBy: .designSystem, reason: "a shared component of DESIGN.md 2.1") } + [
            ListedView(className: "FabricComponents.FlippedFormDocumentView", listedBy: .designSystem, reason: "the shared flipped form container"),
            ListedView(className: "FabricComponents.InlineNoticeView", listedBy: .designSystem, reason: "the shared C69 inline notice"),
        ])
}

/// One listed custom view class.
package struct ListedView: Sendable, Equatable {
    /// The module-qualified class name (`FabricUI.AvatarView`).
    package let className: String
    /// Who listed it.
    package let listedBy: ViewLister
    /// Why the system's views do not serve.
    package let reason: String

    /// An entry from its parts.
    package init(className: String, listedBy: ViewLister, reason: String) {
        self.className = className
        self.listedBy = listedBy
        self.reason = reason
    }
}

/// Who listed a custom view class.
package enum ViewLister: Sendable, Equatable {
    /// DESIGN.md 2.1, the design system.
    case designSystem
    /// A wave 14 package's registered list, by its PLAN identifier (`W14.5`).
    case package(String)
}
