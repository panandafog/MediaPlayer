import Foundation
import Security

struct Keychain: SessionStore {
  private var key: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "me.mlnn.music.SonoraKit",
      kSecAttrAccount as String: "music.mlnn.me",
    ]
  }

  func read() throws -> Session? {
    var query = key
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw SonoraError.keychain(status)
    }
    return try JSONDecoder().decode(Session.self, from: data)
  }

  func save(_ value: Session?) throws {
    guard let value else {
      let status = SecItemDelete(key as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw SonoraError.keychain(status)
      }
      return
    }
    let attributes: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(value),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw SonoraError.keychain(status) }
  }
}
