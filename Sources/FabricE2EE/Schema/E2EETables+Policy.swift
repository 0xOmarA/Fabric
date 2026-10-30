extension E2EETables {
    /// EI 1.5, added at module version 3 (EI 1.18, the W6.2 repair A44): the account's sharing policy and its per-room
    /// overrides. A missing account row means the account never chose (`SharingPolicy.accountDefault` applies); a missing
    /// room row means the room inherits the account's choice. `policy` holds `SharingPolicy`'s code; a code this build
    /// does not know reads as `corruptRow`, never as a looser policy. A new store creates them with the rest of the
    /// module; an older store gets them, empty, from the module's second migration step.
    static let sharingPolicy: [StaticString] = [
        """
        CREATE TABLE sharing_policy_account (
          id             INTEGER PRIMARY KEY CHECK (id = 1),
          policy         INTEGER NOT NULL      -- SharingPolicy: 1 crossSignedOrIdentityless, 2 crossSignedOnly, 3 verifiedUsersOnly
        ) STRICT
        """,
        """
        CREATE TABLE sharing_policy_room (
          room_nid       INTEGER PRIMARY KEY,  -- the room whose override this is
          policy         INTEGER NOT NULL      -- SharingPolicy
        ) STRICT
        """,
    ]
}
