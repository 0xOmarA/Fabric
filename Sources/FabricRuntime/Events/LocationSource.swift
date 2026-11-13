/// One reading of where this Mac is, for a one-off location message (DESIGN 4.4 "Add menu > Location sends a one-off
/// location"; `m.room.message$m.location.yaml`; R084). The composition root injects the source: Core Location in the app
/// (`CoreLocationSource`, FabricPlatform), a fixed position wherever the system must not be asked (tests, the test
/// host), so the send path is exercised without a permission prompt.
///
/// A source reports whether the user allowed location, and makes one fix: it asks for permission when the user has not
/// been asked, waits at most `LocationSource.limit` for the fix, and reports its accuracy, which the message carries as
/// the `geo:` URI's `u=`. It never tracks: each send asks once.
///
/// ```swift
/// switch await source.oneFix() {
/// case .fix(let fix): send(fix)
/// case .refused(let authorization): explain(authorization)
/// case .failed(let failure): explain(failure)
/// }
/// ```
nonisolated package protocol LocationSource: Sendable {
    /// Whether the user allowed this app to read the location, without asking.
    func authorization() async -> LocationAuthorization
    /// One fix, asking for permission first when the user was never asked.
    func oneFix() async -> LocationFixOutcome
}

/// The limits every location source keeps.
nonisolated package enum LocationLimits {
    /// The longest a fix is waited for: Core Location's one-shot request may take a while indoors, and the user is waiting
    /// on the Add menu.
    package static let fix = Duration.seconds(15)
}

/// Whether the user allowed location (Core Location's authorization states).
nonisolated package enum LocationAuthorization: Sendable, Hashable {
    /// The user was never asked: a fix asks first.
    case notDetermined
    /// The user refused, in the prompt or in System Settings.
    case denied
    /// Location is not available to this user (a policy or parental restriction).
    case restricted
    /// The user allowed it.
    case authorized
}

/// One position of this Mac.
nonisolated package struct LocationFix: Sendable, Hashable {
    /// Degrees north.
    package let latitude: Double
    /// Degrees east.
    package let longitude: Double
    /// The height above the WGS-84 ellipsoid, when the fix has one.
    package let altitude: LocationAltitude
    /// The radius in meters the position lies within (Core Location's horizontal accuracy).
    package let accuracy: Double

    /// A fix from its parts.
    package init(latitude: Double, longitude: Double, altitude: LocationAltitude, accuracy: Double) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.accuracy = accuracy
    }
}

/// The altitude of a fix.
nonisolated package enum LocationAltitude: Sendable, Hashable {
    /// The fix has none (no vertical accuracy).
    case unknown
    /// This many meters above the WGS-84 ellipsoid.
    case meters(Double)
}

/// How asking for one fix ended.
nonisolated package enum LocationFixOutcome: Sendable, Hashable {
    /// The position.
    case fix(LocationFix)
    /// The user has not allowed location; nothing was read.
    case refused(LocationAuthorization)
    /// Location is allowed but no fix came.
    case failed(LocationFailure)
}

/// Why an allowed fix did not come.
nonisolated package enum LocationFailure: Sendable, Hashable {
    /// No fix within `LocationLimits.fix`.
    case timedOut
    /// Core Location could not determine the position (no Wi-Fi, location services off).
    case unavailable
}

/// A source that always answers the same: the given fix, refusal or failure. It never asks the system, so tests and the
/// test host send a location without a permission prompt.
///
/// ```swift
/// let source = FixedLocationSource(.fix(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 35)))
/// ```
nonisolated package struct FixedLocationSource: LocationSource {
    /// The answer to every fix.
    private let outcome: LocationFixOutcome

    /// A source answering `outcome`.
    package init(_ outcome: LocationFixOutcome) {
        self.outcome = outcome
    }

    /// A source whose every fix is at `latitude`, `longitude` within `accuracy` metres, with no altitude.
    package static func at(latitude: Double, longitude: Double, accuracy: Double) -> FixedLocationSource {
        FixedLocationSource(.fix(LocationFix(latitude: latitude, longitude: longitude, altitude: .unknown, accuracy: accuracy)))
    }

    /// Authorized for a fix or a failure, the refusal's state otherwise.
    package func authorization() async -> LocationAuthorization {
        switch outcome {
        case .fix, .failed: .authorized
        case .refused(let authorization): authorization
        }
    }

    /// The fixed answer.
    package func oneFix() async -> LocationFixOutcome {
        outcome
    }
}
