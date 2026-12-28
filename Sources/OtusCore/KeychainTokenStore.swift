import Foundation
import os
import Security

/// Zero-dependency macOS Keychain storage for the Capacities personal API token.
/// Never logs or persists credentials in SQLite or UserDefaults.
public enum KeychainTokenStore {
  private static let logger = Logger(subsystem: "com.otherhours.otus", category: "keychain")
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
    do {
      return try loadTokenChecked()
    } catch {
      logger.error("Failed to read Capacities token from Keychain: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  public static func loadTokenChecked() throws -> String? {
    if let current = try loadTokenChecked(forService: service) {
      return current
    }
    if let migrated = try loadTokenChecked(forService: legacyService) {
      do {
        try saveToken(migrated)
        let delStatus = deleteToken(forService: legacyService)
        if delStatus != errSecSuccess && delStatus != errSecItemNotFound {
          logger.error("Migrated token saved, but deleting legacy Keychain item failed (\(delStatus, privacy: .public)).")
        }
      } catch {
        logger.error("Keychain migration save failed (keeping legacy entry): \(error.localizedDescription, privacy: .public)")
      }
      return migrated
    }
    return nil
  }

  private static func loadTokenChecked(forService serviceName: String) throws -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: serviceName,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess else {
      throw CapacitiesAPIError.keychainError(status)
    }
    guard let data = item as? Data,
          let token = String(data: data, encoding: .utf8),
          !token.isEmpty else {
      return nil
    }
    return token
  }

  public static func deleteToken() {
    for serviceName in [service, legacyService] {
      let status = deleteToken(forService: serviceName)
      if status != errSecSuccess && status != errSecItemNotFound {
        logger.error("Deleting Keychain item failed (\(status, privacy: .public)).")
      }
    }
  }

  @discardableResult
  private static func deleteToken(forService serviceName: String) -> OSStatus {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: serviceName,
      kSecAttrAccount as String: account,
    ]
    return SecItemDelete(query as CFDictionary)
  }
}
