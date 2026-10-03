package import FabricCore

/// A user the harness registered on an instance: who it is and how to act as it.
///
/// The access token and password are credentials of a throwaway server, plain strings on purpose: the harness
/// passes them to peers and raw requests, and nothing here ever reaches a log.
package struct TestAccount: Sendable, Equatable {
    /// The Matrix user ID.
    package let userID: UserId
    /// The device the registration created.
    package let deviceID: DeviceId
    /// The access token of that device.
    package let accessToken: String
    /// The password the account was registered with.
    package let password: String

    /// An account from the fields of a registration response.
    package init(userID: UserId, deviceID: DeviceId, accessToken: String, password: String) {
        self.userID = userID
        self.deviceID = deviceID
        self.accessToken = accessToken
        self.password = password
    }
}
