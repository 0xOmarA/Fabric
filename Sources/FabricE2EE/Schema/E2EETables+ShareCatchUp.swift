extension E2EETables {
    /// Added at module version 12 (EI 1.18): the sharing policy's code 4 (`allDevices`, every device of every member), which
    /// a build that knows version 11 cannot read, and what catching a refused device up needs. A device whose share was
    /// withheld (`key_share` state 4, its `from_index` the first message it was refused) and that qualifies later, because
    /// the account widened its choice or the device's owner verified it, gets the session from that index. `key_share_by_user`
    /// finds a user's withheld shares across the sessions this Mac still holds (the room's active one and the replaced ones
    /// `retired_outbound` keeps); `share_catch_up` holds the users whose refused devices may qualify now, marked by what can
    /// change a verdict (a device list answered, a choice changed) and worked through a bounded number of sessions per pass,
    /// so a widened choice never sends every old key at once. A user's mark goes when no withheld share of theirs is left
    /// to look at.
    static let shareCatchUp: [StaticString] = [
        "CREATE INDEX key_share_by_user ON key_share (user_nid, state)",
        """
        CREATE TABLE share_catch_up (
          user_nid       INTEGER PRIMARY KEY,
          marked_seq     INTEGER NOT NULL      -- the commit that marked it: the oldest mark is worked first
        ) STRICT
        """,
    ]
}
