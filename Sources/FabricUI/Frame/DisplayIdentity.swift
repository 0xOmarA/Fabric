package import AppKit
package import FabricPlatform

extension PlacementScreen {
    /// A persistent identifier for restoring a window on the same physical display.
    ///
    /// Safety: Core Graphics returns a retained CFUUID or nil. Consume its one retain here and return a Swift string.
    package static func identifier(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let uuid = unsafe CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
