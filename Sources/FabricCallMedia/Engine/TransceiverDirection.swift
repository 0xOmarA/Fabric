internal import FabricCore
internal import FabricWebRTCAudio
internal import Foundation
internal import os
internal import WebRTC

/// Changes a transceiver's direction, the one WebRTC call hold needs.
///
/// `RTCRtpTransceiver` exposes its direction read-only; the only setter is `setDirection:error:`, which returns nothing
/// and reports a refusal through an `NSError **` out-pointer. FabricWebRTCAudio declares that convention
/// (`FabricTransceiverDirection`), so Swift imports the setter as `changeDirection(to:) throws` and no pointer appears
/// here. The error is only logged: the direction applies to the next offer, and a refusal (a stopped transceiver)
/// leaves the offer as it was, which the negotiation then carries.
@MainActor
enum TransceiverDirection {
    /// Sets `transceiver`'s direction for the next offer.
    static func set(_ direction: RTCRtpTransceiverDirection, on transceiver: RTCRtpTransceiver) {
        do {
            try transceiver.changeDirection(to: direction)
        } catch {
            Log.voip.notice("a transceiver refused a direction change")
        }
    }
}
