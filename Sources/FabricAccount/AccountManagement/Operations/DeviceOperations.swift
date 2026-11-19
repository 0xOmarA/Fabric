package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// `account.deleteDevices` (EI 1.34; `device_management.yaml`): deletes other devices of the user, behind
/// user-interactive authentication, and confirms the deletion by reading `GET /devices` back.
///
/// It serves the Settings → Sessions removal (ES, through `edge.deviceManagement`) and the checklist's offer of
/// retired stores' old devices (EI 1.12). The account's own device is never deleted here: signing out this
/// device is the logout journal. A device the server no longer knows (`M_NOT_FOUND`) is already gone.
///
/// ```swift
/// let operation = DeleteDevicesOperation(devices: [old])
/// try submitter.submit(try Command(AccountOperationCommand(operation), lane: .serial(.accountSecurity), origin: .ui))
/// ```
package struct DeleteDevicesOperation: AccountOperation {
    /// `account.deleteDevices`.
    package static let kindID = IntentKindID("account.deleteDevices")
    /// The server asks for the password (or `m.oauth` approval) before deleting devices.
    package static let authentication = OperationAuthentication.interactive
    /// Read back with `GET /devices`.
    package static let confirmation = OperationConfirmation.readBack
    /// A device the server does not know is already gone.
    package static let notFoundMeaning = RejectionMeaning.alreadyDone

    /// The devices to delete.
    package let devices: [DeviceId]

    /// Deletes `devices`.
    package init(devices: [DeviceId]) {
        self.devices = devices
    }

    /// Every device's sign-out must be native: an OAuth server signs devices out on its account page.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        let permissions = devices.map { OperationPermission(policy.signOut(otherDevice: $0)) }
        if let withheld = permissions.first(where: { if case .withheld = $0 { true } else { false } }) {
            return withheld
        }
        return permissions.contains(.undetermined) ? .undetermined : .permitted
    }

    /// `POST /delete_devices`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        _ = try await context.sender.send(
            DeleteDevices(request: DeleteDevicesRequest(devices: devices.map(\.rawValue), auth: auth.data)), scope: context.scope,
            options: context.options(trace))
    }

    /// Present once `GET /devices` lists none of the devices.
    package func readBack(in context: OperationContext, trace: TraceID) async -> OperationReadBack {
        do throws(NetworkFailure) {
            let listed = try await context.sender.read(
                GetDevices(), scope: context.scope, options: ReadOptions(base: context.options(trace))
            ).value.devices?.map(\.deviceId) ?? []
            return Set(listed).isDisjoint(with: devices) ? .present : .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
    }

    /// Decodes `{"devices": [...]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        devices = try json.decode([DeviceId].self, at: "devices")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["devices": devices.jsonValue()]
    }
}

/// `account.renameDevice` (EI 1.34; `device_management.yaml`): sets a device's display name with
/// `PUT /devices/{deviceId}`, the access token alone authenticating it.
///
/// ```swift
/// let operation = RenameDeviceOperation(device: device, name: "Work laptop")
/// ```
package struct RenameDeviceOperation: AccountOperation {
    /// `account.renameDevice`.
    package static let kindID = IntentKindID("account.renameDevice")
    /// No UIA.
    package static let authentication = OperationAuthentication.accessToken
    /// The device renames' own lane: a rename never waits behind an identity operation, a password change or a device's
    /// removal in `.serial(.accountSecurity)`.
    package static let lane = LaneKey.deviceRenames

    /// The device.
    package let device: DeviceId
    /// Its new display name.
    package let name: String

    /// Renames `device` to `name`.
    package init(device: DeviceId, name: String) {
        self.device = device
        self.name = name
    }

    /// Renaming a device is not account management: no server fact withholds it.
    package func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        .permitted
    }

    /// `PUT /devices/{deviceId}`.
    package func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        _ = try await context.sender.send(
            UpdateDevice(deviceId: device, request: UpdateDeviceRequest(displayName: name)), scope: context.scope,
            options: context.options(trace))
    }

    /// Decodes `{"device": id, "name": text}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        device = try json.decode(DeviceId.self, at: "device")
        name = try json.decode(String.self, at: "name")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["device": device.jsonValue(), "name": .string(name)]
    }
}
