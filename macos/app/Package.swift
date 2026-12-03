// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "RecordMeeting",
  platforms: [
    .macOS("14.2")
  ],
  products: [
    .executable(name: "RecordMeeting", targets: ["RecordMeetingApp"])
  ],
  dependencies: [
    .package(path: "../.audiotee"),
    // On-device draft transcription (Apache 2.0). Pinned: the live tier is
    // benchmarked against this exact version.
    .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.6"),
  ],
  targets: [
    // Dependency-light logic that is unit-testable without AppKit/SwiftUI:
    // logging, the AssemblyAI client, and audio→transcript path mapping.
    .target(
      name: "RecordMeetingCore",
      path: "Sources/RecordMeetingCore"
    ),
    .executableTarget(
      name: "RecordMeetingApp",
      dependencies: [
        "RecordMeetingCore",
        .product(name: "AudioTeeCore", package: ".audiotee"),
        .product(name: "FluidAudio", package: "FluidAudio"),
      ],
      path: "Sources/RecordMeetingApp"
    ),
    // Plain executable test runner (run with `swift run RecordMeetingTests`).
    // Not a `.testTarget`/XCTest/swift-testing target, so `swift test` won't
    // discover it — run it directly instead.
    .executableTarget(
      name: "RecordMeetingTests",
      dependencies: ["RecordMeetingCore"],
      path: "Tests/RecordMeetingTests"
    ),
  ]
)
