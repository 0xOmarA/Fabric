/// The EI scenarios of the decryption service (EI 4.5, budgets of EI 1.33).
///
/// `megolmDecrypt500Events` (15 ms) and `redecrypt200OnLateKey` (20 ms) carry EI 1.33's wall-clock budgets as
/// gating statistics; `coldStartZeroDecryptions` gates on its count (zero Megolm decryptions, C74) and
/// `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` on its inline count (200), both with their time
/// gated on the baseline. Each run checks what it decrypted, so a run that decrypted nothing cannot pass as a
/// fast one. `scripts/bench.sh` builds FabricBench in release, which is what EI 1.33's budgets assume.
package enum E2EEScenarios {
    /// Every scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [
            try MegolmDecrypt500Events(), try ColdStartZeroDecryptions(), try Redecrypt200OnLateKey(),
            try FourHundredForwardedKeysDecryptAtMostTwoHundredInline(),
        ]
    }
}
