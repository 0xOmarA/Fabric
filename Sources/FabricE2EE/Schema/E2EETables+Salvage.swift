extension E2EETables {
    /// EI 1.5, added at module version 2 (PLAN W12.5): the refusals of held-pin signatures (EI 1.12
    /// `heldVerificationsSigned`) and the progress of the retired-store salvage (EI 1.11 `e2ee.salvageRetired`). A new
    /// store creates them with the rest of the module; an older store gets them from the module's one migration step.
    static let salvageAndHeldSignatures: [StaticString] = [
        """
        CREATE TABLE held_signature_refusal (
          user_nid       INTEGER NOT NULL,
          master_key     BLOB    NOT NULL,     -- the pin's master key the refused signature covered
          signer_key     BLOB    NOT NULL,     -- our user-signing public key that made it
          PRIMARY KEY (user_nid, master_key, signer_key)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE retired_salvage (
          source_key     TEXT    PRIMARY KEY,  -- AccountKey of the retired store
          after_session  INTEGER NOT NULL,     -- the source's last inbound_megolm.session_nid merged; 0 before the first chunk
          state          INTEGER NOT NULL,     -- SalvageState: 1 running, 2 done, 3 unreadable
          merged         INTEGER NOT NULL      -- sessions the merge stored or improved, for the log
        ) STRICT, WITHOUT ROWID
        """,
    ]
}
