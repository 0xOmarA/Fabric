package import AppKit

/// The viewer's zoom (C71): the scale of the picture against its actual size (one image pixel per point), between the
/// fitted size or actual size, whichever is smaller, and 800 percent.
nonisolated package struct MediaViewerZoom: Sendable, Equatable {
    /// The steps ⌘+ and ⌘− move through, as fractions of actual size.
    package static let steps: [CGFloat] = [0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75, 1, 1.5, 2, 3, 4, 6, 8]
    /// The largest scale.
    package static let maximum: CGFloat = 8
    /// The closest two scales are taken as the same: a step reached by a pinch to within this counts as that step.
    private static let tolerance: CGFloat = 0.001
    /// Fit is a stop of its own. Omit a preset less than ten percent above it
    /// in both directions so a press makes a visible change and reverses cleanly.
    private var firstPreset: CGFloat { minimum * 1.10 }

    /// The picture's actual size in points.
    package let picture: CGSize
    /// The space the picture is shown in.
    package let area: CGSize
    /// The scale now.
    package private(set) var scale: CGFloat

    /// A zoom of `picture` in `area`, fitted.
    package init(picture: CGSize, area: CGSize) {
        self.picture = picture
        self.area = area
        scale = Self.fittedScale(picture: picture, area: area)
    }

    /// The fitted scale: actual size, or smaller to fit the area, never enlarged.
    package static func fittedScale(picture: CGSize, area: CGSize) -> CGFloat {
        guard picture.width > 0, picture.height > 0, area.width > 0, area.height > 0 else {
            return 1
        }
        return min(1, area.width / picture.width, area.height / picture.height)
    }

    /// The fitted scale of this picture in this area.
    package var fitted: CGFloat {
        Self.fittedScale(picture: picture, area: area)
    }

    /// The smallest scale: the fitted size or actual size, whichever is smaller.
    package var minimum: CGFloat {
        min(fitted, 1)
    }

    /// Whether the picture shows fitted.
    package var isFitted: Bool {
        abs(scale - fitted) < Self.tolerance
    }

    /// Whether the picture is larger than the area, so it pans.
    package var overfills: Bool {
        picture.width * scale > area.width + Self.tolerance || picture.height * scale > area.height + Self.tolerance
    }

    /// Whether Zoom In can act.
    package var canZoomIn: Bool {
        scale < Self.maximum - Self.tolerance
    }

    /// Whether Zoom Out can act.
    package var canZoomOut: Bool {
        scale > minimum + Self.tolerance
    }

    /// ⌘+: the next step above the scale, at most the maximum.
    package mutating func zoomIn() {
        let next = Self.steps.first { $0 >= firstPreset && $0 > scale + Self.tolerance } ?? Self.maximum
        scale = clamped(next)
    }

    /// ⌘−: the next step below the scale, at least the minimum.
    package mutating func zoomOut() {
        scale = Self.steps.last { $0 >= firstPreset && $0 < scale - Self.tolerance } ?? minimum
    }

    /// ⌘0: actual size.
    package mutating func actualSize() {
        scale = clamped(1)
    }

    /// ⌘9: fitted.
    package mutating func fit() {
        scale = fitted
    }

    /// A double click: fitted and actual size, or fitted and 200 percent where those are the same.
    package mutating func toggle() {
        if isFitted {
            scale = clamped(abs(fitted - 1) < Self.tolerance ? 2 : 1)
        } else {
            scale = fitted
        }
    }

    /// A pinch or a magnification the scroll view asked for: `proposed`, kept within the limits.
    package mutating func set(_ proposed: CGFloat) {
        scale = clamped(proposed)
    }

    /// Where `zoom`'s scale sits on the zoom slider, from 0 at the minimum to 1 at the maximum, on a log scale.
    package static func sliderPosition(of zoom: MediaViewerZoom) -> Double {
        let low = log(zoom.minimum), high = log(maximum)
        guard high > low else { return 0 }
        return Double(min(max((log(zoom.scale) - low) / (high - low), 0), 1))
    }

    /// The scale at `position` on the zoom slider of `zoom`.
    package static func scale(atSliderPosition position: Double, of zoom: MediaViewerZoom) -> CGFloat {
        let low = log(zoom.minimum), high = log(maximum)
        return exp(low + (high - low) * CGFloat(min(max(position, 0), 1)))
    }

    /// The same zoom for a new area (the window resized): a fitted picture stays fitted, any other keeps its scale
    /// within the new limits.
    package func resized(to newArea: CGSize) -> MediaViewerZoom {
        var zoom = MediaViewerZoom(picture: picture, area: newArea)
        if !isFitted {
            zoom.set(scale)
        }
        return zoom
    }

    /// `value` within the minimum and the maximum.
    private func clamped(_ value: CGFloat) -> CGFloat {
        min(Self.maximum, max(minimum, value))
    }
}
