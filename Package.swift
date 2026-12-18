// swift-tools-version: 6.0
// AI Pay Swift SDK. This folder is the root of the published Swift package (sdk/swift in the
// AI Pay service repository); `Package.swift` must stay at its top level.
import PackageDescription

let package = Package(
  name: "AIPay",
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "AIPay", targets: ["AIPay"])
  ],
  targets: [
    .target(name: "AIPay", path: "Sources/AIPay"),
    .testTarget(name: "AIPayTests", dependencies: ["AIPay"], path: "Tests/AIPayTests"),
  ]
)
