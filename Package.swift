// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "TyperetMacOSIME",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TyperetInputMethodCore", targets: ["TyperetInputMethodCore"]),
        .executable(name: "TyperetInputMethod", targets: ["TyperetInputMethod"]),
        .executable(name: "TyperetSetup", targets: ["TyperetSetup"]),
        .executable(name: "typeret-ime-harness", targets: ["TyperetIMEHarness"]),
        .executable(name: "typeret-input-source-tool", targets: ["TyperetInputSourceTool"]),
        .executable(name: "typeret-core-tests", targets: ["TyperetInputMethodCoreTests"])
    ],
    targets: [
        .target(name: "TyperetInputMethodCore"),
        .executableTarget(
            name: "TyperetInputMethod",
            dependencies: ["TyperetInputMethodCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "TyperetSetup",
            dependencies: ["TyperetInputMethodCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "TyperetIMEHarness",
            dependencies: ["TyperetInputMethodCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(name: "TyperetInputSourceTool"),
        .executableTarget(
            name: "TyperetInputMethodCoreTests",
            dependencies: ["TyperetInputMethodCore"]
        )
    ]
)
