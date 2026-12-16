internal import FabricNotify

/// The names of the permission states on the command line and in control lines.
enum AuthorizationName {
    /// The state a name stands for.
    static func value(of text: String) -> PresenterAuthorization? {
        switch text {
        case "authorized": .authorized
        case "alertsOff": .alertsOff
        case "denied": .denied
        case "notDetermined": .notDetermined
        default: nil
        }
    }
}
