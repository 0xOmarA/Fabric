extension E2EETables {
    /// Added at module version 7: every device an outbound session's key was withheld from, kept after the session's
    /// `key_share` rows go at rotation, so a sent message can still say which people's devices cannot read it
    /// (`WithheldShareRecord`). A row is written with the share that is withheld and removed when the device receives the
    /// key after all (a late share once an Olm session exists, or once its owner signs it); `withheld_code` is the
    /// `WithheldCode` raw value sent in the notice. It holds no key and no message, only who was refused and why.
    static let withheldShares: [StaticString] = [
        """
        CREATE TABLE withheld_share (
          session_id     TEXT    NOT NULL,
          user_nid       INTEGER NOT NULL,
          device_id      TEXT    NOT NULL,
          withheld_code  TEXT    NOT NULL,     -- WithheldCode raw value
          PRIMARY KEY (session_id, user_nid, device_id)
        ) STRICT, WITHOUT ROWID
        """
    ]
}
