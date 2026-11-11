/// Seeds an account's store before the app launches: a helper that builds the store itself.
package enum StoreSeeder {
    /// A store with rows in it.
    package static func seeded() -> AccountStore {
        AccountStore.open()
    }
}
