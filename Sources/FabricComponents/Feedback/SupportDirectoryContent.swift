package import AppKit
package import SwiftUI

/// The screen's resolved state of a support directory read (DESIGN 3.30.6).
nonisolated package enum SupportDirectoryPhase: CaseIterable, Equatable, Sendable {
    /// The initial read has not passed the short loading delay.
    case waiting
    /// The read is still pending after the delay.
    case loading
    /// The server supplied contacts.
    case results
    /// The server has no usable contacts.
    case empty
    /// The server did not answer successfully.
    case failed
    /// Known contacts are displayed with an offline explanation.
    case offlineCached
    /// There are no cached contacts to display while offline.
    case offlineEmpty
}

/// Resolved tones for the two cards shown during a support read.
package struct SupportDirectoryLoadingLook {
    /// The rows use C38's static skeleton ink.
    let bars: NSColor
    /// The contact surface that will replace the skeleton.
    let fill: Color
    /// The contact surface's edge.
    let edge: Color

    /// Keeps account and appearance choices outside the layout.
    package init(bars: NSColor, fill: Color, edge: Color) {
        self.bars = bars
        self.fill = fill
        self.edge = edge
    }
}

/// The shared contact card geometry.
private enum SupportDirectoryMetrics {
    /// The card’s rounded edge.
    static let radius: CGFloat = 12
    /// The padding inside a card.
    static let padding: CGFloat = 12
    /// The clearance between consecutive cards.
    static let gap: CGFloat = 12
}

/// The support sheet's body modes. The caller supplies the actual copy, cards and enabled controls.
package struct SupportDirectoryContent<Cards: View, Notice: View>: View {
    /// The source state, before it becomes a visual presentation.
    private let phase: SupportDirectoryPhase
    /// The resolved static placeholder and contact-card tones.
    private let loading: SupportDirectoryLoadingLook
    /// The displayed contact and support-page cards.
    private let cards: Cards
    /// The current suspension, offline, empty or failure wording.
    private let notice: Notice

    /// Follows C67's 520 pt dialog and shared card and state implementations.
    package init(
        phase: SupportDirectoryPhase, loading: SupportDirectoryLoadingLook, @ViewBuilder notice: () -> Notice, @ViewBuilder cards: () -> Cards
    ) {
        self.phase = phase
        self.loading = loading
        self.notice = notice()
        self.cards = cards()
    }

    /// A bounded scroll lets every offered contact stay reachable.
    @ViewBuilder package var body: some View {
        switch phase {
        case .waiting:
            Color.clear.frame(width: Self.measure, height: 0).accessibilityHidden(true)
        case .loading:
            loadingCards
        case .empty:
            notice.frame(maxWidth: .infinity, minHeight: Self.emptyHeight, alignment: .center)
        case .failed, .offlineEmpty:
            notice.frame(maxWidth: .infinity, alignment: .leading)
        case .results, .offlineCached:
            ViewThatFits(in: .vertical) {
                directory.fixedSize(horizontal: false, vertical: true)
                ScrollView { directory }.frame(height: Self.scrollLimit)
            }
            .frame(maxHeight: Self.scrollLimit)
        }
    }

    /// Both fitting and scrolling presentations use the same ordered list.
    private var directory: some View {
        VStack(alignment: .leading, spacing: SupportDirectoryMetrics.gap) {
            notice
            cards
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The static rows sit in the same two card-shaped surfaces they stand for.
    private var loadingCards: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: SupportDirectoryMetrics.gap) {
                ForEach(0 ..< SupportDirectorySkeleton.cardCount, id: \.self) { _ in
                    let card = RoundedRectangle(cornerRadius: SupportDirectoryMetrics.radius)
                    card.fill(loading.fill).overlay { card.strokeBorder(loading.edge) }
                        .frame(height: SupportDirectorySkeleton.cardHeight)
                }
            }
            .accessibilityHidden(true)
            SupportDirectorySkeleton(ink: loading.bars)
        }
        .frame(width: Self.measure, height: SupportDirectorySkeleton.height)
    }

    /// Inner measure of the standard C67 sheet.
    private static var measure: CGFloat { SheetShellSize.standard.width - 2 * SheetShellMetrics.padding }
    /// Height reserved by the centered absence line.
    private static var emptyHeight: CGFloat { 80 }
    /// The visible contact column before it scrolls.
    private static var scrollLimit: CGFloat { 360 }
}

