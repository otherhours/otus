// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Otus",
  platforms: [
    .macOS(.v26),
  ],
  products: [
    .executable(name: "Otus", targets: ["Otus"]),
    .library(name: "OtusCore", targets: ["OtusCore"]),
  ],
  targets: [
    .target(
      name: "OtusCore",
      path: "Sources/OtusCore",
      swiftSettings: [
        .swiftLanguageMode(.v5),
      ],
      linkerSettings: [
        .linkedLibrary("sqlite3"),
      ]
    ),
    .executableTarget(
      name: "Otus",
      dependencies: ["OtusCore"],
      path: "Sources/Otus",
      swiftSettings: [
        .swiftLanguageMode(.v5),
      ]
    ),
    .testTarget(
      name: "OtusCoreTests",
      dependencies: ["OtusCore"],
      path: "Tests/OtusCoreTests",
      swiftSettings: [
        .swiftLanguageMode(.v5),
      ]
    ),
  ]
)
