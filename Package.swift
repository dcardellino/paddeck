// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// Usage descriptions for the command-line agent (calendar, Automation), embedded in its binary as an Info.plist.
let cliInfoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Sources/paddeck-agent/Info.plist").path

let package = Package(
    name: "PadDeck",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [
        // Shared by the iPad app and the Mac agent: messages, models, framing, TLS-PSK transport, pairing links.
        .library(name: "PadDeckKit", targets: ["PadDeckKit"]),
        // The Mac agent's engine, used by the command-line agent and the menu-bar app (macOS only).
        .library(name: "PadDeckAgentCore", targets: ["PadDeckAgentCore"]),
        .executable(name: "paddeck-agent", targets: ["paddeck-agent"]),
        // The menu-bar app's screen editor (macOS only).
        .library(name: "PadDeckEditor", targets: ["PadDeckEditor"]),
    ],
    targets: [
        .target(name: "PadDeckKit"),
        .target(
            name: "PadDeckAgentCore",
            dependencies: ["PadDeckKit"],
            // The web panel and its setup page, served by the agent.
            resources: [.copy("Web/Static")],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("EventKit"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(
            name: "paddeck-agent",
            dependencies: ["PadDeckAgentCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", cliInfoPlist]),
            ]
        ),
        .target(name: "PadDeckEditor", dependencies: ["PadDeckKit"]),
        .testTarget(name: "PadDeckKitTests", dependencies: ["PadDeckKit"]),
        .testTarget(name: "PadDeckAgentCoreTests", dependencies: ["PadDeckAgentCore"]),
        .testTarget(name: "PadDeckEditorTests", dependencies: ["PadDeckEditor"]),
    ]
)
