package import FabricCore
internal import FabricJSON

/// The guest upgrade's registration body (EI 1.36 step 2, `guest_access.md` "Client behaviour"): `POST /register` with
/// `guest_access_token`, `username` set to the guest's localpart, the password and `device_id` set to the guest's device.
///
/// `registration.yaml`'s schema lacks `guest_access_token` (EI S12), so the generated `RegisterRequest` has no member for
/// it; it travels in the request's `extensions`, which encode verbatim. This is the one file that puts a guest's access
/// token into a body (scripts/reveal-allowlist.txt).
///
/// ```swift
/// let body = RegisterRequest.guestUpgrade(guestAccessToken: token, username: "4", password: password, deviceId: device, auth: nil)
/// ```
extension RegisterRequest {
    /// The body of one `/register` exchange of an upgrade; `auth` answers the UIA stage in hand.
    package static func guestUpgrade(
        guestAccessToken: AccessToken, username: String, password: Passphrase, deviceId: DeviceId, auth: UIAAuthData?
    ) -> RegisterRequest {
        var extensions = JSONObject()
        extensions[guestAccessTokenKey] = .string(guestAccessToken.revealForAuthorizationHeader())
        return RegisterRequest(
            auth: auth, username: username, password: password, deviceId: deviceId, inhibitLogin: false, refreshToken: false,
            extensions: extensions)
    }

    /// Whether the body carries a guest's access token, the mark of an upgrade (tests and the request log).
    package var upgradesAGuest: Bool {
        extensions[Self.guestAccessTokenKey] != nil
    }

    /// `guest_access_token`.
    private static let guestAccessTokenKey: JSONKey = "guest_access_token"
}
