// swift-tools-version: 6.0
//
// FossilKit — a transport-agnostic implementation of the Fossil / Skagen Hybrid HR
// Bluetooth protocol, ported from Gadgetbridge's qhybrid implementation.
//
//  - FossilKit:       protocol core (requests, payloads, file formats). No CoreBluetooth.
//  - FossilBLE:       CoreBluetooth transport + scanner (iOS and macOS).
//  - FossilSimulator: an in-process fake watch that speaks the watch side of the protocol.
//                     Used by the unit tests and by the app's Demo Mode.
//  - hrtool:          macOS command-line tool for building, inspecting and installing apps.

import PackageDescription

let package = Package(
    name: "FossilKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "FossilKit", targets: ["FossilKit"]),
        .library(name: "FossilBLE", targets: ["FossilBLE"]),
        .library(name: "FossilSimulator", targets: ["FossilSimulator"]),
        .library(name: "AppEmulator", targets: ["AppEmulator"]),
        .executable(name: "hrtool", targets: ["hrtool"]),
    ],
    targets: [
        .target(
            name: "FossilKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FossilBLE",
            dependencies: ["FossilKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FossilSimulator",
            dependencies: ["FossilKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Runs app.js on the Mac (JavaScriptCore) with a model of the watch firmware: `hrtool emulate/test`.
        .target(
            name: "AppEmulator",
            dependencies: ["FossilKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "hrtool",
            dependencies: ["FossilKit", "FossilBLE", "FossilSimulator", "AppEmulator"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FossilKitTests",
            dependencies: ["FossilKit", "FossilSimulator", "AppEmulator"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
