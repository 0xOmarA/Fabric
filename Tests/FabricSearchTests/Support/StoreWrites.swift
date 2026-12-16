import FabricSearch
import FabricStore

/// Sets an integer in `search_state`. Bind the key and value.
let writeSearchInteger: some StoreStatement<Parameters<String, Int64>> = SearchModule.statement(
    "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)"
)

/// Records an `m.direct` entry. Bind the user key, room key and validity.
let writeDirectEntry: some StoreStatement<Parameters<String, String, Int64>> = SyncModule.statement(
    "INSERT INTO direct_entry (user_key, room_key, validity) VALUES (?, ?, ?)"
)

/// Sets a blob in `search_state`. Bind the key and value.
let writeSearchBlob: some StoreStatement<Parameters<String, [UInt8]>> = SearchModule.statement(
    "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)"
)
