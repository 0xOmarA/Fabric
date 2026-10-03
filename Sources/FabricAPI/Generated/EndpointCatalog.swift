package import FabricJSON
import FabricProtocol

/// A function that decodes a spec example into the endpoint's model and encodes it again.
package typealias ExampleRoundTrip = @Sendable (JSONView) throws(JSONDecodingError) -> JSONValue

/// How the models of one operation decode and re-encode the examples of the specification.
package struct ExampleCodec: Sendable {
    /// The request body model, or `nil` when the operation has no JSON request body.
    package let request: ExampleRoundTrip?
    /// The success response model, or `nil` when its body is not decoded into a model.
    package let response: ExampleRoundTrip?

    /// A codec of the given round trips.
    package init(request: ExampleRoundTrip?, response: ExampleRoundTrip?) {
        self.request = request
        self.response = response
    }
}

/// Every generated endpoint type and the codecs of their models.
package enum EndpointCatalog {
    /// The endpoint type of every operation of the specification, in `OperationID` order.
    package static let specEndpoints: [any SpecEndpoint.Type] = [
        SetAccountData.self,
        GetAccountData.self,
        SetAccountDataPerRoom.self,
        GetAccountDataPerRoom.self,
        DeactivateAccount.self,
        GetWhoIs.self,
        GetAdminSuspendUser.self,
        SetAdminSuspendUser.self,
        GetAdminLockUser.self,
        SetAdminLockUser.self,
        GetAccount3PIDs.self,
        Post3PIDs.self,
        Add3PID.self,
        Bind3PID.self,
        Delete3pidFromAccount.self,
        Unbind3pidFromAccount.self,
        RequestTokenTo3PIDEmail.self,
        RequestTokenTo3PIDMSISDN.self,
        PingAppservice.self,
        UpdateAppserviceRoomDirectoryVisibility.self,
        GetContentAuthed.self,
        GetContentOverrideNameAuthed.self,
        GetContentThumbnailAuthed.self,
        GetUrlPreviewAuthed.self,
        GetConfigAuthed.self,
        Ban.self,
        Unban.self,
        GetCapabilities.self,
        UploadContent.self,
        UploadContentToMXC.self,
        CreateContent.self,
        GetContent.self,
        GetContentOverrideName.self,
        GetContentThumbnail.self,
        GetUrlPreview.self,
        GetConfig.self,
        CreateRoom.self,
        UploadCrossSigningKeys.self,
        UploadCrossSigningSignatures.self,
        GetDevices.self,
        GetDevice.self,
        UpdateDevice.self,
        DeleteDevice.self,
        DeleteDevices.self,
        SetRoomAlias.self,
        GetRoomIdByAlias.self,
        DeleteRoomAlias.self,
        GetLocalAliases.self,
        GetEventContext.self,
        DefineFilter.self,
        GetFilter.self,
        InviteUser.self,
        JoinRoomById.self,
        JoinRoom.self,
        PostRoomKeysVersion.self,
        GetRoomKeysVersionCurrent.self,
        GetRoomKeysVersion.self,
        PutRoomKeysVersion.self,
        DeleteRoomKeysVersion.self,
        PutRoomKeyBySessionId.self,
        GetRoomKeyBySessionId.self,
        DeleteRoomKeyBySessionId.self,
        PutRoomKeysByRoomId.self,
        GetRoomKeysByRoomId.self,
        DeleteRoomKeysByRoomId.self,
        PutRoomKeys.self,
        GetRoomKeys.self,
        DeleteRoomKeys.self,
        UploadKeys.self,
        QueryKeys.self,
        ClaimKeys.self,
        GetKeysChanges.self,
        Kick.self,
        KnockRoom.self,
        LeaveRoom.self,
        ForgetRoom.self,
        GetJoinedRooms.self,
        GetRoomVisibilityOnDirectory.self,
        SetRoomVisibilityOnDirectory.self,
        GetPublicRooms.self,
        QueryPublicRooms.self,
        GetLoginFlows.self,
        Login.self,
        GenerateLoginToken.self,
        Logout.self,
        LogoutAll.self,
        GetRoomEvents.self,
        GetMutualRooms.self,
        GetNotifications.self,
        GetAuthMetadata.self,
        GetEvents.self,
        InitialSync.self,
        GetOneEvent.self,
        RequestOpenIdToken.self,
        ChangePassword.self,
        RequestTokenToResetPasswordEmail.self,
        RequestTokenToResetPasswordMSISDN.self,
        PeekEvents.self,
        GetWellknownPolicy.self,
        SetPresence.self,
        GetPresence.self,
        SetProfileField.self,
        GetProfileField.self,
        DeleteProfileField.self,
        GetUserProfile.self,
        GetPushers.self,
        PostPusher.self,
        GetPushRules.self,
        GetPushRulesGlobal.self,
        GetPushRule.self,
        DeletePushRule.self,
        SetPushRule.self,
        IsPushRuleEnabled.self,
        SetPushRuleEnabled.self,
        GetPushRuleActions.self,
        SetPushRuleActions.self,
        SetReadMarker.self,
        PostReceipt.self,
        RedactEvent.self,
        Refresh.self,
        Register.self,
        RequestTokenToRegisterEmail.self,
        RequestTokenToRegisterMSISDN.self,
        CheckUsernameAvailability.self,
        RegistrationTokenValidity.self,
        GetRelatingEvents.self,
        GetRelatingEventsWithRelType.self,
        GetRelatingEventsWithRelTypeAndEventType.self,
        ReportRoom.self,
        ReportEvent.self,
        ReportUser.self,
        GetEventByTimestamp.self,
        RoomInitialSync.self,
        SendMessage.self,
        SetRoomStateWithKey.self,
        GetRoomSummary.self,
        UpgradeRoom.self,
        GetOneRoomEvent.self,
        GetRoomStateWithKey.self,
        GetRoomState.self,
        GetMembersByRoom.self,
        GetJoinedMembersByRoom.self,
        Search.self,
        GetSpaceHierarchy.self,
        RedirectToSSO.self,
        RedirectToIdP.self,
        GetWellknownSupport.self,
        Sync.self,
        GetRoomTags.self,
        SetRoomTag.self,
        DeleteRoomTag.self,
        GetProtocols.self,
        GetProtocolMetadata.self,
        QueryLocationByProtocol.self,
        QueryUserByProtocol.self,
        QueryLocationByAlias.self,
        QueryUserByID.self,
        InviteBy3PID.self,
        GetThreadRoots.self,
        SendToDevice.self,
        SetTyping.self,
        SearchUserDirectory.self,
        GetVersions.self,
        GetTurnServer.self,
        GetWellknown.self,
        GetTokenOwner.self,
    ]

    /// The codec of the operation's models for the round trip of spec examples.
    package static func exampleCodec(for operation: OperationID) -> ExampleCodec {
        switch operation {
        case .setAccountData: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getAccountData: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .setAccountDataPerRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getAccountDataPerRoom: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deactivateAccount: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DeactivateAccountRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DeactivateAccountResponse(json: view).jsonValue() })
        case .getWhoIs: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetWhoIsResponse(json: view).jsonValue() })
        case .getAdminSuspendUser: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetAdminSuspendUserResponse(json: view).jsonValue() })
        case .setAdminSuspendUser: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetAdminSuspendUserRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetAdminSuspendUserResponse(json: view).jsonValue() })
        case .getAdminLockUser: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetAdminLockUserResponse(json: view).jsonValue() })
        case .setAdminLockUser: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetAdminLockUserRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetAdminLockUserResponse(json: view).jsonValue() })
        case .getAccount3PIDs: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetAccount3PIDsResponse(json: view).jsonValue() })
        case .post3PIDs: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Post3PIDsRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Post3PIDsResponse(json: view).jsonValue() })
        case .add3PID: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Add3PIDRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .bind3PID: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Bind3PIDRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .delete3pidFromAccount: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Delete3pidFromAccountRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Delete3pidFromAccountResponse(json: view).jsonValue() })
        case .unbind3pidFromAccount: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Unbind3pidFromAccountRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Unbind3pidFromAccountResponse(json: view).jsonValue() })
        case .requestTokenTo3PIDEmail: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestEmailValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .requestTokenTo3PIDMSISDN: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestMsisdnValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .pingAppservice: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PingAppserviceRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PingAppserviceResponse(json: view).jsonValue() })
        case .updateAppserviceRoomDirectoryVisibility: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UpdateAppserviceRoomDirectoryVisibilityRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getContentAuthed: ExampleCodec(request: nil, response: nil)
        case .getContentOverrideNameAuthed: ExampleCodec(request: nil, response: nil)
        case .getContentThumbnailAuthed: ExampleCodec(request: nil, response: nil)
        case .getUrlPreviewAuthed: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetUrlPreviewAuthedResponse(json: view).jsonValue() })
        case .getConfigAuthed: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try MediaConfig(json: view).jsonValue() })
        case .ban: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try BanRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .unban: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UnbanRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getCapabilities: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ServerCapabilities(json: view).jsonValue() })
        case .uploadContent: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UploadContentResponse(json: view).jsonValue() })
        case .uploadContentToMXC: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .createContent: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try CreateContentResponse(json: view).jsonValue() })
        case .getContent: ExampleCodec(request: nil, response: nil)
        case .getContentOverrideName: ExampleCodec(request: nil, response: nil)
        case .getContentThumbnail: ExampleCodec(request: nil, response: nil)
        case .getUrlPreview: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetUrlPreviewResponse(json: view).jsonValue() })
        case .getConfig: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try MediaConfig(json: view).jsonValue() })
        case .createRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try CreateRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try CreateRoomResponse(json: view).jsonValue() })
        case .uploadCrossSigningKeys: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UploadCrossSigningKeysRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .uploadCrossSigningSignatures: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONMap<JSONMap<JSONObject>>(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UploadCrossSigningSignaturesResponse(json: view).jsonValue() })
        case .getDevices: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetDevicesResponse(json: view).jsonValue() })
        case .getDevice: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ClientDevice(json: view).jsonValue() })
        case .updateDevice: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UpdateDeviceRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deleteDevice: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DeleteDeviceRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deleteDevices: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DeleteDevicesRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .setRoomAlias: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetRoomAliasRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getRoomIdByAlias: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomIdByAliasResponse(json: view).jsonValue() })
        case .deleteRoomAlias: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getLocalAliases: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetLocalAliasesResponse(json: view).jsonValue() })
        case .getEventContext: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetEventContextResponse(json: view).jsonValue() })
        case .defineFilter: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DefineFilterRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try DefineFilterResponse(json: view).jsonValue() })
        case .getFilter: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SyncFilter(json: view).jsonValue() })
        case .inviteUser: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try InviteUserRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .joinRoomById: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JoinRoomByIdRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JoinRoomByIdResponse(json: view).jsonValue() })
        case .joinRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JoinRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JoinRoomResponse(json: view).jsonValue() })
        case .postRoomKeysVersion: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PostRoomKeysVersionRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PostRoomKeysVersionResponse(json: view).jsonValue() })
        case .getRoomKeysVersionCurrent: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomKeysVersionCurrentResponse(json: view).jsonValue() })
        case .getRoomKeysVersion: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomKeysVersionResponse(json: view).jsonValue() })
        case .putRoomKeysVersion: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PutRoomKeysVersionRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deleteRoomKeysVersion: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .putRoomKeyBySessionId: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupData(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .getRoomKeyBySessionId: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupData(json: view).jsonValue() })
        case .deleteRoomKeyBySessionId: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .putRoomKeysByRoomId: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RoomKeyBackup(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .getRoomKeysByRoomId: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RoomKeyBackup(json: view).jsonValue() })
        case .deleteRoomKeysByRoomId: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .putRoomKeys: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PutRoomKeysRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .getRoomKeys: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomKeysResponse(json: view).jsonValue() })
        case .deleteRoomKeys: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KeyBackupRoomKeysUpdateResponse(json: view).jsonValue() })
        case .uploadKeys: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UploadKeysRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UploadKeysResponse(json: view).jsonValue() })
        case .queryKeys: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try QueryKeysRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try QueryKeysResponse(json: view).jsonValue() })
        case .claimKeys: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ClaimKeysRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ClaimKeysResponse(json: view).jsonValue() })
        case .getKeysChanges: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetKeysChangesResponse(json: view).jsonValue() })
        case .kick: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KickRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .knockRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KnockRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try KnockRoomResponse(json: view).jsonValue() })
        case .leaveRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try LeaveRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .forgetRoom: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getJoinedRooms: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetJoinedRoomsResponse(json: view).jsonValue() })
        case .getRoomVisibilityOnDirectory: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomVisibilityOnDirectoryResponse(json: view).jsonValue() })
        case .setRoomVisibilityOnDirectory: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetRoomVisibilityOnDirectoryRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getPublicRooms: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PublicRoomsResponse(json: view).jsonValue() })
        case .queryPublicRooms: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try QueryPublicRoomsRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PublicRoomsResponse(json: view).jsonValue() })
        case .getLoginFlows: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try LoginFlows(json: view).jsonValue() })
        case .login: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try LoginRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try LoginResponse(json: view).jsonValue() })
        case .generateLoginToken: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GenerateLoginTokenRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GenerateLoginTokenResponse(json: view).jsonValue() })
        case .logout: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .logoutAll: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getRoomEvents: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomEventsResponse(json: view).jsonValue() })
        case .getMutualRooms: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetMutualRoomsResponse(json: view).jsonValue() })
        case .getNotifications: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetNotificationsResponse(json: view).jsonValue() })
        case .getAuthMetadata: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try AuthServerMetadata(json: view).jsonValue() })
        case .getEvents: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetEventsResponse(json: view).jsonValue() })
        case .initialSync: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try InitialSyncResponse(json: view).jsonValue() })
        case .getOneEvent: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ReceivedEvent(json: view).jsonValue() })
        case .requestOpenIdToken: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try OpenIdTokenResponse(json: view).jsonValue() })
        case .changePassword: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ChangePasswordRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .requestTokenToResetPasswordEmail: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestEmailValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .requestTokenToResetPasswordMSISDN: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestMsisdnValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .peekEvents: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PeekEventsResponse(json: view).jsonValue() })
        case .getWellknownPolicy: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetWellknownPolicyResponse(json: view).jsonValue() })
        case .setPresence: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetPresenceRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getPresence: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetPresenceResponse(json: view).jsonValue() })
        case .setProfileField: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getProfileField: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deleteProfileField: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getUserProfile: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetUserProfileResponse(json: view).jsonValue() })
        case .getPushers: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetPushersResponse(json: view).jsonValue() })
        case .postPusher: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PostPusherRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getPushRules: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetPushRulesResponse(json: view).jsonValue() })
        case .getPushRulesGlobal: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PushRulesetEntry(json: view).jsonValue() })
        case .getPushRule: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetPushRuleResponse(json: view).jsonValue() })
        case .deletePushRule: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .setPushRule: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetPushRuleRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .isPushRuleEnabled: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try IsPushRuleEnabledResponse(json: view).jsonValue() })
        case .setPushRuleEnabled: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetPushRuleEnabledRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getPushRuleActions: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetPushRuleActionsResponse(json: view).jsonValue() })
        case .setPushRuleActions: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetPushRuleActionsRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .setReadMarker: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetReadMarkerRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .postReceipt: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try PostReceiptRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .redactEvent: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RedactEventRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RedactEventResponse(json: view).jsonValue() })
        case .refresh: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RefreshRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RefreshResponse(json: view).jsonValue() })
        case .register: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RegisterRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RegisterResponse(json: view).jsonValue() })
        case .requestTokenToRegisterEmail: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestEmailValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .requestTokenToRegisterMSISDN: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestMsisdnValidation(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RequestTokenResponse(json: view).jsonValue() })
        case .checkUsernameAvailability: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try CheckUsernameAvailabilityResponse(json: view).jsonValue() })
        case .registrationTokenValidity: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RegistrationTokenValidityResponse(json: view).jsonValue() })
        case .getRelatingEvents: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRelatingEventsResponse(json: view).jsonValue() })
        case .getRelatingEventsWithRelType: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRelatingEventsWithRelTypeResponse(json: view).jsonValue() })
        case .getRelatingEventsWithRelTypeAndEventType: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRelatingEventsWithRelTypeAndEventTypeResponse(json: view).jsonValue() })
        case .reportRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ReportRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .reportEvent: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ReportEventRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .reportUser: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ReportUserRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getEventByTimestamp: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetEventByTimestampResponse(json: view).jsonValue() })
        case .roomInitialSync: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RoomInitialSyncResponse(json: view).jsonValue() })
        case .sendMessage: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SendMessageResponse(json: view).jsonValue() })
        case .setRoomStateWithKey: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetRoomStateWithKeyResponse(json: view).jsonValue() })
        case .getRoomSummary: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomSummaryResponse(json: view).jsonValue() })
        case .upgradeRoom: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UpgradeRoomRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try UpgradeRoomResponse(json: view).jsonValue() })
        case .getOneRoomEvent: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ReceivedEvent(json: view).jsonValue() })
        case .getRoomStateWithKey: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONValue(json: view).jsonValue() })
        case .getRoomState: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try [ReceivedEvent](json: view).jsonValue() })
        case .getMembersByRoom: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetMembersByRoomResponse(json: view).jsonValue() })
        case .getJoinedMembersByRoom: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetJoinedMembersByRoomResponse(json: view).jsonValue() })
        case .search: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SearchRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SearchResponse(json: view).jsonValue() })
        case .getSpaceHierarchy: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetSpaceHierarchyResponse(json: view).jsonValue() })
        case .redirectToSSO: ExampleCodec(request: nil, response: nil)
        case .redirectToIdP: ExampleCodec(request: nil, response: nil)
        case .getWellknownSupport: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetWellknownSupportResponse(json: view).jsonValue() })
        case .sync: ExampleCodec(request: nil, response: nil)
        case .getRoomTags: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetRoomTagsResponse(json: view).jsonValue() })
        case .setRoomTag: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try RoomTagEntry(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .deleteRoomTag: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getProtocols: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONMap<ThirdPartyProtocol>(json: view).jsonValue() })
        case .getProtocolMetadata: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ThirdPartyProtocol(json: view).jsonValue() })
        case .queryLocationByProtocol: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try [ThirdPartyLocation](json: view).jsonValue() })
        case .queryUserByProtocol: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try [ThirdPartyUser](json: view).jsonValue() })
        case .queryLocationByAlias: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try [ThirdPartyLocation](json: view).jsonValue() })
        case .queryUserByID: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try [ThirdPartyUser](json: view).jsonValue() })
        case .inviteBy3PID: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try Invite3pid(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .getThreadRoots: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetThreadRootsResponse(json: view).jsonValue() })
        case .sendToDevice: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SendToDeviceRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .setTyping: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SetTypingRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try JSONObject(json: view).jsonValue() })
        case .searchUserDirectory: ExampleCodec(request: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SearchUserDirectoryRequest(json: view).jsonValue() }, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SearchUserDirectoryResponse(json: view).jsonValue() })
        case .getVersions: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try SupportedVersions(json: view).jsonValue() })
        case .getTurnServer: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetTurnServerResponse(json: view).jsonValue() })
        case .getWellknown: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try ClientWellKnown(json: view).jsonValue() })
        case .getTokenOwner: ExampleCodec(request: nil, response: { (view: JSONView) throws(JSONDecodingError) -> JSONValue in try GetTokenOwnerResponse(json: view).jsonValue() })
        case .oauthRegister: ExampleCodec(request: nil, response: nil)
        case .oauthToken: ExampleCodec(request: nil, response: nil)
        case .oauthRevoke: ExampleCodec(request: nil, response: nil)
        case .oauthDeviceAuthorization: ExampleCodec(request: nil, response: nil)
        }
    }
}
