import Foundation
import RecordMeetingCore
import Security

/// Thin wrapper around the macOS Keychain for storing API keys as
/// generic passwords. Service is fixed per Keychain instance; the
/// caller supplies the account name.
final class Keychain {
  private let service: String

  init(service: String) {
    self.service = service
  }

  func get(account: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    lastReadOutcome = KeychainStatus.outcome(status)
    guard status == errSecSuccess, let data = item as? Data else {
      // A refused read is not an empty Keychain. Say which it was, so the app
      // never tells the user their key is gone when it is only unreadable.
      if lastReadOutcome != .missing {
        Log.error(.app, "Keychain read of \(account): \(KeychainStatus.describe(status))")
      }
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  /// How the last `get(account:)` ended. Lets the caller tell "no key stored"
  /// from "this build may not read the key that is stored".
  private(set) var lastReadOutcome: KeychainOutcome = .missing

  @discardableResult
  func set(account: String, value: String) -> Bool {
    let data = Data(value.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let attrs: [String: Any] = [kSecValueData as String: data]
    let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if updateStatus == errSecSuccess { return true }
    if updateStatus == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = data
      return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
    return false
  }

  @discardableResult
  func delete(account: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let status = SecItemDelete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}
