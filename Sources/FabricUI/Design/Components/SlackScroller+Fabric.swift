internal import AppKit
package import FabricComponents

/// Slack's scroll bar in Fabric's inks.
extension SlackScroller {
    /// Makes every scroller made from now on take Fabric's thumb ink.
    package static func useFabricInks() {
        defaultKnobInk = FabricColor.color(.scrollerThumb)
        trackInks = TrackInks(track: FabricColor.color(.scrollerTrack), edge: FabricColor.color(.scrollerTrackEdge), thumb: FabricColor.color(.scrollerTrackThumb),
                              end: FabricColor.color(.scrollerTrackEnd))
    }
}
