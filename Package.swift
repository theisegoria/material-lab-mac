// swift-tools-version: 6.2
// MaterialLabKit: the Material Lab derivation core, its Swift bridge, the recipe and document model, and reusable
// SwiftUI views, for any macOS 27 or iOS 27 host app. See MaterialLabKit/README.md.
// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import PackageDescription

let package = Package(
    name: "MaterialLabKit",
    defaultLocalization: "en",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "MaterialLabKit", targets: ["MaterialLabKit"]),
        // The C ABI alone (PBRMaterialLab.h, PBRLabExport.h), for hosts that drive the core themselves.
        .library(name: "MaterialLabCore", targets: ["MaterialLabCore"]),
        // UI sound cues; independent of the core, so a host can use it on its own.
        .library(name: "MaterialLabSounds", targets: ["MaterialLabSounds"]),
    ],
    targets: [
        // The C++23 core and the bundle tools the apps share with the CLI (core/CMakeLists.txt builds the CLI).
        .target(
            name: "MaterialLabCore",
            path: "core",
            sources: [
                "src/PBRMaterialLab.cpp", "src/MaterialPresets.cpp", "src/MaterialOps.cpp", "src/PNGWriter.cpp",
                "src/tools/Common.mm", "src/tools/Export.mm", "src/tools/ExportAPI.mm", "src/tools/Compose.mm",
            ],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("src"),
                // The derivation is compute-bound and about ten times slower unoptimised, so it is optimised in Debug
                // builds too. Unsafe flags are accepted for root and local (path) packages; a host that adds this
                // package by URL should vendor it or depend on it by path.
                .unsafeFlags(["-O3"]),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "MaterialLabKit",
            dependencies: ["MaterialLabCore", "MaterialLabSounds"],
            path: "MaterialLabKit/Sources/MaterialLabKit"
        ),
        .target(
            name: "MaterialLabSounds",
            path: "MaterialLabKit/Sources/MaterialLabSounds"
        ),
        .testTarget(
            name: "MaterialLabKitTests",
            dependencies: ["MaterialLabKit", "MaterialLabSounds"],
            path: "MaterialLabKit/Tests/MaterialLabKitTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    cxxLanguageStandard: .cxx2b
)
