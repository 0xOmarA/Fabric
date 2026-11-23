/// Identifiers as Fabric's log lines name them, so a line survives the export's secret scan
/// (`LogExportSecretScanner`, which replaces any run of 32 or more mixed-case letters and digits as a token) and still
/// tells the person which device it means.
///
/// A device ID of up to 24 characters (a server's usual ten capitals, a client's own choice) is written whole. A longer
/// one (a dehydrated device is named by the base64 of its key, 43 characters) is written as its first 12 and last 4
/// characters around an ellipsis: unique enough to find in the person's device list, and never token-shaped.
///
/// ```swift
/// Log.crypto.notice("device \(LoggedIdentifier.device(id.rawValue), privacy: .public) gets no room keys")
/// ```
package enum LoggedIdentifier {
    /// The longest device ID written whole.
    package static let wholeDeviceLimit = 24

    /// `device` as a log line names it.
    package static func device(_ device: String) -> String {
        guard device.count > wholeDeviceLimit else {
            return device
        }
        return String(device.prefix(12)) + "…" + String(device.suffix(4))
    }
}
