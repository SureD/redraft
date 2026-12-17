import Foundation

struct DSHModelRoute: Decodable, Hashable, Sendable {
  let provider: String
  let model: String

  private static let preference = "draftAssistantModel"

  static func load(from preferences: UserDefaults) -> Self? {
    guard let fields = preferences.dictionary(forKey: preference) as? [String: String],
      let provider = fields["provider"], !provider.isEmpty,
      let model = fields["model"], !model.isEmpty
    else { return nil }
    return Self(provider: provider, model: model)
  }

  static func save(_ route: Self?, in preferences: UserDefaults) {
    if let route {
      preferences.set(["provider": route.provider, "model": route.model], forKey: preference)
    } else {
      preferences.removeObject(forKey: preference)
    }
  }
}

struct DSHModelCatalog: Decodable, Sendable {
  enum Gateway: String, Decodable, Sendable {
    case none, available, loaded, failed
  }

  let defaultRoute: DSHModelRoute?
  let routes: [DSHModelRoute]
  let gateway: Gateway
}

extension DSHAgentRuntime {
  func modelCatalog(refreshGateway: Bool) async throws -> DSHModelCatalog {
    let resolved = try installation.resolve()
    let command = refreshGateway ? "--refresh-models" : "--models"
    let data = try await installation.output(
      resolved.node, [try bridge().path, resolved.executable.path, command],
      environment: resolved.environment, timeout: .seconds(18))
    return try JSONDecoder().decode(DSHModelCatalog.self, from: data)
  }
}
