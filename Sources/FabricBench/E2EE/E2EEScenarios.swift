/// The EI scenarios of the decryption service (EI 4.5, budgets of EI 1.33).
///
/// `megolmDecrypt500Events` (15 ms) and `redecrypt200OnLateKey` (20 ms) are reported against EI 1.33's wall-clock
/// targets; `coldStartZeroDecryptions` (zero Megolm decryptions, C74) and
/// `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` (200 inline) are count rows, which gate in the unit suite
/// (`DecryptionCountTests`), with their time reported only. Each run checks what it decrypted, so a run that
/// decrypted nothing fails instead of being reported fast. `scripts/bench.sh` builds FabricBench in release, which
/// is what EI 1.33's targets assume.
package enum E2EEScenarios {
    /// Every scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [
            try MegolmDecrypt500Events(), try ColdStartZeroDecryptions(), try Redecrypt200OnLateKey(),
            try FourHundredForwardedKeysDecryptAtMostTwoHundredInline(),
        ]
    }
}
