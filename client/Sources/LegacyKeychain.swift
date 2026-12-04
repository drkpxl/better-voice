import Foundation
import Security

/// The one Keychain operation the app still performs: removing the API key that the retired
/// summarization provider setting once stored (see `RuntimeConfig.migrateRetiredKeysIfNeeded`).
/// Nothing in the app reads or writes the Keychain any more.
///
/// Deliberately the legacy (file-based) login keychain, which is where that item was created:
/// the data-protection keychain needs a `keychain-access-groups` entitlement backed by a
/// provisioning profile, which a Developer-ID app built by SwiftPM doesn't have. Items were keyed by
/// service = bundle id, so the dev channel ("Better Voice Dev", distinct bundle id) only ever
/// touches its own.
enum LegacyKeychain {
    /// Never falls back to the release id: an unbundled run (the bench binary) must not delete the
    /// release app's item.
    private static var service: String {
        Bundle.main.bundleIdentifier ?? "com.drkpxl.bettervoice2.unbundled"
    }

    private static let summarizationApiKeyAccount = "summarization.api_key"

    /// Deletes the item. True when it is gone afterwards, including when it never existed.
    static func deleteSummarizationApiKey() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: summarizationApiKeyAccount,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Logger.log("Keychain", "Delete \(summarizationApiKeyAccount) failed: \(status)")
        }
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
