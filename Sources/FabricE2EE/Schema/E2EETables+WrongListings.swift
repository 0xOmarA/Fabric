/// The `e2ee` module's devices listed wrongly, declared with the module.
extension E2EETables {
    /// Added at module version 14 (EI 1.14): every device a user's last answered `/keys/query` listed and Fabric refused
    /// (an object naming another device or user than it is listed under, keys that are not one valid pair, a missing or
    /// bad self-signature, bytes with no canonical form, an object that does not decode). Such a device is never stored,
    /// so it never gets a key, under any sharing choice; it is kept here only so the person's devices that cannot read
    /// what is sent are counted, with the reason "listed wrongly by the server". An answer replaces the user's rows; an
    /// untracked user's rows go. A message sent while such a device was listed records it in `withheld_share` with
    /// reason 7 (`listedWrongly`), a code a build that knows version 13 cannot read.
    static let wrongListings: [StaticString] = [
        """
        CREATE TABLE wrong_listing (
          user_nid       INTEGER NOT NULL,
          device_id      TEXT    NOT NULL,     -- the device ID the server listed it under
          reason         INTEGER NOT NULL,     -- ListingRefusal code: why the listing was refused
          PRIMARY KEY (user_nid, device_id)
        ) STRICT, WITHOUT ROWID
        """,
    ]
}
