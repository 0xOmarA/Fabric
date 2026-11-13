import ScreenCaptureKit

func ask() {
    // SCShareableContent in a comment is not a call
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { _, _ in }
    _ = CGRequestScreenCaptureAccess()
}
