// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "SonoraKit",
  platforms: [.iOS(.v16), .macOS(.v13)],
  products: [
    .library(name: "SonoraKit", targets: ["SonoraKit"]),
    .library(name: "SonoraDemoSupport", targets: ["SonoraDemoSupport"]),
  ],
  targets: [
    .target(name: "SonoraKit"),
    .target(
      name: "SonoraDemoSupport", dependencies: ["SonoraKit"], resources: [.process("Resources")]),
    .target(
      name: "ExampleModel", dependencies: ["SonoraKit", "SonoraDemoSupport"], path: "Example/Model"),
    .testTarget(
      name: "SonoraKitTests", dependencies: ["SonoraKit", "SonoraDemoSupport", "ExampleModel"]),
  ]
)
