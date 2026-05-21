// swift-tools-version: 5.9
//
// Package.swift declares the module structure for Swift Package Manager tooling,
// static analysis, and CI compilation checks.
//
// To open in Xcode:
//   1. Create a new iOS App target via Xcode (File → New → Project)
//   2. Add the files from VideoVoiceTracker/ and VideoVoiceTrackerTests/ to that target
//   3. Set Minimum Deployments to iOS 16.0
//   4. Enable the ReplayKit capability in Signing & Capabilities
//   5. Create Config/Debug.xcconfig and Config/Release.xcconfig with:
//        OPENAI_API_KEY    = sk-...
//        ELEVENLABS_API_KEY = ...
//      Both files must be listed in .gitignore
//
// Required Xcode Capabilities:
//   - ReplayKit  (adds com.apple.developer.replaykit entitlement)
//   - Background Modes › Audio
//
import PackageDescription

let package = Package(
    name: "VideoVoiceTracker",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),   // Allows `swift build` on macOS for CI lint passes
    ],
    products: [
        .library(
            name: "VideoVoiceTracker",
            targets: ["VideoVoiceTracker"]
        ),
    ],
    targets: [
        .target(
            name: "VideoVoiceTracker",
            path: "VideoVoiceTracker",
            exclude: [
                "Info.plist",
            ],
            swiftSettings: [
                // Strict concurrency — enforces Sendable checking on all types
                .enableExperimentalFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "VideoVoiceTrackerTests",
            dependencies: ["VideoVoiceTracker"],
            path: "VideoVoiceTrackerTests"
        ),
    ]
)
