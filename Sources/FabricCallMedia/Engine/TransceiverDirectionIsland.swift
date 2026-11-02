internal import FabricCore
internal import Foundation
internal import os
internal import WebRTC

/// Changes a transceiver's direction, the one WebRTC call hold needs (BB 1.6 island file).
///
/// `RTCRtpTransceiver` exposes its direction read-only; the only setter is `setDirection:error:`, whose `NSError **`
/// out-pointer Swift imports as an `NSErrorPointer`, which strict memory safety marks unsafe. The error is read here
/// and only logged: the direction applies to the next offer, and a refusal (a stopped transceiver) leaves the offer
/// as it was, which the negotiation then carries.
@MainActor
enum TransceiverDirection {
    /// Sets `transceiver`'s direction for the next offer.
    static func set(_ direction: RTCRtpTransceiverDirection, on transceiver: RTCRtpTransceiver) {
        var error: NSError?
        unsafe transceiver.setDirection(direction, error: &error)
        if error != nil {
            Log.voip.notice("a transceiver refused a direction change")
        }
    }
}
