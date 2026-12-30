// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-boundary-splitter",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift.git", from: "0.33.1"),
    ],
    targets: [
        .executableTarget(
            name: "typeret-boundary-splitter",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
            ],
            path: "Sources/typeret-boundary-splitter"
        )
    ]
)
