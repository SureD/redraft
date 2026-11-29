import Foundation
import Security

@MainActor
protocol NotionCredentialStoring {
  func token(for pageID: UUID) throws -> String?
  func save(_ token: String, for pageID: UUID) throws
}

struct NotionKeychain: NotionCredentialStoring {
  private static let service = "dev.sured.Redraft.Notion"

  func token(for pageID: UUID) throws -> String? {
    var query = account(pageID)
    query[kSecReturnData] = true
    query[kSecMatchLimit] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
      let token = String(data: data, encoding: .utf8)
    else { throw NotionFailure.credentialStore }
    return token
  }

  func save(_ token: String, for pageID: UUID) throws {
    let query = account(pageID)
    let data = Data(token.utf8)
    let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    if status == errSecItemNotFound {
      var record = query
      record[kSecValueData] = data
      guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else {
        throw NotionFailure.credentialStore
      }
    } else if status != errSecSuccess {
      throw NotionFailure.credentialStore
    }
  }

  private func account(_ pageID: UUID) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: Self.service,
      kSecAttrAccount: pageID.uuidString.lowercased(),
    ]
  }
}
