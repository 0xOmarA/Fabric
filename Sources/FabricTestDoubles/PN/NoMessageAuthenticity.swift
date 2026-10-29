package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricStore

/// A message authenticity source for test stores without EI's module, whose ledger never sees a decrypted event: every
/// message reads as having no stored decryption, so its notification carries PN 1.7.10's ordinary body.
package struct NoMessageAuthenticity: MessageAuthenticitySource {
    /// The source.
    package init() {}

    /// No decryption, so no authenticity.
    package func authenticity(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> MessageAuthenticity?
    {
        nil
    }
}
