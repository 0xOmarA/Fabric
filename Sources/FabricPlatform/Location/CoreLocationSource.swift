package import FabricCore
internal import CoreLocation
package import FabricRuntime

/// The app's location source over Core Location (R084; `LocationSource`): one `requestLocation()` per fix, never
/// tracking. A user who was never asked is asked first (`requestWhenInUseAuthorization`, with the bundle's
/// `NSLocationUsageDescription`, which says the location is sent only when the user picks Location in a conversation).
/// The fix is waited for at most `LocationLimits.fix` on the injected clock; its horizontal accuracy becomes the
/// message's `u=`, its altitude only when Core Location reports a vertical accuracy.
///
/// Asking shows the system's permission prompt, so no automated test runs this adapter: tests and the test host inject
/// `FixedLocationSource` instead, and this path is listed as not run.
///
/// ```swift
/// let location = CoreLocationSource(time: environment.time)
/// ```
package struct CoreLocationSource: LocationSource {
    /// The manager and the request in flight, on the main actor where Core Location delivers.
    private let requests: CoreLocationRequests
    /// The clocks the fix's limit is measured on.
    private let time: TimeSource

    /// A source whose fixes wait on `time`. Core Location's manager is made on the main actor at the first use, so making
    /// the source asks nothing of the system.
    package init(time: TimeSource) {
        requests = CoreLocationRequests()
        self.time = time
    }

    /// The user's answer so far, without asking.
    package func authorization() async -> LocationAuthorization {
        await requests.authorization
    }

    /// One fix within `LocationLimits.fix`, asking for permission first when the user was never asked.
    package func oneFix() async -> LocationFixOutcome {
        switch await requests.begin() {
        case .answered(let outcome):
            return outcome
        case .waiting(let signal, let generation):
            let clock = OpenedClock.continuous(of: time)
            switch await clock.wait(for: LocationLimits.fix, or: signal, since: generation) {
            case .signalled:
                return await requests.finished()
            case .deadline, .cancelled:
                await requests.abandon()
                return .failed(.timedOut)
            }
        }
    }
}

/// Core Location's manager and the one request in flight. Core Location calls the delegate on the main thread's run
/// loop, where the manager was made.
@MainActor
final class CoreLocationRequests: NSObject, CLLocationManagerDelegate {
    /// The manager, once made.
    private var made = CoreLocationManager.notMade
    /// Notified when the request in flight ends.
    private let signal = WakeSignal()
    /// The request in flight, if any.
    private var request = CoreLocationRequest.idle

    /// Requests without a manager yet.
    nonisolated override init() {
        super.init()
    }

    /// The manager, made with this object as its delegate at the first use.
    private var manager: CLLocationManager {
        if case .made(let manager) = made {
            return manager
        }
        let manager = CLLocationManager()
        manager.delegate = self
        made = .made(manager)
        return manager
    }

    /// The user's answer so far.
    var authorization: LocationAuthorization {
        Self.authorization(of: manager.authorizationStatus)
    }

    /// Starts a fix: answered at once when the user refused, else waiting for the signal from its generation now.
    func begin() -> CoreLocationStart {
        let generation = signal.generation
        switch (request, authorization) {
        case (.waitingForPermission, _), (.locating, _):
            return .waiting(signal, generation)
        case (.idle, .denied), (.idle, .restricted), (.done, .denied), (.done, .restricted):
            return .answered(.refused(authorization))
        case (.idle, .notDetermined), (.done, .notDetermined):
            request = .waitingForPermission
            manager.requestWhenInUseAuthorization()
            return .waiting(signal, generation)
        case (.idle, .authorized), (.done, .authorized):
            request = .locating
            manager.requestLocation()
            return .waiting(signal, generation)
        }
    }

    /// The outcome of the request that ended.
    func finished() -> LocationFixOutcome {
        guard case .done(let outcome) = request else {
            return .failed(.unavailable)
        }
        return outcome
    }

    /// The fix's limit passed: the request in flight is dropped.
    func abandon() {
        manager.stopUpdatingLocation()
        request = .idle
    }

    /// Ends the request with `outcome`.
    private func finish(_ outcome: LocationFixOutcome) {
        request = .done(outcome)
        signal.notify()
    }

    /// The user answered the prompt: a fix is requested once allowed, the request ends refused otherwise.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard case .waitingForPermission = request else {
                return
            }
            switch authorization {
            case .notDetermined:
                break
            case .denied, .restricted:
                finish(.refused(authorization))
            case .authorized:
                request = .locating
                self.manager.requestLocation()
            }
        }
    }

    /// A position arrived.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            return
        }
        let fix = LocationFix(
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            altitude: location.verticalAccuracy > 0 ? .meters(location.altitude) : .unknown, accuracy: max(location.horizontalAccuracy, 0))
        MainActor.assumeIsolated {
            guard case .locating = request else {
                return
            }
            finish(.fix(fix))
        }
    }

    /// Core Location could not determine the position, or the user withdrew permission meanwhile.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let refused = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated {
            guard case .locating = request else {
                return
            }
            finish(refused ? .refused(.denied) : .failed(.unavailable))
        }
    }

    /// Fabric's state of a Core Location authorization status.
    private static func authorization(of status: CLAuthorizationStatus) -> LocationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted: .restricted
        case .authorizedAlways, .authorizedWhenInUse: .authorized
        @unknown default: .denied
        }
    }
}

/// How starting a fix went.
enum CoreLocationStart: Sendable {
    /// Already decided.
    case answered(LocationFixOutcome)
    /// Waiting for the signal to move past the generation.
    case waiting(WakeSignal, Int)
}

/// Whether Core Location's manager was made.
private enum CoreLocationManager {
    /// Not yet.
    case notMade
    /// This manager.
    case made(CLLocationManager)
}

/// The request in flight.
private enum CoreLocationRequest {
    /// None.
    case idle
    /// Waiting for the user's answer to the prompt.
    case waitingForPermission
    /// Waiting for Core Location's position.
    case locating
    /// Ended with this outcome.
    case done(LocationFixOutcome)
}
