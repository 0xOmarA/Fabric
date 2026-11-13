internal import CoreGraphics
internal import ScreenCaptureKit

/// The one unsafe call of the driver's capture (backbone 1.6, CR-W14-56): `SCStreamConfiguration.colorSpaceName` is
/// a `CFString` property the SDK imports as an unsafe construct, so setting it lives in this island file.
///
/// Left to its default, ScreenCaptureKit tags a capture with the display's own profile while its pixels are in
/// Display P3: on the owner's Studio Display the backdrop drawn as sRGB #1F4FD8 came back as #3867D9 after conversion,
/// and the field's #49144A as #5C215C, so no check could compare a capture with the colours the window drew. Asked for
/// sRGB, ScreenCaptureKit converts the window's pixels itself.
///
/// Safety: the property is `assign` and keeps the name without retaining it; `CGColorSpace.sRGB` is a constant that
/// lives as long as the process.
nonisolated enum CaptureColourIsland {
    /// Makes `configuration` deliver its image in sRGB.
    static func deliverSRGB(_ configuration: SCStreamConfiguration) {
        unsafe configuration.colorSpaceName = CGColorSpace.sRGB
    }
}
