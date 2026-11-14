extension E2EETables {
    /// Added at module version 4 (the owner's report of 2026-11-13): the backup's copies of sessions whose owner the
    /// restore could not name, held until the first message that asks for the session names its sender. A backup copy
    /// names the device that created the session, never its owner, and a session is stored only with an owner
    /// (`SessionAttribution`), so the restore used to drop such a copy whenever no message was waiting for it yet: a
    /// device since deleted, another person's device never queried. `data` is the backup's `KeyBackupData` as the server
    /// answered it, still encrypted to the backup's public key, so it holds nothing the server does not hold already.
    /// The key is the session and the version it came from; `room_nid` is the room it was filed under, which the
    /// message must be in. `backup_fetch_asked` records the sessions an on-demand fetch was started for, one per session
    /// and backup version, so a message the backup does not hold, or a fetch the server refused, is never asked again
    /// for that version (`BackupFetches.ensureOnce`).
    static let heldBackupCopies: [StaticString] = [
        """
        CREATE TABLE backup_held_copy (
          session_id     TEXT    NOT NULL,
          version        TEXT    NOT NULL,     -- the backup version the copy came from
          room_nid       INTEGER NOT NULL,     -- the room it is filed under
          data           BLOB    NOT NULL,     -- KeyBackupData, encrypted to the backup key as the server holds it
          PRIMARY KEY (session_id, version)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE backup_fetch_asked (
          session_id     TEXT    NOT NULL,
          version        TEXT    NOT NULL,     -- the backup version an on-demand fetch was started against
          PRIMARY KEY (session_id, version)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// Module version 3 to 4: the two tables, and every room the restore finished made pending again, so the restore
    /// runs once more with the key this Mac holds and keeps the copies the earlier pass dropped. Nothing is asked of the
    /// person: the restore starts from a pending room by itself, and a Mac that holds no backup key restores nothing.
    static let heldBackupCopiesStep: [StaticString] =
        heldBackupCopies + ["UPDATE restore_progress SET state = 1 WHERE state = 2"]
}
