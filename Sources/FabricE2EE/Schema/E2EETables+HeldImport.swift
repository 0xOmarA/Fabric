extension E2EETables {
    /// Added at module version 5: the sessions of an imported key file whose owner the import could not name, held until
    /// the first message that asks for the session names its sender (`HeldImportCopies`). A key file names the device that
    /// created each session, never its owner, and a session is stored only with an owner (`SessionAttribution`), so the
    /// import used to drop such a session. The ratchet is sealed like a stored session's (`ratchet`, `CryptoStateCodec`
    /// under the store's sealing key, bound to this table, column and session); beside it the creating device's keys
    /// the file names, its room and its first index. One row per session: a later import keeps the copy that starts
    /// earlier, so importing the same file again, or an older file, never replaces a better copy.
    static let heldImportCopies: [StaticString] = [
        """
        CREATE TABLE import_held_copy (
          session_id      TEXT    PRIMARY KEY,
          room_nid        INTEGER NOT NULL,     -- the room the file files it under
          sender_curve    BLOB    NOT NULL,     -- the creating device's identity key, as the file names it
          claimed_ed25519 BLOB    NOT NULL,     -- the creating device's signing key, as the file names it
          first_index     INTEGER NOT NULL,     -- the ratchet's first known index
          shared_history  INTEGER NOT NULL,     -- SharedHistory code
          ratchet         BLOB    NOT NULL      -- sealed MegolmInboundState
        ) STRICT, WITHOUT ROWID
        """
    ]
}
