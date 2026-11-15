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

    /// Added at module version 8: the message index from which each device was entitled to the key (`from_index`, so a
    /// message sent before the device appeared is not counted against it) and why it did not get the key (`reason`,
    /// `KeyRefusalReason`, decided in the transaction that withheld it); and a row with `device_id` '' for every device
    /// of a user whose device list had not arrived when the send stopped waiting (a deferred recipient); and
    /// `readable_from`, the index from which the device got the key later (a late share from the next message on, once its
    /// owner signed it), NULL while it has none: the row still counts against the messages before it. Rows written at
    /// version 7 read `from_index` 0 and `reason` 0 (`recordedBeforeReasons`): their reason is read from the code and
    /// today's trust, as version 7 read it.
    static let withheldShareReasons: [StaticString] = [
        "ALTER TABLE withheld_share ADD COLUMN from_index INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE withheld_share ADD COLUMN reason INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE withheld_share ADD COLUMN readable_from INTEGER",
    ]
}
