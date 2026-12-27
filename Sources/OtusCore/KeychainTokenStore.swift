import Foundation
import Security

/// Zero-dependency macOS Keychain storage for the Capacities personal API token.
/// Never logs or persists credentials in SQLite or UserDefaults.
public enum KeychainTokenStore {
  private static let service = "com.otherhours.otus.capacities"
  private static let legacyService = "com.otherhours.winnow.capacities"
  private static let account = "personal-api-token"

  public static func saveToken(_ token: String) throws {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
      throw CapacitiesAPIError.missingToken
    }

    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]

    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]

    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return
    }
    if updateStatus == errSecItemNotFound {
      var addQuery = query
      addQuery[kSecValueData as String] = data
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
      guard addStatus == errSecSuccess else {
        throw CapacitiesAPIError.keychainError(addStatus)
      }
      return
    }
    throw CapacitiesAPIError.keychainError(updateStatus)
  }

  public static func loadToken() -> String? {
    if let current = loadToken(forService: service) {
      return current
    }
    if let migrated = loadToken(forService: legacyService) {
      try? saveToken(migrated)
      return migrated
    }
    return nil
  }

  private static func loadToken(forService serviceName: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: serviceName,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let token = String(data: data, encoding: .utf8),
          !token.isEmpty else {
      return nil
    }
    return token
  }

  public static func deleteToken() {
    for serviceName in [service, legacyService] {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: serviceName,
        kSecAttrAccount as String: account,
      ]
      SecItemDelete(query as CFDictionary)
    }
  }
}