/// A support contact or page card within the sheet.
package struct SupportDirectoryCard<Rows: View>: View {
    /// The visible role or section name.
    private let title: String
    /// The app's resolved role-heading ink.
    private let titleInk: Color
    /// Each eligible method of reaching this contact, in display order.
    private let rows: Rows
    /// The spoken contact with its details.
    private let spoken: String
    /// The app's card fill and outline.
    private let fill: Color
    /// The card's edge tone.
    private let edge: Color

    /// Adopts the resolved appearance and rows without knowing the account.
    package init(title: String, titleInk: Color, spoken: String, fill: Color, edge: Color, @ViewBuilder rows: () -> Rows) {
        self.spoken = spoken
        self.fill = fill
        self.edge = edge
        self.title = title
        self.titleInk = titleInk
        self.rows = rows()
    }

    /// Keeps the card's contact details together for VoiceOver.
    package var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            Text(title).font(Self.headingFont).foregroundStyle(titleInk)
            rows
        }
        .padding(SupportDirectoryMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: SupportDirectoryMetrics.radius))
        .overlay { RoundedRectangle(cornerRadius: SupportDirectoryMetrics.radius).strokeBorder(edge).allowsHitTesting(false) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken)
    }

    /// DESIGN 3.30.6 uses a 14 pt bold role heading.
    private static var headingFont: Font { .system(size: 14, weight: .bold) }
    /// The space between the title and each value row.
    private static var gap: CGFloat { 8 }
}

/// A contact method's label and selectable value, with its optional trailing action.
package struct SupportDirectoryField<Label: View, Value: View, Action: View>: View {
    /// The kind of value.
    private let label: Label
    /// The actual address or account.
    private let value: Value
    /// The allowed action.
    private let action: Action

    /// A row in the native reading and keyboard order.
    package init(@ViewBuilder label: () -> Label, @ViewBuilder value: () -> Value, @ViewBuilder action: () -> Action) {
        self.label = label()
        self.value = value()
        self.action = action()
    }

    /// Address and method stay paired, with any button at the trailing edge.
    package var body: some View {
        HStack(spacing: Self.gap) {
            label
            value
            Spacer(minLength: Self.gap)
            action
        }
    }

    /// A shared margin between field elements in the card.
    private static var gap: CGFloat { 8 }
}

/// Two cards of two loading rows, rendered by the C38 skeleton component.
package struct SupportDirectorySkeleton: NSViewRepresentable {
    /// The support directory reserves two cards while it reads.
    package static let cardCount = 2
    /// Each skeleton card contains two 8 pt rows.
    package static let cardHeight: CGFloat = 52
    /// Two cards and one shared gap.
    package static var height: CGFloat { CGFloat(cardCount) * cardHeight + SupportDirectoryMetrics.gap }
    /// The resolved skeleton role.
    private let ink: NSColor

    /// The static skeleton's current ink.
    package init(ink: NSColor) {
        self.ink = ink
    }

    /// Two measured card pitches, each with two static rows.
    package static var shapes: [SkeletonPlaceholderShape] {
        [12, 36, 76, 100].map { top in
            SkeletonPlaceholderShape(frame: CGRect(x: 12, y: top, width: 176, height: 8), radius: 4)
        }
    }

    /// Uses the C38 renderer and its accessible loading group.
    package func makeNSView(context: Context) -> SkeletonPlaceholderView {
        SkeletonPlaceholderView(
            shapes: Self.shapes, fade: .none, label: "Loading",
            frame: CGRect(x: 0, y: 0, width: SheetShellSize.standard.width - 2 * SheetShellMetrics.padding, height: Self.height),
            ink: { _ in ink })
    }

    /// Reinstalls the resolved ink when the surrounding appearance changes.
    package func updateNSView(_ view: SkeletonPlaceholderView, context: Context) {
        view.updateInk { _ in ink }
    }
}
