import Foundation
import Security

/// What came back from a Keychain read.
public enum KeychainOutcome: Equatable {
  /// The key was read.
  case found
  /// There is no such item. The user has to supply one.
  case missing
  /// The item is there but this build was not allowed to read it. Asking the
  /// user to type the key again is the wrong answer, and overwrites a key that
  /// was never lost.
  case denied
  /// Something else went wrong; the number is carried so it can be looked up.
  case failed(Int32)
}

/// Reads the `OSStatus` a Keychain query returns.
///
/// The distinction matters more than it looks. `SecItemCopyMatching` reports
/// "no such item" and "you may not read this item" as two different statuses,
/// and code that collapses both to `nil` tells the user their API key is gone
/// when it is sitting safely in the login keychain — and then overwrites it
/// with whatever they type next. Re-signing the app is enough to cause that:
/// the key stays put, the new binary is simply not on the item's list.
public enum KeychainStatus {
  public static func outcome(_ status: OSStatus) -> KeychainOutcome {
    switch status {
    case errSecSuccess:
      return .found
    case errSecItemNotFound:
      return .missing
    case errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled:
      return .denied
    default:
      return .failed(Int32(status))
    }
  }

  /// A line for the log. Says what happened and keeps the raw status, because
  /// the numbers are searchable and the wording is not.
  public static func describe(_ status: OSStatus) -> String {
    switch outcome(status) {
    case .found:
      return "read from the Keychain (\(status))"
    case .missing:
      return "no key is stored in the Keychain (\(status))"
    case .denied:
      return "the Keychain refused the read, so the key is still there but this "
        + "build may not read it (\(status))"
    case .failed(let code):
      return "the Keychain read failed (\(code))"
    }
  }
}
