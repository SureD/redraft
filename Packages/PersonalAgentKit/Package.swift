// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PersonalAgentKit",
  platforms: [.macOS(.v14)],
  products: [.library(name: "PersonalAgentKit", targets: ["PersonalAgentKit"])],
  targets: [
    .target(name: "PersonalAgentKit"),
    .testTarget(name: "PersonalAgentKitTests", dependencies: ["PersonalAgentKit"]),
  ]
)
