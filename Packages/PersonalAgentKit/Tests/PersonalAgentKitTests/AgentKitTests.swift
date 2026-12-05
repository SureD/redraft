import Foundation
import PersonalAgentKit
import Testing

struct AgentKitTests {
  @Test func registersDomainCapabilitiesWithoutRuntimeOrUIChanges() async throws {
    // This domain is independent of writing, SwiftUI, DSH and the author's model provider.
    struct Trip: Sendable { let city: String }
    var context = AgentContextRegistry<Trip>()
    context.register("destination") { .string($0.city) }
    #expect(context.snapshot(for: Trip(city: "杭州")) == ["destination": .string("杭州")])

    var tools = AgentToolbox()
    tools.register(.init(name: "station", description: "Read the station", inputSchema: [:])) { _ in
      "杭州东"
    }
    let firstTurn = tools
    tools.register(.init(name: "arrivals", description: "List arrivals", inputSchema: [:])) { _ in
      "12:50"
    }
    #expect(firstTurn.descriptors.map(\.name) == ["station"])
    #expect(try await tools.call("arrivals", arguments: [:]) == "12:50")
    await #expect(throws: AgentToolError.self) {
      try await firstTurn.call("arrivals", arguments: [:])
    }
  }

  @Test func toolArgumentsRoundTripAsJSON() throws {
    let tool: [String: AgentJSON] = [
      "nested": .object(["tags": .array([.string("稿"), .number(2), .bool(false), .null])])
    ]
    #expect(
      try JSONDecoder().decode([String: AgentJSON].self, from: JSONEncoder().encode(tool)) == tool)
  }
}
