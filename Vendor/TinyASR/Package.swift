// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "TinyASR",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "TinyASRBridge", targets: ["TinyASRBridge"]),
    ],
    targets: [
        .binaryTarget(
            name: "TinyASRBinary",
            path: "Artifacts/TinyASR.xcframework"
        ),
        .target(
            name: "TinyASRBridge",
            dependencies: ["TinyASRBinary"],
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
            ]
        ),
    ]
)
