import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import Foundation

/// Reads of the key tables the key tests assert on.
enum KeyInspection {
    /// The IDs of every one-time and fallback key in `state`, in ID order.
    static func ids(_ kind: PreKeyKind, _ state: PreKeyState, in store: E2EEStore) async throws -> [String] {
        try await store.read { txn throws(StoreFailure) in try PreKeyStore.keys(kind, state: state, in: txn).map(\.id.text) }.sorted()
    }

    /// The key IDs an upload body carries, one-time and fallback, sorted.
    static func ids(inUploadBody bytes: [UInt8]) throws -> [String] {
        let root = try JSONDocument.parse(bytes).root
        let oneTime = try root["one_time_keys"]?.members().map(\.key.rawValue) ?? []
        let fallback = try root["fallback_keys"]?.members().map(\.key.rawValue) ?? []
        return (oneTime + fallback).map { $0.replacingOccurrences(of: "signed_curve25519:", with: "") }.sorted()
    }

    /// The last authoritative count.
    static func report(in store: E2EEStore) async throws -> OneTimeKeyReportRead {
        try await store.read { txn throws(StoreFailure) in try OneTimeKeyReportStore.report(in: txn) }
    }
}
