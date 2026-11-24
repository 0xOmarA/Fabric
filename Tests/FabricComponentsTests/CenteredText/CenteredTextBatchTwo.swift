import AppKit
import FabricComponents

/// The second batch of the pending one-line components: the search page's filter chip, the transcript's date pill and
/// the jump capsule.
extension Specimen {
    /// Every specimen of the second batch.
    static var batchTwo: [Specimen] {
        [filterChip, datePill, jumpCapsule]
    }

    /// A search filter chip (the face the search page draws for "from:", "in:", "has a link").
    static var filterChip: Specimen {
        twin("search-filter-chip", CGSize(width: 140, height: 28)) { ink in
            FilterChipProbeView(ink: ink)
        }
    }

    /// The transcript's date pill on its divider, shown inside its host as the transcript and the pill's own gallery do.
    static var datePill: Specimen {
        var specimen = twin("date-pill", CGSize(width: 320, height: 41)) { ink in
            let host = FlippedProbeView(frame: CGRect(x: 0, y: 0, width: 320, height: 41))
            let pill = DatePillView(metrics: DatePillMetrics(dividerHeight: 41, pillHeight: 24), font: CenteredTextProbe.lato(13, .bold), chevron: nil) { _ in
                DatePillPalette(ink: ink, fill: .windowBackgroundColor, edge: .separatorColor)
            }
            pill.frame = host.bounds
            host.addSubview(pill)
            pill.show(pill.divider(label: CenteredTextProbe.sample))
            // A divider hides the pill's glass material, but an offscreen draw of a glass effect view still paints its
            // labels at the origin; the window never shows them, so the hidden glass is taken out of the drawing.
            for glass in pill.subviews where glass is NSGlassEffectView && glass.isHidden {
                glass.removeFromSuperview()
            }
            return host
        }
        specimen.box = { host in
            (host.subviews.first as? DatePillView)?.divider(label: CenteredTextProbe.sample).pill?.frame ?? host.bounds
        }
        return specimen
    }

    /// The transcript's jump capsule ("Jump to newest").
    static var jumpCapsule: Specimen {
        twin("glass-jump-capsule", CGSize(width: 130, height: 28)) { ink in
            let capsule = GlassJumpCapsule(font: CenteredTextProbe.lato(13), height: 28, symbolPosition: .trailing)
            capsule.show(text: CenteredTextProbe.sample, symbol: nil, spoken: "", toolTip: "", ink: ink, fill: .windowBackgroundColor)
            return capsule
        }
    }
}

/// A view drawing one search filter chip in its bounds, as the search page's chip view does.
final class FilterChipProbeView: NSView {
    /// The words' ink.
    private let ink: NSColor
    /// The face drawn.
    private let face = SearchFilterChipFace(
        metrics: .init(inset: 10, symbol: 13, symbolGap: 6, mark: 9, disclosureGap: 5, removalGap: 6, radius: 6, stroke: 1),
        font: CenteredTextProbe.lato(13, .semibold))

    /// A chip whose words are drawn in `ink`.
    init(ink: NSColor) {
        self.ink = ink
        super.init(frame: .zero)
    }

    /// Built in code only.
    required init?(coder: NSCoder) { nil }

    /// Drawn from the top, as the search page is.
    override var isFlipped: Bool { true }

    /// The chip over the whole bounds.
    override func draw(_ dirtyRect: NSRect) {
        face.draw(in: bounds, words: CenteredTextProbe.sample, end: nil, images: (nil, nil), rightToLeft: false, ink: ink, fill: .systemBlue, edge: nil)
    }
}
